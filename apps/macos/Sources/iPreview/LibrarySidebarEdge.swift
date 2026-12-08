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
        private static let revealBandWidth: CGFloat = 16
        private static let screenEdgeTolerance: CGFloat = 2
        private var enabled = false
        private var revealed = false
        private var width: CGFloat = 0
        private var holdsOpen = false
        private var change: ((Bool) -> Void)?
        private var pointerArea: NSTrackingArea?
        private var screenEdgeSampler: Timer?
        private var screenEdge: CGFloat?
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
            cancelDwell()
            updateScreenEdge()
            if geometryChanged { installArea() }
            evaluatePointer()
            if !enabled { trackedMenu = nil }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            cancelDwell()
            NotificationCenter.default.removeObserver(self)
            guard let window else {
                updateScreenEdge()
                return
            }
            let notifications = NotificationCenter.default
            notifications.addObserver(self, selector: #selector(windowBecameUnavailable),
                                      name: NSWindow.didResignKeyNotification, object: window)
            notifications.addObserver(self, selector: #selector(windowBecameUnavailable),
                                      name: NSWindow.willBeginSheetNotification, object: window)
            notifications.addObserver(self, selector: #selector(windowBecameAvailable),
                                      name: NSWindow.didBecomeKeyNotification, object: window)
            notifications.addObserver(self, selector: #selector(windowBecameAvailable),
                                      name: NSWindow.didEndSheetNotification, object: window)
            for notification in [NSWindow.didMoveNotification, NSWindow.didResizeNotification,
                                 NSWindow.didChangeScreenNotification] {
                notifications.addObserver(self, selector: #selector(windowGeometryChanged),
                                          name: notification, object: window)
            }
            notifications.addObserver(self, selector: #selector(menuStarted(_:)),
                                      name: NSMenu.didBeginTrackingNotification, object: nil)
            notifications.addObserver(self, selector: #selector(menuEnded(_:)),
                                      name: NSMenu.didEndTrackingNotification, object: nil)
            updateScreenEdge()
            installArea()
            evaluatePointer()
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            installArea()
        }

        override func mouseEntered(with event: NSEvent) { evaluatePointer() }
        override func mouseExited(with event: NSEvent) { evaluatePointer() }

        func stop() {
            enabled = false
            cancelDwell()
            stopScreenEdgeSampler()
            NotificationCenter.default.removeObserver(self)
        }

        private var trackingBounds: NSRect {
            let viewport = bounds.intersection(visibleRect)
            if revealed {
                return NSRect(x: viewport.minX, y: viewport.minY,
                              width: min(viewport.width, width + 16), height: viewport.height)
            }
            guard let window else { return .zero }
            let top = max(viewport.minY, convert(window.contentLayoutRect, from: nil).minY)
            return NSRect(x: viewport.minX, y: top, width: min(viewport.width, Self.revealBandWidth),
                          height: max(0, viewport.maxY - top - 8))
        }

        private var windowAvailable: Bool {
            guard let window else { return false }
            return window.isKeyWindow && window.attachedSheet == nil && NSApp.modalWindow == nil && NSApp.isActive
        }

        private var pointerInside: Bool {
            guard let window else { return false }
            let position = window.mouseLocationOutsideOfEventStream
            var point = convert(position, from: nil)
            let region = trackingBounds
            if let screenEdge, point.x < region.minX {
                let screenX = window.convertPoint(toScreen: position).x
                if (screenEdge...screenEdge + Self.screenEdgeTolerance).contains(screenX) {
                    point.x = region.minX
                }
            }
            return region.contains(point)
        }

        private func updateScreenEdge() {
            screenEdge = nil
            if enabled, let window, window.isKeyWindow, let screen = window.screen {
                let edge = convert(NSPoint(x: bounds.minX, y: bounds.midY), to: nil)
                let screenLeft = screen.frame.minX
                if abs(window.convertPoint(toScreen: edge).x - screenLeft) <= Self.screenEdgeTolerance {
                    screenEdge = screenLeft
                }
            }
            if screenEdge == nil {
                stopScreenEdgeSampler()
            } else if screenEdgeSampler == nil {
                // The window server may handle the physical edge without a tracking-area event.
                screenEdgeSampler = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated { self?.evaluatePointer() }
                }
            }
        }

        private func stopScreenEdgeSampler() {
            screenEdgeSampler?.invalidate()
            screenEdgeSampler = nil
            screenEdge = nil
        }

        private func installArea() {
            if let pointerArea { removeTrackingArea(pointerArea) }
            pointerArea = nil
            let region = trackingBounds
            guard enabled, !region.isEmpty else { return }
            var options: NSTrackingArea.Options = [.mouseEnteredAndExited, .activeInKeyWindow]
            if pointerInside { options.insert(.assumeInside) }
            let trackingArea = NSTrackingArea(rect: region, options: options, owner: self, userInfo: nil)
            addTrackingArea(trackingArea)
            pointerArea = trackingArea
        }

        private func evaluatePointer() {
            guard enabled, windowAvailable, !holdsOpen, trackedMenu == nil else {
                cancelDwell()
                return
            }
            let inside = pointerInside
            guard inside != revealed, revealed || NSEvent.pressedMouseButtons == 0 else {
                cancelDwell()
                return
            }
            guard pending == nil else { return }
            pending = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(inside ? 240 : 280)) }
                catch { return }
                guard let self, !Task.isCancelled else { return }
                pending = nil
                guard enabled, windowAvailable, pointerInside == inside,
                      revealed != inside, !holdsOpen, trackedMenu == nil else { return }
                if NSEvent.pressedMouseButtons != 0 {
                    if revealed { evaluatePointer() }
                    return
                }
                change?(inside)
            }
        }

        private func cancelDwell() {
            pending?.cancel()
            pending = nil
        }

        @objc private func windowBecameUnavailable() {
            cancelDwell()
            stopScreenEdgeSampler()
            if revealed { change?(false) }
        }

        @objc private func windowBecameAvailable() {
            updateScreenEdge()
            evaluatePointer()
        }

        @objc private func windowGeometryChanged() {
            updateScreenEdge()
            evaluatePointer()
        }

        @objc private func menuStarted(_ notification: Notification) {
            guard revealed, pointerInside, trackedMenu == nil, let menu = notification.object as? NSMenu else { return }
            trackedMenu = menu
            cancelDwell()
        }

        @objc private func menuEnded(_ notification: Notification) {
            guard trackedMenu === notification.object as? NSMenu else { return }
            trackedMenu = nil
            evaluatePointer()
        }
    }
}
