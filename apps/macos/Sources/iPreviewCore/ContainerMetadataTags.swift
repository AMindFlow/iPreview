import CryptoKit
import Foundation
import IPreviewMetadataNative

enum MetadataFileFormat: String {
    case mp3, flac, wav, m4a, mp4, mov

    init?(_ media: Media) {
        guard let format = Self(rawValue: (media.name as NSString).pathExtension.lowercased()),
              format.kind == media.kind else { return nil }
        self = format
    }

    private var kind: MediaKind {
        switch self {
        case .mp3, .flac, .wav, .m4a: .audio
        case .mp4, .mov: .video
        }
    }
}

private final class MetadataInput {
    let file: FileHandle
    var error: Error?

    init(_ file: FileHandle) { self.file = file }

    static let read: IPMetadataRead = { context, offset, buffer, count in
        let input = Unmanaged<MetadataInput>.fromOpaque(context!).takeUnretainedValue()
        do {
            try input.file.seek(toOffset: offset)
            guard let data = try input.file.read(upToCount: count), data.count == count else {
                throw Mp3EditError.verification
            }
            data.copyBytes(to: buffer!, count: count)
            return 0
        } catch {
            input.error = error
            return -1
        }
    }
}

private final class MetadataOutput {
    let receive: (Data) throws -> Void
    var error: Error?

    init(_ receive: @escaping (Data) throws -> Void) { self.receive = receive }

    static let write: IPMetadataWrite = { context, buffer, count in
        let output = Unmanaged<MetadataOutput>.fromOpaque(context!).takeUnretainedValue()
        do {
            try output.receive(Data(bytes: buffer!, count: count))
            return 0
        } catch {
            output.error = error
            return -1
        }
    }
}

public enum EmbeddedVideoArtwork {
    public static func firstDecoded<Image>(at url: URL, decode: (Data) -> Image?) -> Image? {
        let format = url.pathExtension.lowercased()
        guard ["mp4", "mov", "mkv", "webm"].contains(format),
              let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        guard let size = try? file.seekToEnd() else { return nil }
        let input = MetadataInput(file)
        var ranges = Array(repeating: IPVideoArtworkRange(), count: 8)
        let count = withExtendedLifetime(input) {
            ranges.withUnsafeMutableBufferPointer { buffer in
                ip_video_artwork(format, size, MetadataInput.read, Unmanaged.passUnretained(input).toOpaque(),
                                 buffer.baseAddress, buffer.count)
            }
        }
        for range in ranges.prefix(count) {
            guard !Task.isCancelled else { return nil }
            let length = Int(range.length)
            guard (try? file.seek(toOffset: range.offset)) != nil,
                  let bytes = try? file.read(upToCount: length), bytes.count == length else { continue }
            if let image = decode(bytes) { return image }
        }
        return nil
    }
}

final class ContainerMetadataTags {
    private let document: OpaquePointer
    let title: String
    let artist: String

    init(_ file: FileHandle, format: MetadataFileFormat) throws {
        let input = MetadataInput(file)
        let length = try file.seekToEnd()
        var parsed: OpaquePointer?
        let result = withExtendedLifetime(input) {
            ip_metadata_open(format.rawValue, length, MetadataInput.read, Unmanaged.passUnretained(input).toOpaque(), &parsed)
        }
        try Self.check(result, read: input.error)
        guard let parsed else { preconditionFailure("Successful metadata read must return a document") }
        document = parsed
        title = String(cString: ip_metadata_title(document))
        artist = String(cString: ip_metadata_artist(document))
    }

    deinit { ip_metadata_close(document) }

    func protectedDigest(_ file: FileHandle) throws -> SHA256.Digest {
        var hash = SHA256()
        try render(file, title: nil, artist: nil) { hash.update(data: $0) }
        return hash.finalize()
    }

    func write(_ file: FileHandle, to destination: FileHandle, title: String, artist: String) throws {
        guard !title.utf8.contains(0), !artist.utf8.contains(0) else { throw Mp3EditError.invalidText }
        try render(file, title: title, artist: artist) { try destination.write(contentsOf: $0) }
    }

    private func render(_ file: FileHandle, title: String?, artist: String?, write: @escaping (Data) throws -> Void) throws {
        let input = MetadataInput(file)
        let output = MetadataOutput(write)
        let result = withExtendedLifetime((input, output)) {
            ip_metadata_render(document, title, artist, MetadataInput.read, Unmanaged.passUnretained(input).toOpaque(),
                               MetadataOutput.write, Unmanaged.passUnretained(output).toOpaque())
        }
        try Self.check(result, read: input.error, write: output.error)
    }

    private static func check(_ result: Int32, read: Error?, write: Error? = nil) throws {
        if let read { throw read }
        if let write { throw write }
        switch result {
        case 0: return
        case 1: throw Mp3EditError.unsupportedContainer
        case 2: throw Mp3EditError.invalidText
        default: throw Mp3EditError.verification
        }
    }
}

enum EditableMediaTags {
    case mp3(Mp3Tags)
    case container(ContainerMetadataTags)

    init(_ file: FileHandle, format: MetadataFileFormat) throws {
        self = format == .mp3 ? .mp3(try Mp3Tags(reading: file)) : .container(try ContainerMetadataTags(file, format: format))
    }

    var title: String {
        switch self {
        case .mp3(let tags): tags.title
        case .container(let tags): tags.title
        }
    }

    var artist: String {
        switch self {
        case .mp3(let tags): tags.artist
        case .container(let tags): tags.artist
        }
    }

    func protectedDigest(_ file: FileHandle) throws -> SHA256.Digest {
        switch self {
        case .mp3(let tags):
            try file.seek(toOffset: tags.payloadOffset)
            return try Mp3MetadataEdit.digest(file)
        case .container(let tags):
            return try tags.protectedDigest(file)
        }
    }

    func write(from input: FileHandle, to output: FileHandle, title: String, artist: String) throws {
        switch self {
        case .mp3(let tags):
            guard let prefix = try tags.replacement(title: title, artist: artist) else {
                preconditionFailure("A metadata replacement requires a changed field")
            }
            try output.write(contentsOf: prefix)
            try input.seek(toOffset: tags.payloadOffset)
            _ = try Mp3MetadataEdit.digest(input, copyingTo: output)
            try output.seek(toOffset: 0)
            guard try (output.read(upToCount: prefix.count) ?? Data()) == prefix else {
                throw Mp3EditError.verification
            }
        case .container(let tags):
            try tags.write(input, to: output, title: title, artist: artist)
        }
    }
}
