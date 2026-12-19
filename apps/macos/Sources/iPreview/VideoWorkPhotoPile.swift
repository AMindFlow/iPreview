import AppKit
import SwiftUI
import iPreviewCore

struct VideoWorkPhotoPile: View {
    let session: VideoWorkPreviewSession
    let revision: Int
    let width: CGFloat
    let open: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewState private var drag: CGFloat = 0
    @ViewState private var release: CGFloat = 0
    @ViewState private var outgoing: Media?
    @ViewState private var showsCover = true

    private let angles = [0.0, -3.2, 2.6, -4.8, 3.8]
    private let xOffsets: [CGFloat] = [0, -6, 7, -9, 8]
    private let yOffsets: [CGFloat] = [0, 4, 7, 11, 14]

    private var visibleCover: Media? { showsCover ? session.album.cover : nil }
    private var canFlip: Bool { visibleCover != nil || session.album.photos.count > 1 }

    var body: some View {
        let photos = session.album.photos
        let start = session.photoPosition
        let direction = drag > 0 ? -1 : 1
        let photoCards = (0..<min(photos.count, angles.count)).map { depth in
            photos[(start + depth * direction + photos.count) % photos.count]
        }
        let cards = Array(((visibleCover.map { [$0] } ?? []) + photoCards).prefix(angles.count))
        Button(action: open) {
            ZStack {
                ForEach(Array(cards.enumerated()), id: \.element.id) { depth, photo in
                    printCard(photo, depth: depth)
                        .zIndex(Double(cards.count - depth))
                }
                if let outgoing {
                    VideoWorkPhotoPrint(media: outgoing, revision: revision, width: width)
                        .rotationEffect(.degrees(Double(release / width) * 15))
                        .offset(x: release)
                        .opacity(1 - min(1, abs(release) / (width * 0.9)))
                        .zIndex(Double(cards.count + 1))
                }
            }
            .frame(width: width, height: width * 1.23)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable()
        .focusEffectDisabled()
        // Do not let Button activate the old Space binding after the preview monitors decline it.
        .onKeyPress(.space, phases: [.down, .repeat]) { _ in .handled }
        .background {
            if !session.browsing && canFlip {
                HorizontalTrackpadWheel(onMove: move, onEnd: finish)
                    .allowsHitTesting(false)
            }
        }
        .onChange(of: session.selectedAlbum) { _, _ in
            showsCover = true
            reset()
        }
        .onChange(of: session.browsing) { _, browsing in
            if browsing { reset() }
        }
        .background {
            if !session.browsing && session.selection == .photos {
                PreviewEvents(handleKey: handleKey).allowsHitTesting(false)
            }
        }
        .accessibilityLabel(session.album.title)
        .accessibilityValue(visibleCover.map { "封面 \($0.name)，\(photos.count) 张照片" }
                             ?? "\(start + 1) / \(photos.count)，\(session.currentPhoto.name)")
        .accessibilityHint(shortcutHint)
        .help(shortcutHint)
        .accessibilityIdentifier("video-work-photo-pile")
    }

    private var shortcutHint: String {
        let open = "打开沉浸浏览（\(ShortcutAction.workOpen.label)）"
        let flip = "翻图（\(ShortcutAction.pilePrevious.label) / \(ShortcutAction.pileNext.label)）"
        let albums = "切换图册（\(ShortcutAction.pileAlbumPrevious.label) / \(ShortcutAction.pileAlbumNext.label)）"
        return [open, canFlip ? flip : nil, session.albums.count > 1 ? albums : nil].compactMap { $0 }.joined(separator: "，")
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        if ShortcutAction.pilePrevious.matches(event) {
            flip(-1)
        } else if ShortcutAction.pileNext.matches(event) {
            flip(1)
        } else if ShortcutAction.pileAlbumPrevious.matches(event) {
            if session.selectedAlbum > 0 { session.selectAlbum(session.selectedAlbum - 1) }
        } else if ShortcutAction.pileAlbumNext.matches(event) {
            if session.selectedAlbum + 1 < session.albums.count { session.selectAlbum(session.selectedAlbum + 1) }
        } else {
            return false
        }
        return true
    }

    private func printCard(_ photo: Media, depth: Int) -> some View {
        let drift = session.browsing || reduceMotion ? 0 : drag
        let approach = depth == 1 ? min(1, abs(drift) / (width * 0.34)) : 0
        let offset = 1 - approach
        let front = depth == 0
        let coverScale: CGFloat = session.browsing ? (front ? 1.50 : 0.71) : 1
        return VideoWorkPhotoPrint(media: photo, revision: revision, width: width)
            .scaleEffect((1 - CGFloat(depth) * 0.022 * offset) * coverScale)
            .rotationEffect(.degrees(angles[depth] * Double(offset) + (front ? Double(drift / width) * 15 : 0)))
            .offset(x: front ? drift : xOffsets[depth] * offset, y: yOffsets[depth] * offset)
            .opacity(session.browsing ? 0 : 1)
            .accessibilityHidden(true)
    }

    private func move(_ distance: CGFloat) {
        guard outgoing == nil else { return }
        drag = min(width * 0.55, max(-width * 0.55, distance))
    }

    private func finish(_ cancelled: Bool) {
        if !cancelled && abs(drag) >= min(72, width * 0.24) {
            flip(drag < 0 ? 1 : -1)
        } else {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) { drag = 0 }
        }
    }

    private func flip(_ direction: Int) {
        guard canFlip, outgoing == nil else { return }
        if reduceMotion {
            drag = 0
            advance(direction)
            return
        }
        let photo = visibleCover ?? session.currentPhoto
        outgoing = photo
        release = drag
        withAnimation(.easeOut(duration: 0.22), completionCriteria: .logicallyComplete) {
            advance(direction)
            release = -CGFloat(direction) * width * 0.92
            drag = 0
        } completion: {
            if outgoing?.id == photo.id { reset() }
        }
    }

    private func advance(_ direction: Int) {
        let wasShowingCover = visibleCover != nil
        showsCover = false
        if !wasShowingCover || direction < 0 { session.stepPhoto(direction) }
    }

    private func reset() {
        outgoing = nil
        release = 0
        drag = 0
    }
}
