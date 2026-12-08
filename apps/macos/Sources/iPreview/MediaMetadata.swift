import AVFoundation
import Foundation
import iPreviewCore

struct MediaMetadata {
    let resolution: String?
    let duration: Double?
    let title: String?
    let author: String?
    var artist: String? = nil

    func applying(title: String, artist: String) -> Self {
        Self(resolution: resolution, duration: duration, title: title.isEmpty ? nil : title,
             author: author, artist: artist)
    }

    static func read(from url: URL, kind: MediaKind) async throws -> Self {
        let asset = AVURLAsset(url: url)
        switch kind {
        case .audio:
            return try await readAudio(from: asset)
        case .video:
            return try await readVideo(from: asset)
        case .image:
            preconditionFailure("Media metadata requires an audio or video item")
        }
    }

    enum ReadError: LocalizedError {
        case unreadable(MediaKind)

        var errorDescription: String? {
            switch self {
            case .unreadable(let kind):
                kind == .audio ? "无法识别音频元信息。" : "无法识别视频元信息。"
            }
        }
    }

    private static func readVideo(from asset: AVURLAsset) async throws -> Self {
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw ReadError.unreadable(.video)
        }

        let (duration, metadata) = try await asset.load(.duration, .commonMetadata)
        let descriptions = try await track.load(.formatDescriptions)
        let resolution = descriptions.first.flatMap { description -> String? in
            let size = CMVideoFormatDescriptionGetDimensions(description)
            guard size.width > 0, size.height > 0 else { return nil }
            return "\(size.width) × \(size.height)"
        }

        let title = try await text(from: commonItems(in: metadata, keys: [.commonKeyTitle]))
        let author = try await text(from: commonItems(in: metadata, keys: [.commonKeyAuthor, .commonKeyCreator, .commonKeyArtist]))
        return Self(resolution: resolution, duration: duration.seconds.isFinite && duration.seconds > 0
                    ? duration.seconds : nil, title: title, author: author)
    }

    private static func readAudio(from asset: AVURLAsset) async throws -> Self {
        guard !(try await asset.loadTracks(withMediaType: .audio)).isEmpty else {
            throw ReadError.unreadable(.audio)
        }
        let duration = try await asset.load(.duration).seconds
        guard duration.isFinite, duration > 0 else { throw ReadError.unreadable(.audio) }

        // A playable track can have absent or unsupported text tags.
        let common = (try? await asset.load(.commonMetadata)) ?? []
        let native: [AVMetadataItem]
        switch asset.url.pathExtension.lowercased() {
        case "flac":
            native = (try? await asset.loadMetadata(for: AVMetadataFormat(rawValue: "org.xiph.vorbis-comment"))) ?? []
        case "wav":
            native = (try? await asset.loadMetadata(for: .unknown)) ?? []
        default:
            native = []
        }
        let titleItems = commonItems(in: common, keys: [.commonKeyTitle])
            + native.filter { $0.identifier?.rawValue == "vorb/TITLE" || $0.identifier?.rawValue == "caaf/info-title" }
        let authorItems = commonItems(in: common, keys: [.commonKeyAuthor, .commonKeyCreator])
            + native.filter { $0.identifier?.rawValue == "vorb/AUTHOR" }
            + commonItems(in: common, keys: [.commonKeyArtist])
            + native.filter { $0.identifier?.rawValue == "vorb/ARTIST" || $0.identifier?.rawValue == "caaf/info-artist" }
        let title = await readableAudioText(from: titleItems)
        let author = await readableAudioText(from: authorItems)
        return Self(resolution: nil, duration: duration, title: title, author: author)
    }

    private static func commonItems(in metadata: [AVMetadataItem], keys: [AVMetadataKey]) -> [AVMetadataItem] {
        keys.flatMap { key in metadata.filter { $0.commonKey == key } }
    }

    private static func text(from items: [AVMetadataItem]) async throws -> String? {
        for item in items {
            if let value = try await item.load(.stringValue)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !value.isEmpty {
                return value
            }
        }
        return nil
    }

    private static func readableAudioText(from items: [AVMetadataItem]) async -> String? {
        for item in items {
            if let value = try? await text(from: [item]) { return value }
        }
        return nil
    }
}
