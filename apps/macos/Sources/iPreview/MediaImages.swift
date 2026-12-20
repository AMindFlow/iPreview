import AppKit
import AVFoundation
import ImageIO
import SwiftUI
import iPreviewCore

enum MediaImages {
    static func image(at url: URL, limit: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            return nil
        }
        return image(from: source, limit: limit)
    }

    static func image(data: Data, limit: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            return nil
        }
        return image(from: source, limit: limit)
    }

    private static func image(from source: CGImageSource, limit: Int) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: limit,
            kCGImageSourceShouldCacheImmediately: true,
        ] as CFDictionary)
    }

    static func cassetteCover(for work: IndexedVideoWork) async -> CGImage? {
        let videoURL = try? work.video.readableURL()
        if let videoURL {
            if let cover = EmbeddedVideoArtwork.firstDecoded(at: videoURL, decode: { image(data: $0, limit: 1200) }) {
                return cover
            }
            if let cover = await embeddedArtwork(at: videoURL, limit: 1200) { return cover }
        }
        let ranked = work.tapeCoverCandidates.compactMap { media -> (url: URL, distance: Double, area: Double, name: String)? in
            guard !Task.isCancelled, let url = try? media.readableURL(),
                  let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
                  let metadata = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = metadata[kCGImagePropertyPixelWidth] as? Double, width > 0,
                  let height = metadata[kCGImagePropertyPixelHeight] as? Double, height > 0 else { return nil }
            let orientation = metadata[kCGImagePropertyOrientation] as? Int ?? 1
            let aspect = (5...8).contains(orientation) ? height / width : width / height
            return (url, abs(log(aspect / (9.0 / 16))), width * height, media.name)
        }.sorted {
            if $0.distance != $1.distance { return $0.distance < $1.distance }
            if $0.area != $1.area { return $0.area > $1.area }
            return compareNaturally($0.name, $1.name) == .orderedAscending
        }
        for candidate in ranked {
            guard !Task.isCancelled else { return nil }
            if let image = image(at: candidate.url, limit: 1200) { return image }
        }
        guard !Task.isCancelled, let videoURL else { return nil }
        if let frame = await videoFrame(at: videoURL, time: CMTime(value: 1, timescale: 1), limit: 1200) {
            return frame
        }
        return await VLCPlayback.posterFrame(at: videoURL, limit: 960)
    }

    static func embeddedArtwork(at url: URL, limit: Int) async -> CGImage? {
        let asset = AVURLAsset(url: url)
        guard let metadata = try? await asset.load(.commonMetadata) else { return nil }
        for item in AVMetadataItem.metadataItems(from: metadata, filteredByIdentifier: .commonIdentifierArtwork) {
            guard !Task.isCancelled else { return nil }
            if let bytes = try? await item.load(.dataValue), let cover = image(data: bytes, limit: limit) {
                return cover
            }
        }
        return nil
    }

    static func thumbnail(for media: Media, limit: Int = 420) async -> CGImage? {
        if media.kind == .audio { return await AudioArtwork.embedded(in: media, limit: limit) }
        guard let url = try? media.readableURL() else { return nil }
        if media.kind == .image {
            return image(at: url, limit: limit)
        }

        return await videoFrame(at: url, time: .zero, limit: limit)
    }

    private static func videoFrame(at url: URL, time: CMTime, limit: Int) async -> CGImage? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: limit, height: limit)
        if let frame = try? await generator.image(at: time) { return frame.image }
        guard time != .zero, !Task.isCancelled else { return nil }
        return try? await generator.image(at: .zero).image
    }
}

struct MediaThumbnail: View {
    private struct Load: Equatable {
        let media: Media
        let revision: Int
    }

    let media: Media
    var revision = 0
    var previewCornerRadius: CGFloat?
    @ViewState private var image: CGImage?

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Color.mediaSurface
                if let image {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .clipped()
                } else {
                    Image(systemName: media.isAvailable ? media.kind.icon : "externaldrive.badge.xmark")
                        .font(.title2)
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .transformAnchorPreference(key: PreviewOriginKey.self, value: .bounds) { origins, bounds in
            if let previewCornerRadius {
                origins.items[media.id] = PreviewOrigin(bounds: bounds, cornerRadius: previewCornerRadius, image: image)
            }
        }
        .accessibilityHidden(true)
        .task(id: Load(media: media, revision: revision)) {
            image = nil
            let item = media
            let newImage = await Task.detached(priority: .utility) {
                await MediaImages.thumbnail(for: item)
            }.value
            if !Task.isCancelled { image = newImage }
        }
    }
}

struct PhotoCanvas: View {
    let media: Media
    var poster: CGImage?
    var alignment: Alignment = .center
    var onResolved: ((Int64) -> Void)?
    var onAspectChange: ((CGFloat?) -> Void)?
    @ViewState private var loadedID: Int64?
    @ViewState private var photo: PreviewPhoto?
    @ViewState private var failure: PreviewPhoto?

    private var displayedPhoto: PreviewPhoto? {
        if loadedID == media.id, let failure { return failure }
        if loadedID != media.id, let poster { return .still(poster) }
        return photo
    }

    var body: some View {
        let displayed = displayedPhoto
        GeometryReader { geometry in
            Group {
                if let displayed {
                    displayed.view(alignment: alignment)
                } else {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel("正在读取图片")
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: alignment)
        }
        .onChange(of: displayed?.aspectRatio, initial: true) { _, aspect in onAspectChange?(aspect) }
        .task(id: media.id) {
            let id = media.id
            let result = await PreviewPhoto.load(media)
            guard !Task.isCancelled else { return }
            if result.failed {
                failure = result
            } else {
                photo = result
                failure = nil
            }
            loadedID = id
            onResolved?(id)
        }
    }
}

@MainActor
enum PreviewPhoto {
    case still(CGImage)
    case animation(NSImage)
    case error(String)

    private enum Picture: Sendable {
        case still(CGImage)
        case animation(Data)
        case error(String)
    }

    nonisolated var failed: Bool {
        if case .error = self { return true }
        return false
    }

    var aspectRatio: CGFloat? {
        switch self {
        case .still(let image): CGFloat(image.width) / CGFloat(image.height)
        case .animation(let image): image.size.width / image.size.height
        case .error: nil
        }
    }

    static func load(_ media: Media) async -> Self {
        resolve(await read(media))
    }

    static func loadSpread(first: Media, second: Media?) async -> (Self, Self?) {
        guard let second else { return (await load(first), nil) }
        async let left = read(first)
        async let right = read(second)
        return await (resolve(left), resolve(right))
    }

    private nonisolated static func read(_ media: Media) async -> Picture {
        let load = Task.detached(priority: .userInitiated) { () -> Picture in
            try Task.checkCancellation()
            let url = try media.readableURL()
            if url.pathExtension.lowercased() == "gif" {
                return try .animation(Data(contentsOf: url, options: .mappedIfSafe))
            }
            guard let image = MediaImages.image(at: url, limit: 4096) else {
                throw PreviewFailure.unreadablePhoto
            }
            return .still(image)
        }
        do {
            return try await withTaskCancellationHandler {
                try await load.value
            } onCancel: {
                load.cancel()
            }
        } catch {
            return .error(error.localizedDescription)
        }
    }

    private static func resolve(_ picture: Picture) -> Self {
        switch picture {
        case .still(let image): return .still(image)
        case .animation(let data):
            guard let image = NSImage(data: data), image.isValid else {
                return .error(PreviewFailure.unreadablePhoto.localizedDescription)
            }
            return .animation(image)
        case .error(let error): return .error(error)
        }
    }

    @ViewBuilder
    func view(alignment: Alignment = .center) -> some View {
        switch self {
        case .still(let image):
            Image(decorative: image, scale: 1).resizable().scaledToFit()
        case .animation(let image):
            AnimatedPhoto(image: image, alignment: imageAlignment(alignment))
        case .error(let error):
            PreviewError(message: error)
        }
    }

    private func imageAlignment(_ alignment: Alignment) -> NSImageAlignment {
        if alignment.horizontal == .leading { return .alignLeft }
        if alignment.horizontal == .trailing { return .alignRight }
        return .alignCenter
    }
}

enum PreviewFailure: LocalizedError {
    case unreadablePhoto

    var errorDescription: String? {
        "无法解码此图片。文件可能损坏，或当前系统不支持其编码。"
    }
}

struct PreviewError: View {
    let message: String

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "exclamationmark.circle")
                .font(.title2)
            Text(message)
                .font(.callout)
                .multilineTextAlignment(.center)
        }
        .foregroundStyle(.secondary)
        .padding(20)
    }
}

private struct AnimatedPhoto: NSViewRepresentable {
    let image: NSImage
    let alignment: NSImageAlignment

    func makeNSView(context: Context) -> NSImageView {
        let view = NSImageView()
        view.animates = true
        view.imageScaling = .scaleProportionallyUpOrDown
        view.setContentHuggingPriority(.defaultLow, for: .horizontal)
        view.setContentHuggingPriority(.defaultLow, for: .vertical)
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        return view
    }

    func updateNSView(_ view: NSImageView, context: Context) {
        if view.image !== image { view.image = image }
        view.imageAlignment = alignment
    }
}
