import AppKit
import SwiftUI

struct HorizontalTrackpadWheel: NSViewRepresentable {
    let onMove: (CGFloat) -> Void
    let onEnd: (Bool) -> Void
    var axisThreshold: CGFloat = 0

    func makeNSView(context: Context) -> WheelView { WheelView() }

    func updateNSView(_ view: WheelView, context: Context) {
        view.onMove = onMove
        view.onEnd = onEnd
        view.axisThreshold = axisThreshold
    }

    static func dismantleNSView(_ view: WheelView, coordinator: ()) { view.stop() }

    final class WheelView: NSView {
        var onMove: ((CGFloat) -> Void)?
        var onEnd: ((Bool) -> Void)?
        var axisThreshold: CGFloat = 0
        private var monitor: Any?
        private var active = false
        private var horizontal: Bool?
        private var distance: CGFloat = 0
        private var verticalDistance: CGFloat = 0

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self else { return event }
                return scroll(event)
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            resetGesture()
        }

        private func scroll(_ event: NSEvent) -> NSEvent? {
            guard let window, event.window === window, window.isKeyWindow, event.hasPreciseScrollingDeltas,
                  event.momentumPhase.isEmpty, !event.phase.isEmpty else { return event }
            let inside = visibleRect.contains(convert(event.locationInWindow, from: nil))
            if event.phase.contains(.began) {
                if horizontal == true { onEnd?(true) }
                resetGesture()
                active = inside
            }
            guard active else { return event }
            if !inside || event.phase.contains(.cancelled) || event.phase.contains(.ended) {
                let handled = horizontal == true
                resetGesture()
                if handled { onEnd?(!inside || event.phase.contains(.cancelled)) }
                return handled && inside ? nil : event
            }
            let x = event.scrollingDeltaX
            distance += event.isDirectionInvertedFromDevice ? x : -x
            if horizontal == nil {
                verticalDistance += event.scrollingDeltaY
                let intent = max(abs(distance), abs(verticalDistance))
                if intent > 0 && intent >= axisThreshold {
                    horizontal = abs(distance) > abs(verticalDistance)
                }
            }
            guard horizontal == true else { return event }
            onMove?(distance)
            return nil
        }

        private func resetGesture() {
            active = false
            horizontal = nil
            distance = 0
            verticalDistance = 0
        }
    }
}
