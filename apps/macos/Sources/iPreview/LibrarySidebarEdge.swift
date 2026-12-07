import AppKit
import SwiftUI

struct LibrarySidebarSlide: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let visible: Bool
    let width: CGFloat

    func body(content: Content) -> some View {
        content
            .offset(x: visible ? 0 : -width)
            .opacity(visible ? 1 : 0)
            .animation(reduceMotion ? nil : .easeInOut(duration: visible ? 0.22 : 0.18), value: visible)
            .allowsHitTesting(visible)
    }
}

/// A stationary window-content tracking region. It never becomes a click target.
struct LibrarySidebarEdge: NSViewRepresentable {
    let enabled: Bool
    let revealed: Bool
    let width: CGFloat
    let holdsOpen: Bool
    let change: (Bool) -> Void

    func makeNSView(context: Context) -> Tracker { Tracker() }

    func updateNSView(_ view: Tracker, context: Context) {
        view.configure(enabled: enabled, revealed: revealed, width: width, holdsOpen: holdsOpen, change: change)
    }

    static func dismantleNSView(_ view: Tracker, coordinator: ()) { view.stop() }

    final class Tracker: NSView {
        private var enabled = false
        private var revealed = false
        private var width: CGFloat = 0
        private var holdsOpen = false
        private var change: ((Bool) -> Void)?
        private var pointerArea: NSTrackingArea?
        private var pending: Task<Void, Never>?
        private weak var trackedMenu: NSMenu?

        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func configure(enabled: Bool, revealed: Bool, width: CGFloat, holdsOpen: Bool, change: @escaping (Bool) -> Void) {
            self.change = change
            let geometryChanged = self.enabled != enabled || self.revealed != revealed || self.width != width
            let holdChanged = self.holdsOpen != holdsOpen
            guard geometryChanged || holdChanged else { return }
            self.enabled = enabled
            self.revealed = revealed
            self.width = width
            self.holdsOpen = holdsOpen
            pending?.cancel()
            if geometryChanged { installArea() }
            if enabled && revealed { evaluatePointer() }
            if !enabled { trackedMenu = nil }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            guard let window else { return }
            let notifications = NotificationCenter.default
            notifications.addObserver(self, selector: #selector(windowBecameUnavailable),
                                      name: NSWindow.didResignKeyNotification, object: window)
            notifications.addObserver(self, selector: #selector(windowBecameUnavailable),
                                      name: NSWindow.willBeginSheetNotification, object: window)
            notifications.addObserver(self, selector: #selector(windowBecameAvailable),
                                      name: NSWindow.didBecomeKeyNotification, object: window)
            notifications.addObserver(self, selector: #selector(windowBecameAvailable),
                                      name: NSWindow.didEndSheetNotification, object: window)
            notifications.addObserver(self, selector: #selector(menuStarted(_:)),
                                      name: NSMenu.didBeginTrackingNotification, object: nil)
            notifications.addObserver(self, selector: #selector(menuEnded(_:)),
                                      name: NSMenu.didEndTrackingNotification, object: nil)
            installArea()
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            installArea()
        }

        override func mouseEntered(with event: NSEvent) { evaluatePointer() }
        override func mouseExited(with event: NSEvent) { evaluatePointer() }

        func stop() {
            pending?.cancel()
            NotificationCenter.default.removeObserver(self)
        }

        private var trackingBounds: NSRect {
            if revealed {
                NSRect(x: 0, y: 0, width: min(bounds.width, width + 16), height: bounds.height)
            } else {
                NSRect(x: 3, y: 0, width: 7, height: max(0, bounds.height - 8))
            }
        }

        private var windowAvailable: Bool {
            guard let window else { return false }
            return window.isKeyWindow && window.attachedSheet == nil && NSApp.modalWindow == nil && NSApp.isActive
        }

        private var pointerInside: Bool {
            guard let window else { return false }
            let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
            return trackingBounds.contains(point)
        }

        private func installArea() {
            if let pointerArea { removeTrackingArea(pointerArea) }
            pointerArea = nil
            let region = trackingBounds.intersection(visibleRect)
            guard enabled, !region.isEmpty else { return }
            var options: NSTrackingArea.Options = [.mouseEnteredAndExited, .activeInKeyWindow]
            if pointerInside { options.insert(.assumeInside) }
            let trackingArea = NSTrackingArea(rect: region, options: options, owner: self, userInfo: nil)
            addTrackingArea(trackingArea)
            pointerArea = trackingArea
        }

        private func evaluatePointer() {
            pending?.cancel()
            guard enabled, windowAvailable else { return }
            let inside = pointerInside
            guard inside != revealed, !holdsOpen, trackedMenu == nil else { return }
            pending = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(inside ? 240 : 280)) }
                catch { return }
                guard let self, enabled, windowAvailable, pointerInside == inside,
                      revealed != inside, !holdsOpen, trackedMenu == nil else { return }
                if NSEvent.pressedMouseButtons != 0 {
                    if revealed { evaluatePointer() }
                    return
                }
                change?(inside)
            }
        }

        @objc private func windowBecameUnavailable() {
            pending?.cancel()
            if revealed { change?(false) }
        }

        @objc private func windowBecameAvailable() {
            if revealed { evaluatePointer() }
        }

        @objc private func menuStarted(_ notification: Notification) {
            guard revealed, pointerInside, trackedMenu == nil, let menu = notification.object as? NSMenu else { return }
            trackedMenu = menu
            pending?.cancel()
        }

        @objc private func menuEnded(_ notification: Notification) {
            guard trackedMenu === notification.object as? NSMenu else { return }
            trackedMenu = nil
            evaluatePointer()
        }
    }
}
