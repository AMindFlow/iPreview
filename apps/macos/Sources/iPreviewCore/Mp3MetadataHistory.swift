import Foundation

public struct Mp3MetadataVersion: Identifiable, Codable, Sendable, Equatable {
    public let id: UUID
    public let timestamp: Int64
    public let beforeTitle: String
    public let beforeArtist: String
    public let afterTitle: String
    public let afterArtist: String
    public let restores: UUID?
    let audioPayloadSHA256: String
    let beforeSHA256: String
    let afterSHA256: String
    let sourceID: Int64
    let mediaID: Int64

    public var date: Date { Date(timeIntervalSince1970: Double(timestamp) / 1_000) }
}

public struct Mp3MetadataRollback: Sendable {
    public let version: Mp3MetadataVersion
    public let originalBackup: URL
    public var currentTitle: String { edit.title }
    public var currentArtist: String { edit.artist }
    let edit: Mp3MetadataEdit
    let history: [Mp3MetadataVersion]
}

enum Mp3MetadataHistory {
    static let directoryName = "MP3 Originals"
    static let pending = "pending.json"
    static let committed = "version.json"

    static func root(in directory: URL, media: Media) -> URL {
        directory.appendingPathComponent(MetadataFileFormat(media) == .mp3 ? directoryName : WorkspaceDirectory.mediaOriginalsName,
                                         isDirectory: true)
    }

    static func originalName(_ media: Media) -> String {
        "original.\((media.name as NSString).pathExtension.lowercased())"
    }

    static func track(in directory: URL, media: Media) -> URL {
        root(in: directory, media: media).appendingPathComponent("\(media.source.id)-\(media.id)", isDirectory: true)
    }

    static func bundle(in directory: URL, media: Media, version: Mp3MetadataVersion) -> URL {
        track(in: directory, media: media).appendingPathComponent(version.id.uuidString.lowercased(), isDirectory: true)
    }

    static func versions(in directory: URL, media: Media) throws -> [Mp3MetadataVersion] {
        let track = track(in: directory, media: media)
        guard hasUnredirectedPath(track) else { throw Mp3EditError.verification }
        var isDirectory = ObjCBool(false)
        guard FileManager.default.fileExists(atPath: track.path, isDirectory: &isDirectory) else { return [] }
        guard isDirectory.boolValue else { throw Mp3EditError.verification }
        let versions = try FileManager.default.contentsOfDirectory(at: track, includingPropertiesForKeys: nil)
        return versions.compactMap { location in
            guard let id = UUID(uuidString: location.lastPathComponent),
                  location.lastPathComponent == id.uuidString.lowercased(),
                  let version = try? load(in: location), version.id == id,
                  version.mediaID == media.id, version.sourceID == media.source.id,
                  version.hasValidChange, hasReadableOriginal(in: location, media: media) else { return nil }
            return version
        }.sorted {
            if $0.timestamp != $1.timestamp { return $0.timestamp > $1.timestamp }
            return $0.id.uuidString > $1.id.uuidString
        }
    }

    private static func hasReadableOriginal(in directory: URL, media: Media) -> Bool {
        let original = directory.appendingPathComponent(originalName(media))
        guard hasUnredirectedPath(original),
              let attributes = try? original.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              attributes.isRegularFile == true, let size = attributes.fileSize, size > 0 else { return false }
        return FileManager.default.isReadableFile(atPath: original.path)
    }

    private static func load(in directory: URL) throws -> Mp3MetadataVersion {
        let manifest = directory.appendingPathComponent(committed)
        guard hasUnredirectedPath(manifest),
              try manifest.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw Mp3EditError.verification
        }
        return try JSONDecoder().decode(Mp3MetadataVersion.self, from: Data(contentsOf: manifest, options: .mappedIfSafe))
    }
}

private extension Mp3MetadataVersion {
    var hasValidChange: Bool {
        [audioPayloadSHA256, beforeSHA256, afterSHA256].allSatisfy { hash in
            hash.utf8.count == 64 && hash.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
        }
        && (0...253_402_300_799_999).contains(timestamp)
        && beforeSHA256 != afterSHA256
        && (!beforeTitle.utf8.elementsEqual(afterTitle.utf8) || !beforeArtist.utf8.elementsEqual(afterArtist.utf8))
    }
}
