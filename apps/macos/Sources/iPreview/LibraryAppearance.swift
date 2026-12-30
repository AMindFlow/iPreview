import AppKit
import SwiftUI
import iPreviewCore

enum LibrarySidebarCollapse: String, CaseIterable {
    case hidden, compact

    var title: String {
        switch self {
        case .hidden: "全部收起"
        case .compact: "简洁模式"
        }
    }
}

enum LibraryTheme: String, CaseIterable {
    case system, light, dark

    var next: Self {
        switch self {
        case .system: .light
        case .light: .dark
        case .dark: .system
        }
    }

    var title: String {
        switch self {
        case .system: "跟随系统"
        case .light: "浅色"
        case .dark: "深色"
        }
    }

    var symbol: String {
        switch self {
        case .system: "display"
        case .light: "sun.max"
        case .dark: "moon"
        }
    }

    var appearance: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
}

extension iPreviewCore.Layout {
    var sidebarSymbol: String {
        switch self {
        case .flat: "folder"
        case .creator: "person.crop.circle"
        case .multiCreator: "person.2"
        }
    }
}

extension LibraryPage {
    var indexedDirectory: LibraryPage? {
        switch self {
        case .creator, .folder: self
        default: nil
        }
    }

    func renamedDirectory(in edit: SourceNameEdit, to newPath: String) -> LibraryPage? {
        renamedDirectory(source: edit.source.id, from: edit.path, to: newPath)
    }

    func renamedDirectory(source: Int64, from oldPath: String, to newPath: String) -> LibraryPage? {
        guard sourceID == source else { return nil }
        switch self {
        case .creator(let id, let path) where path.utf8.elementsEqual(oldPath.utf8):
            return .creator(id, newPath)
        case .folder(let id, let path) where path.utf8.elementsEqual(oldPath.utf8) || path.utf8.starts(with: (oldPath + "/").utf8):
            return .folder(id, newPath + String(decoding: path.utf8.dropFirst(oldPath.utf8.count), as: UTF8.self))
        default:
            return nil
        }
    }
}

struct OutsideClickBoundary: NSViewRepresentable {
    let onOutsideClick: () -> Void

    func makeNSView(context: Context) -> BoundaryView {
        BoundaryView()
    }

    func updateNSView(_ view: BoundaryView, context: Context) {
        view.onOutsideClick = onOutsideClick
    }

    static func dismantleNSView(_ view: BoundaryView, coordinator: ()) {
        view.removeMonitor()
    }

    final class BoundaryView: NSView {
        var onOutsideClick: (() -> Void)?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            removeMonitor()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseUp, .rightMouseUp, .otherMouseUp]) { [weak self] event in
                if let self, let onOutsideClick, event.window == window,
                   !visibleRect.contains(convert(event.locationInWindow, from: nil)) {
                    // Keep the click available to the control that received it.
                    DispatchQueue.main.async { onOutsideClick() }
                }
                return event
            }
        }

        func removeMonitor() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }
    }
}

extension View {
    @ViewBuilder
    func libraryGlassButton() -> some View {
        if #available(macOS 26, *) {
            buttonStyle(.glass)
        } else {
            buttonStyle(.bordered)
        }
    }
}

struct LibraryTitleEdit {
    enum Target {
        case album(VirtualAlbum)
        case directory(SourceNameEdit)
    }

    let id = UUID()
    let page: LibraryPage
    let target: Target

    var name: String {
        switch target {
        case .album(let album): album.name
        case .directory(let edit): edit.name
        }
    }

    var placeholder: String {
        switch target {
        case .album: "合集名称"
        case .directory: "文件夹名称"
        }
    }

    var controlID: String {
        switch target {
        case .album: "virtual-album"
        case .directory: "source-directory"
        }
    }
}

enum LibraryTitleBarLayout {
    static let buttonSize: CGFloat = 26
}

struct LibraryTitleBarClearance: ViewModifier {
    @State private var overlap: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .padding(.top, overlap)
            .background {
                TitleBarOverlapView { inset in overlap = inset }
                    .accessibilityHidden(true)
            }
    }

    private struct TitleBarOverlapView: NSViewRepresentable {
        let update: (CGFloat) -> Void

        func makeNSView(context: Context) -> Probe { Probe() }

        func updateNSView(_ view: Probe, context: Context) {
            view.update = update
            view.measure()
        }

        final class Probe: NSView {
            var update: ((CGFloat) -> Void)?
            private var contentLayoutObservation: NSKeyValueObservation?
            private var lastOverlap: CGFloat = 0

            override func hitTest(_ point: NSPoint) -> NSView? { nil }

            override func viewDidMoveToWindow() {
                super.viewDidMoveToWindow()
                contentLayoutObservation = window?.observe(\.contentLayoutRect) { [weak self] _, _ in
                    Task { @MainActor [weak self] in self?.measure() }
                }
                measure()
            }

            override func layout() {
                super.layout()
                measure()
            }

            func measure() {
                guard let window, !bounds.isEmpty else { return }
                // The split view may already put its detail below the title bar.
                // Reserve only the part that actually overlaps the native chrome.
                let inset = max(0, convert(bounds, to: nil).maxY - window.contentLayoutRect.maxY)
                guard inset != lastOverlap else { return }
                lastOverlap = inset
                Task { @MainActor [weak self] in
                    guard let self, self.window === window, self.lastOverlap == inset else { return }
                    self.update?(inset)
                }
            }
        }
    }
}

struct LibraryTitleBarControls<Controls: View>: NSViewRepresentable {
    let sidebarWidth: CGFloat?
    let controls: Controls
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeNSView(context: Context) -> AttachmentView {
        AttachmentView(sidebarWidth: sidebarWidth, controls: controls)
    }

    func updateNSView(_ view: AttachmentView, context: Context) {
        let visibilityChanged = (view.sidebarWidth == nil) != (sidebarWidth == nil)
        view.host.rootView = controls
        view.sidebarWidth = sidebarWidth
        view.updateWidth(animated: visibilityChanged && !reduceMotion)
    }

    static func dismantleNSView(_ view: AttachmentView, coordinator: ()) {
        view.uninstall()
    }

    final class AttachmentView: NSView {
        let host: NSHostingView<Controls>
        var sidebarWidth: CGFloat?
        private let accessory = TitleBarAccessory()
        private weak var installedWindow: NSWindow?
        private var targetWidth: CGFloat?

        init(sidebarWidth: CGFloat?, controls: Controls) {
            self.sidebarWidth = sidebarWidth
            host = NSHostingView(rootView: controls)
            super.init(frame: .zero)
            host.sizingOptions = []
            host.safeAreaRegions = []
            host.frame = NSRect(x: 0, y: 0, width: LibraryTitleBarLayout.buttonSize,
                                height: LibraryTitleBarLayout.buttonSize)
            accessory.view = host
            accessory.layoutAttribute = .left
            accessory.onLayout = { [weak self] in self?.updateWidth() }
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            uninstall()
            super.viewWillMove(toWindow: newWindow)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            window.addTitlebarAccessoryViewController(accessory)
            installedWindow = window
            updateWidth()
        }

        func updateWidth(animated: Bool = false) {
            guard installedWindow != nil else { return }
            let leading = host.convert(host.bounds, to: nil).minX
            let width = max(LibraryTitleBarLayout.buttonSize, (sidebarWidth ?? 0) - leading - 8)
            if let targetWidth, abs(targetWidth - width) <= 0.5 { return }
            targetWidth = width
            if animated {
                NSAnimationContext.runAnimationGroup { animation in
                    animation.duration = 0.24
                    host.animator().setFrameSize(NSSize(width: width, height: host.frame.height))
                }
            } else {
                host.setFrameSize(NSSize(width: width, height: host.frame.height))
            }
        }

        func uninstall() {
            if let window = installedWindow,
               let index = window.titlebarAccessoryViewControllers.firstIndex(of: accessory) {
                window.removeTitlebarAccessoryViewController(at: index)
            }
            installedWindow = nil
            targetWidth = nil
        }
    }
}

struct LibraryThemeButton: View {
    @Binding var theme: LibraryTheme
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false
    @State private var showingMenu = false

    var body: some View {
        let size = LibraryTitleBarLayout.buttonSize
        Button {
            if NSEvent.modifierFlags.contains(.option) {
                showingMenu = true
            } else {
                theme = theme.next
            }
        } label: {
            Group {
                if hovering && isEnabled {
                    LibraryThemeSwitchGlyph()
                } else {
                    Image(systemName: theme.symbol)
                        .font(.system(size: 14, weight: .medium))
                }
            }
            .frame(width: size, height: size)
        }
        .buttonStyle(LibraryIconButtonStyle())
        .onHover { hovering in
            self.hovering = hovering
            if isEnabled && hovering && NSEvent.modifierFlags.contains(.option) { showingMenu = true }
        }
        .onModifierKeysChanged(mask: .option) { _, keys in
            if isEnabled && hovering && keys.contains(.option) { showingMenu = true }
        }
        .onChange(of: isEnabled) { _, enabled in
            if !enabled { showingMenu = false }
        }
        .accessibilityLabel("主题：\(theme.title)")
        .accessibilityIdentifier("library-theme")
        .accessibilityAction(named: Text("选择主题")) { showingMenu = true }
        .help("点击依次切换跟随系统、浅色、深色。按住 Option 显示主题菜单。")
        .popover(isPresented: $showingMenu, arrowEdge: .top) {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(LibraryTheme.allCases, id: \.self) { option in
                    Button {
                        theme = option
                        showingMenu = false
                    } label: {
                        HStack {
                            Label(option.title, systemImage: option.symbol)
                            Spacer()
                            Image(systemName: "checkmark")
                                .opacity(theme == option ? 1 : 0)
                                .accessibilityHidden(true)
                        }
                        .frame(minWidth: 114)
                        .padding(.horizontal, 8)
                        .frame(height: 24)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(theme == option ? .isSelected : [])
                }
            }
            .padding(8)
        }
    }
}

private struct LibraryThemeSwitchGlyph: View {
    var body: some View {
        Canvas { context, size in
            let side = size.width
            let center = side / 2
            let gap: CGFloat = 1.3
            let font = Font.system(size: 14, weight: .medium)

            var sun = context
            sun.clip(to: Path { path in
                path.addLines([.zero, CGPoint(x: side - gap, y: 0), CGPoint(x: 0, y: side - gap)])
                path.closeSubpath()
            })
            sun.draw(Text(Image(systemName: "sun.max")).font(font), at: CGPoint(x: center - 1, y: center - 1))

            var moon = context
            moon.clip(to: Path { path in
                path.addLines([CGPoint(x: side, y: side), CGPoint(x: side, y: gap), CGPoint(x: gap, y: side)])
                path.closeSubpath()
            })
            moon.draw(Text(Image(systemName: "moon")).font(font), at: CGPoint(x: center + 1, y: center + 1))

            context.stroke(Path { path in
                path.move(to: CGPoint(x: 1.5, y: side - 1.5))
                path.addLine(to: CGPoint(x: side - 1.5, y: 1.5))
            }, with: .foreground, style: StrokeStyle(lineWidth: 1, lineCap: .round))
        }
        .frame(width: 18, height: 18)
    }
}

struct LibraryIconButtonStyle: ButtonStyle {
    var showsBackground = true
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(isHovered && isEnabled ? .primary : .secondary)
            .background {
                if showsBackground {
                    RoundedRectangle(cornerRadius: 5)
                        .fill(.primary.opacity(configuration.isPressed ? 0.14 : 0.08))
                        .opacity(isEnabled && (isHovered || configuration.isPressed) ? 1 : 0)
                        .frame(minWidth: 26, minHeight: 26)
                }
            }
            .opacity(isEnabled ? 1 : 0.4)
            .contentShape(Rectangle())
            .onHover { isHovered = $0 }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovered)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

struct EmptyAlbumAddButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 15)
        let isPressed = isEnabled && configuration.isPressed
        let highlighted = isEnabled && (isHovered || isPressed)
        let highlight = contrast == .increased ? Color.primary : Color.ipreviewAccent

        configuration.label
            .frame(width: 74, height: 70)
            .background(isPressed ? Color.primary.opacity(0.14) : Color.mediaSurface.opacity(0.48), in: shape)
            .overlay {
                shape.strokeBorder(highlight, lineWidth: isPressed ? 2 : 1.5)
                    .opacity(highlighted ? 1 : 0)
                    .allowsHitTesting(false)
            }
            .opacity(isEnabled ? 1 : 0.4)
            .contentShape(Rectangle())
            .onHover { isHovered = $0 }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: highlighted)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isPressed)
    }
}

struct LibraryBrowseModePicker: View {
    @Binding var selection: MediaBrowseMode
    @FocusState private var keyboardFocus: MediaBrowseMode?

    var body: some View {
        Group {
            if #available(macOS 26, *) {
                buttons.glassEffect(.clear, in: .capsule)
            } else {
                buttons
                    .background(.regularMaterial, in: Capsule())
                    .overlay {
                        Capsule().strokeBorder(.quaternary)
                            .allowsHitTesting(false)
                    }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("浏览视图")
    }

    private var buttons: some View {
        HStack(spacing: 3) {
            ForEach(MediaBrowseMode.allCases) { mode in
                Button { selection = mode } label: {
                    Image(systemName: mode.symbol)
                        .font(.system(size: 14, weight: .medium))
                        .frame(width: 30, height: 30)
                }
                .buttonStyle(LibraryBrowseModeButtonStyle(selected: mode == selection, focused: mode == keyboardFocus))
                .focused($keyboardFocus, equals: mode)
                .accessibilityLabel(mode.title)
                .accessibilityIdentifier(mode.symbol)
                .accessibilityAddTraits(mode == selection ? .isSelected : [])
                .help("\(mode.title)（\(mode.shortcutAction.label)）")
            }
        }
        .padding(4)
    }
}

private struct LibraryBrowseModeButtonStyle: ButtonStyle {
    let selected: Bool
    let focused: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        let highlight = colorScheme == .dark ? Color.white : Color.black
        let tint = configuration.isPressed ? 0.26 : selected ? 0.20 : 0.10
        configuration.label
            .foregroundStyle(.primary)
            .background {
                Circle()
                    .fill(highlight.opacity(tint))
                    .opacity(selected || isHovered || configuration.isPressed ? 1 : 0)
            }
            .overlay {
                if focused {
                    Circle().strokeBorder(Color.accentColor, lineWidth: 2)
                        .allowsHitTesting(false)
                }
            }
            .opacity(isEnabled ? 1 : 0.4)
            .contentShape(Circle())
            .onHover { isHovered = $0 }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: selected)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovered)
    }
}

private final class TitleBarAccessory: NSTitlebarAccessoryViewController {
    var onLayout: (() -> Void)?

    override func viewDidLayout() {
        super.viewDidLayout()
        onLayout?()
    }
}
