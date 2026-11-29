import AppKit
import SwiftUI
import iPreviewCore

/// Keeps the displayed spread intact while both pages of the next spread decode.
struct ComicPhotoSpread: View {
    struct Target: Equatable {
        let first: Media
        let second: Media?
        let position: Int
        let activePage: Int64
    }

    let target: Target
    let previous: Target?
    let next: Target?
    let shouldTurn: Bool
    let reduceMotion: Bool
    let poster: (Int64) -> CGImage?
    let presented: (Int64) -> Void
    let resolved: (Int64, Int64?) -> Void
    let navigate: (Target) -> Void
    let trackpadActivity: (Bool) -> Void

    @State private var display: Spread?
    @State private var turn: Turn?
    @State private var swipe: Swipe?

    private struct Page {
        let media: Media
        let photo: PreviewPhoto
        let paper: CGImage?

        init(media: Media, photo: PreviewPhoto) {
            self.media = media
            self.photo = photo
            switch photo {
            case .still(let image): paper = image
            case .animation(let image): paper = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
            case .error: paper = nil
            }
        }
    }

    private struct Spread {
        let target: Target
        let left: Page
        let right: Page?

        var canTurn: Bool { left.paper != nil && (right == nil || right?.paper != nil) }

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

    private struct Swipe {
        let target: Target
        var destination: Spread?
        var distance: CGFloat = 0
        var velocity: CGFloat = 0
        var sampleTime = Date.now
        var phase: CGFloat = 0
    }

    private struct Turn {
        let from: Spread
        let to: Spread
        let firstPhase: CGFloat
        let finalPhase: CGFloat
        let duration: Double
        var wasGesture = false
        let started = Date.now

        func phase(at time: Date) -> CGFloat {
            let progress = CGFloat(min(1, max(0, time.timeIntervalSince(started) / duration)))
            let eased = wasGesture ? 1 - pow(1 - progress, 3) : progress * progress * (3 - 2 * progress)
            return firstPhase + (finalPhase - firstPhase) * eased
        }
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                if let display {
                    if let turn, !reduceMotion {
                        TimelineView(.animation) { frame in
                            turning(from: turn.from, to: turn.to, phase: turn.phase(at: frame.date), size: geometry.size)
                        }
                    } else if let swipe, let destination = swipe.destination, !reduceMotion,
                              destination.canTurn, display.canTurn, swipe.phase > 0 {
                        turning(from: display, to: destination, phase: swipe.phase, size: geometry.size)
                    } else {
                        spread(display, size: geometry.size)
                    }
                } else if let image = poster(target.first.id) {
                    imageView(.still(image))
                } else {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel("正在读取图片")
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .clipped()
            .background {
                HorizontalTrackpadWheel(onMove: { drag($0, width: geometry.size.width) },
                                        onEnd: release, axisThreshold: 5)
                    .allowsHitTesting(false)
            }
        }
        .task(id: target) {
            clearSwipe()
            if turn?.wasGesture == true {
                turn = nil
                trackpadActivity(false)
            }
            guard display?.target != target else {
                if let display { announce(display) }
                return
            }
            let next = await load(target)
            if let turn, !reduceMotion {
                let remaining = turn.duration + turn.started.timeIntervalSinceNow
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
            display = next
            if let previous, shouldTurn, !reduceMotion, previous.canTurn, next.canTurn,
               previous.target.position != next.target.position {
                turn = Turn(from: previous, to: next, firstPhase: 0, finalPhase: 1, duration: 0.44)
            } else {
                turn = nil
                announce(next)
            }
        }
        .task(id: swipe?.target) {
            guard let request = swipe?.target else { return }
            let destination = await load(request)
            guard !Task.isCancelled, swipe?.target == request else { return }
            swipe?.destination = destination
        }
        .task(id: turn?.started) {
            guard let animation = turn else { return }
            do {
                try await Task.sleep(for: .seconds(animation.duration))
            } catch {
                return
            }
            guard !Task.isCancelled, turn?.started == animation.started else { return }
            finishTurn(animation)
        }
        .onChange(of: reduceMotion) { _, reduced in
            if reduced, let turn { finishTurn(turn) }
        }
    }

    private func load(_ target: Target) async -> Spread {
        let (left, right) = await PreviewPhoto.loadSpread(first: target.first, second: target.second)
        let rightPage = target.second.flatMap { media in right.map { Page(media: media, photo: $0) } }
        return Spread(target: target, left: Page(media: target.first, photo: left), right: rightPage)
    }

    private func drag(_ distance: CGFloat, width: CGFloat) {
        guard let display, turn == nil, display.target == target else { return }
        guard abs(distance) >= 4, let destination = distance < 0 ? next : previous else {
            clearSwipe()
            return
        }
        if swipe?.target != destination {
            swipe = Swipe(target: destination)
            trackpadActivity(true)
        }
        guard var current = swipe else { return }
        let now = Date.now
        let elapsed = now.timeIntervalSince(current.sampleTime)
        if elapsed > 0.002 {
            let instantaneous = (abs(distance) - abs(current.distance)) / elapsed
            current.velocity = current.velocity * 0.45 + instantaneous * 0.55
            current.sampleTime = now
        }
        current.distance = distance
        current.phase = min(0.92, abs(distance) / max(100, min(250, width * 0.33)))
        swipe = current
    }

    private func release(_ cancelled: Bool) {
        guard let swipe, let display else { return }
        let quickFlick = swipe.phase >= 0.14 && swipe.velocity > 740 && swipe.sampleTime.timeIntervalSinceNow > -0.11
        let commit = !cancelled && (swipe.phase >= 0.35 || quickFlick)
        self.swipe = nil
        if let destination = swipe.destination, !reduceMotion, display.canTurn, destination.canTurn {
            turn = Turn(from: display, to: destination, firstPhase: swipe.phase, finalPhase: commit ? 1 : 0,
                        duration: commit ? 0.29 : 0.23, wasGesture: true)
        } else {
            if commit { navigate(swipe.target) }
            trackpadActivity(false)
        }
    }

    private func clearSwipe() {
        guard swipe != nil else { return }
        swipe = nil
        trackpadActivity(false)
    }

    private func finishTurn(_ animation: Turn) {
        turn = nil
        if animation.wasGesture {
            if animation.finalPhase == 1 {
                display = animation.to
                navigate(animation.to.target)
                announce(animation.to)
            }
            trackpadActivity(false)
        } else {
            announce(animation.to)
        }
    }

    private func announce(_ spread: Spread) {
        presented(spread.target.activePage)
        resolved(spread.left.media.id, spread.right?.media.id)
    }

    @ViewBuilder
    private func spread(_ spread: Spread, size: CGSize) -> some View {
        artwork(spread.slot(onRight: false), size: size)
        if spread.right != nil { artwork(spread.slot(onRight: true), size: size) }
    }

    @ViewBuilder
    private func turning(from source: Spread, to destination: Spread, phase: CGFloat, size: CGSize) -> some View {
        if phase >= 1 {
            spread(destination, size: size)
        } else if phase <= 0 {
            spread(source, size: size)
        } else {
            let startsOnRight = destination.target.position < source.target.position
            let opening = destination.slot(onRight: startsOnRight)
            let frontSlot = source.slot(onRight: startsOnRight)
            let backSlot = destination.slot(onRight: !startsOnRight)
            let start = rect(for: frontSlot, in: size)
            let end = rect(for: backSlot, in: size)

            if destination.right != nil {
                let aligned = rect(for: opening, in: size) == start
                artwork(opening, size: size).opacity(aligned ? 1 : min(1, phase * 5))
            }
            if source.right != nil {
                let stationary = source.slot(onRight: !startsOnRight)
                let aligned = rect(for: stationary, in: size) == end
                let settling = aligned ? 0 : min(1, max(0, (phase - 0.84) / 0.16))
                artwork(backSlot, size: size).opacity(settling)
                artwork(stationary, size: size).opacity(1 - settling)
            }
            if let front = frontSlot.page.paper, let back = backSlot.page.paper {
                ComicPageCurl(front: front, back: back, start: start, end: end, startsOnRight: startsOnRight, phase: phase)
            }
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
