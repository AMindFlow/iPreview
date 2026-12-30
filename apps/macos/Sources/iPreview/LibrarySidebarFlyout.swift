import SwiftUI

enum LibrarySidebarFlyoutKind: Hashable {
    case sources, albums, themes

    var title: String {
        switch self {
        case .sources: "源"
        case .albums: "合集"
        case .themes: "主题"
        }
    }
}

struct LibrarySidebarFlyout: View {
    struct Row: Identifiable {
        let id: String
        let title: String
        let symbol: String
        var selected = false
        var enabled = true
        var section: String? = nil
        var shortcut: String? = nil
        var suggestion: RecommendationRow? = nil
        let action: () -> Void
    }

    let kind: LibrarySidebarFlyoutKind
    let action: Row?
    let rows: [Row]
    let takesKeyboardFocus: Bool
    let dismiss: () -> Void
    let hover: (Bool) -> Void
    @FocusState private var focusedRow: String?

    static let visualGap: CGFloat = 4
    static let width: CGFloat = 240
    static let rowHeight: CGFloat = 30

    var naturalHeight: CGFloat {
        let actionHeight = action == nil ? 0 : Self.rowHeight + 4
        return max(64, 34 + actionHeight + CGFloat(rows.count) * Self.rowHeight
                   + CGFloat(rows.filter { $0.section != nil }.count) * 24)
    }

    var body: some View {
        HStack(spacing: 0) {
            Color.clear
                .frame(width: Self.visualGap)
                .contentShape(Rectangle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(kind.title).font(.headline)
                    .padding(.horizontal, 8)
                    .accessibilityAddTraits(.isHeader)
                if let action { rowView(action) }
                ScrollViewReader { reader in
                    ScrollView {
                        VStack(spacing: 0) {
                            ForEach(rows) { row in rowView(row) }
                        }
                    }
                    .onChange(of: focusedRow) { _, current in
                        if let current, current != action?.id { reader.scrollTo(current) }
                    }
                }
            }
            .padding(8)
            .frame(width: Self.width, alignment: .topLeading)
            .frame(maxHeight: .infinity, alignment: .topLeading)
            .background(.regularMaterial, in: .rect(cornerRadius: 10))
            .overlay {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(.primary.opacity(0.12))
                    .allowsHitTesting(false)
            }
            .shadow(color: .black.opacity(0.18), radius: 12, x: 0, y: 4)
        }
        .onHover(perform: hover)
        .accessibilityIdentifier("sidebar-flyout")
        .task(id: takesKeyboardFocus) {
            if takesKeyboardFocus {
                await Task.yield()
                if !Task.isCancelled {
                    focusedRow = rows.first { $0.enabled && $0.selected }?.id ?? selectableRows.first?.id
                }
            }
        }
        .onKeyPress { press in
            if ShortcutAction.railClose.matches(press) || ShortcutAction.railDismiss.matches(press) {
                dismiss()
                return .handled
            }
            let down = ShortcutAction.railDown.matches(press)
            guard down || ShortcutAction.railUp.matches(press) else { return .ignored }
            let selectable = selectableRows
            guard !selectable.isEmpty else { return .ignored }
            let current = selectable.firstIndex { $0.id == focusedRow } ?? (down ? -1 : selectable.count)
            focusedRow = selectable[min(max(0, current + (down ? 1 : -1)), selectable.count - 1)].id
            return .handled
        }
    }

    private var selectableRows: [Row] {
        ((action.map { [$0] } ?? []) + rows).filter(\.enabled)
    }

    @ViewBuilder
    private func rowView(_ row: Row) -> some View {
        if let section = row.section {
            Text(section)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8)
                .frame(height: 24)
                .accessibilityAddTraits(.isHeader)
        }
        if let suggestion = row.suggestion {
            suggestion.focused($focusedRow, equals: row.id).id(row.id)
        } else {
            standardRow(row)
        }
    }

    private func standardRow(_ row: Row) -> some View {
        Button(action: row.action) {
            Label(row.title, systemImage: row.symbol)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8)
                .frame(height: Self.rowHeight)
                .background(.tint.opacity(row.selected ? 0.15 : 0), in: .rect(cornerRadius: 6))
        }
        .buttonStyle(LibraryIconButtonStyle())
        .disabled(!row.enabled)
        .focused($focusedRow, equals: row.id)
        .accessibilityAddTraits(row.selected ? .isSelected : [])
        .help(row.shortcut.map { "\(row.title)（\($0)）" } ?? row.title)
        .id(row.id)
    }
}

// Track the stationary viewport. Resizing the recommendation list under the
// pointer must not lose the exit event, even when the sidebar scrolls.
@MainActor @Observable
final class SidebarHover {
    enum Region { case sources, albums, recommendations }
    private(set) var current: Region?
    @ObservationIgnored private var frames: [Region: CGRect] = [:]
    @ObservationIgnored private var point: CGPoint?

    func update(_ region: Region, frame: CGRect) {
        frames[region] = frame
        move(to: point)
    }

    func move(to point: CGPoint?) {
        self.point = point
        let next = point.flatMap { location in frames.first { $0.value.contains(location) }?.key }
        if next != current { current = next }
    }
}

struct SidebarSectionHeader: View {
    let title: String
    let symbol: String
    @Binding var expanded: Bool
    let addTitle: String
    let addHelp: String
    let canAdd: Bool
    let hovered: Bool
    let add: () -> Void
    @FocusState private var addFocused: Bool
    @AccessibilityFocusState private var addAccessibilityFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 4) {
            Button {
                withAnimation(reduceMotion ? nil : .smooth(duration: 0.22)) { expanded.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Label(title, systemImage: symbol)
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                        .opacity(hovered ? 1 : 0)
                }
                .frame(height: 28)
                .contentShape(Rectangle())
            }
            .buttonStyle(LibraryIconButtonStyle(hoverBackgroundOpacity: 0))
            .accessibilityLabel((expanded ? "收起" : "展开") + title)
            Spacer(minLength: 0)
            Button(action: add) {
                Image(systemName: "plus").frame(width: 26, height: 26)
                    .opacity(hovered || (canAdd && (addFocused || addAccessibilityFocused)) ? 1 : 0)
            }
            .buttonStyle(LibraryIconButtonStyle())
            .allowsHitTesting(hovered)
            .focused($addFocused)
            .accessibilityFocused($addAccessibilityFocused)
            // The picker can restore focus even when the browser has no focusable rows.
            .onChange(of: canAdd) { if canAdd { addFocused = false } }
            .disabled(!canAdd)
            .accessibilityLabel(addTitle)
            .help(addHelp)
        }
        .padding(.leading, 11).padding(.trailing, 4)
        .frame(height: 32)
        .contentShape(Rectangle())
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovered)
    }
}
