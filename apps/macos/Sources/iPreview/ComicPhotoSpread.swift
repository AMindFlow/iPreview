import SwiftUI
import iPreviewCore

/// Keeps the displayed spread intact while both pages of the next spread decode.
struct ComicPhotoSpread: View {
    let first: Media
    let second: Media?
    let position: Int
    let activePage: Int64
    let shouldTurn: Bool
    let reduceMotion: Bool
    let poster: (Int64) -> CGImage?
    let presented: (Int64) -> Void
    let resolved: (Int64, Int64?) -> Void

    @State private var display: Spread?
    @State private var turn: Turn?

    private struct Request: Equatable {
        let first: Media
        let second: Media?
        let position: Int
        let activePage: Int64
        let reduceMotion: Bool
    }

    private struct Page {
        let media: Media
        let photo: PreviewPhoto
    }

    private struct Spread {
        let left: Page
        let right: Page?
        let position: Int

        var canTurn: Bool { !left.photo.failed && right?.photo.failed != true }

        func slot(onRight: Bool) -> Slot {
            guard let right else { return Slot(page: left, side: .single) }
            return onRight ? Slot(page: right, side: .right) : Slot(page: left, side: .left)
        }
    }

    private struct Slot {
        let page: Page
        let side: Side
    }

    private enum Side { case single, left, right }

    private struct Turn {
        let from: Spread
        let forward: Bool
        let started: Date
    }

    private static let duration = 0.28

    var body: some View {
        let request = Request(first: first, second: second, position: position,
                              activePage: activePage, reduceMotion: reduceMotion)
        GeometryReader { geometry in
            ZStack {
                if let display {
                    if let turn, !reduceMotion {
                        TimelineView(.animation) { frame in
                            let progress = min(1, max(0, frame.date.timeIntervalSince(turn.started) / Self.duration))
                            turning(turn, to: display, progress: progress, size: geometry.size)
                        }
                    } else {
                        spread(display, size: geometry.size)
                    }
                } else if let image = poster(first.id) {
                    imageView(.still(image))
                } else {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel("正在读取图片")
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .clipped()
        }
        .task(id: request) {
            let (left, right) = await PreviewPhoto.loadSpread(first: request.first, second: request.second)
            if let turn, !reduceMotion {
                let remaining = Self.duration + turn.started.timeIntervalSinceNow
                if remaining > 0 {
                    do {
                        try await Task.sleep(for: .seconds(remaining))
                    } catch {
                        return
                    }
                }
            }
            guard !Task.isCancelled else { return }
            let previous = display
            let rightPage = request.second.flatMap { media in right.map { Page(media: media, photo: $0) } }
            let next = Spread(left: Page(media: request.first, photo: left), right: rightPage, position: request.position)
            display = next
            presented(request.activePage)
            if let previous, shouldTurn, !request.reduceMotion, previous.canTurn, next.canTurn,
               previous.position != next.position {
                turn = Turn(from: previous, forward: next.position > previous.position, started: .now)
            } else {
                turn = nil
                resolved(request.first.id, request.second?.id)
            }
        }
        .task(id: turn?.started) {
            guard let turning = turn else { return }
            do {
                try await Task.sleep(for: .seconds(Self.duration))
            } catch {
                return
            }
            guard !Task.isCancelled, turn?.started == turning.started, let display else { return }
            finishTurn(display)
        }
        .onChange(of: reduceMotion) { _, reduced in
            if reduced, turn != nil, let display { finishTurn(display) }
        }
    }

    private func finishTurn(_ display: Spread) {
        turn = nil
        resolved(display.left.media.id, display.right?.media.id)
    }

    @ViewBuilder
    private func spread(_ spread: Spread, size: CGSize) -> some View {
        artwork(spread.slot(onRight: false), size: size)
        if spread.right != nil { artwork(spread.slot(onRight: true), size: size) }
    }

    @ViewBuilder
    private func turning(_ turn: Turn, to destination: Spread, progress: Double, size: CGSize) -> some View {
        if progress >= 1 {
            spread(destination, size: size)
        } else {
            let phase = CGFloat(progress * progress * (3 - 2 * progress))
            let lift = sin(.pi * phase)
            let front = phase < 0.5
            let source = turn.from
            let forward = turn.forward
            let opening = destination.slot(onRight: forward)
            let frontSlot = source.slot(onRight: forward)
            let backSlot = destination.slot(onRight: !forward)
            let face = front ? frontSlot : backSlot

            if destination.right != nil {
                let aligned = rect(for: opening, in: size) == rect(for: frontSlot, in: size)
                artwork(opening, size: size).opacity(aligned ? 1 : min(1, phase * 5))
            }
            if source.right != nil {
                let stationary = source.slot(onRight: !forward)
                let aligned = rect(for: stationary, in: size) == rect(for: backSlot, in: size)
                let settling = aligned ? 0 : min(1, max(0, (phase - 0.84) / 0.16))
                artwork(backSlot, size: size).opacity(settling)
                artwork(stationary, size: size).opacity(1 - settling)
            }
            paperLeaf(face, frontSlot: frontSlot, backSlot: backSlot, forward: forward,
                      front: front, phase: phase, lift: lift, size: size)
        }
    }

    private func paperLeaf(_ face: Slot, frontSlot: Slot, backSlot: Slot, forward: Bool,
                           front: Bool, phase: CGFloat, lift: CGFloat, size: CGSize) -> some View {
        ZStack {
            let bounds = rect(for: face, in: size)
            let foldsToRight = front ? forward : !forward
            let bend = max(0.0001, abs(cos(.pi * phase)))
            let skew = lift * (foldsToRight ? -0.035 : 0.035) * bounds.height / max(1, bounds.width)
            let localHinge = foldsToRight ? bounds.minX : bounds.maxX
            let start = rect(for: frontSlot, in: size)
            let end = rect(for: backSlot, in: size)
            let startHinge = forward ? start.minX : start.maxX
            let endHinge = forward ? end.maxX : end.minX
            let hinge = startHinge + (endHinge - startHinge) * phase
            let shadeWidth = bounds.width * lift * 0.23

            LinearGradient(colors: foldsToRight ? [.black.opacity(0.23), .clear] : [.clear, .black.opacity(0.23)],
                           startPoint: .leading, endPoint: .trailing)
                .frame(width: shadeWidth, height: bounds.height)
                .position(x: hinge + (foldsToRight ? shadeWidth / 2 : -shadeWidth / 2), y: bounds.midY)
                .accessibilityHidden(true)

            imageView(face.page.photo)
                .frame(width: bounds.width, height: bounds.height)
                .overlay(alignment: foldsToRight ? .leading : .trailing) {
                    LinearGradient(colors: foldsToRight ? [.black.opacity(0.21 * lift), .white.opacity(0.18 * lift), .clear]
                                   : [.clear, .white.opacity(0.18 * lift), .black.opacity(0.21 * lift)],
                                   startPoint: .leading, endPoint: .trailing)
                        .frame(width: bounds.width * 0.15)
                        .allowsHitTesting(false)
                }
                .projectionEffect(ProjectionTransform(CGAffineTransform(
                    a: bend, b: skew, c: 0, d: 1 + lift * 0.025,
                    tx: foldsToRight ? 0 : bounds.width * (1 - bend),
                    ty: -lift * bounds.height * 0.0125 - (foldsToRight ? 0 : skew * bounds.width)
                )))
                .position(x: bounds.midX + hinge - localHinge, y: bounds.midY)
                .accessibilityLabel(face.page.media.name)
                .accessibilityIdentifier("comic-turn-leaf")
        }
    }

    private func artwork(_ slot: Slot, size: CGSize) -> some View {
        let bounds = rect(for: slot, in: size)
        return imageView(slot.page.photo)
            .frame(width: bounds.width, height: bounds.height)
            .position(x: bounds.midX, y: bounds.midY)
            .accessibilityLabel(slot.page.media.name)
    }

    private func imageView(_ photo: PreviewPhoto) -> some View {
        photo.view().frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func rect(for slot: Slot, in size: CGSize) -> CGRect {
        let availableWidth = slot.side == .single ? size.width : size.width / 2
        let ratio = slot.page.photo.aspectRatio ?? 0.72
        let width = min(availableWidth, size.height * ratio)
        let height = width / ratio
        let x: CGFloat
        switch slot.side {
        case .single: x = (size.width - width) / 2
        case .left: x = availableWidth - width
        case .right: x = availableWidth
        }
        return CGRect(x: x, y: (size.height - height) / 2, width: width, height: height)
    }
}
