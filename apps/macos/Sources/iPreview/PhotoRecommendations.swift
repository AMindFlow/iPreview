import SwiftUI
import iPreviewCore

extension LibraryModel {
    func loadRecommendations(_ report: @escaping @MainActor @Sendable ([PhotoRecommendation], String) -> Void) async {
        guard let catalog else { return }
        report([], "正在整理推荐…")
        do {
            let managed = Set(snapshot.albums.flatMap(\.mediaIDs))
            let result = try await catalog.recommendations(for: snapshot.media, excluding: managed) { initial in
                if !Task.isCancelled { report(initial, "正在识别本机标签…") }
            }
            try Task.checkCancellation()
            report(result, result.isEmpty ? "暂无成组照片，可点击按人脸分组。" : "")
        } catch is CancellationError {
        } catch { report([], error.localizedDescription) }
    }
}

struct RecommendationBounds: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

struct RecommendationAnchor: View {
    @Binding var presentation: SearchTagStackPresentation
    @Binding var hovered: Bool
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button {
            presentation = presentation == .pinned ? .dismissed : .pinned
        } label: {
            Label("智能推荐", systemImage: "sparkles")
                .font(.callout.weight(.medium))
                .foregroundStyle(Color.ipreviewAccent)
                .padding(.vertical, 5).padding(.horizontal, 10)
                .modifier(StackedCards(depth: 2))
                .opacity(presentation.isExpanded ? 0 : 1)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .anchorPreference(key: RecommendationBounds.self, value: .bounds) { $0 }
        .onHover { inside in
            hovered = inside
            if inside && enabled && presentation == .closed { presentation = .hovered }
            if !inside && presentation == .dismissed { presentation = .closed }
        }
        .onChange(of: enabled) { _, enabled in
            if !enabled { hovered = false; presentation = .closed }
        }
        .onChange(of: presentation) { _, value in
            if value == .dismissed && !hovered { presentation = .closed }
        }
        .accessibilityIdentifier("photo-recommendations")
        .help("悬停展开，点击固定或收起。只推荐尚未加入合集的照片。")
    }
}

struct PhotoRecommendations: View {
    let model: LibraryModel
    @Binding var presentation: SearchTagStackPresentation
    let anchorHovered: Bool
    let anchor: CGRect
    let height: CGFloat
    let open: (PhotoRecommendation?, Bool) -> Void
    @ViewState private var groups: [PhotoRecommendation] = []
    @ViewState private var status = ""
    @ViewState private var inside = false
    @ViewState private var unfolded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let below = height - anchor.maxY
        let above = below < 242 && anchor.minY > below
        let available = max(1, (above ? anchor.minY : below) - 10)
        let panelHeight = min(available, 238, 14 + 36 * CGFloat(2 + groups.count + (status.isEmpty ? 0 : 1)) - 5)
        let top = above ? anchor.minY - panelHeight - 5 : anchor.maxY + 5
        let edge = RoundedRectangle(cornerRadius: 12)
        VStack(spacing: 0) {
            if !above { Color.clear.frame(height: anchor.height + 5).allowsHitTesting(false) }
            ScrollView {
                LazyVStack(spacing: 5) {
                    row("全部照片", symbol: "photo.on.rectangle", index: 0) { open(nil, false) }
                    row("按人脸分组", symbol: "person.2", index: 1) { open(nil, true) }
                    ForEach(Array(groups.enumerated()), id: \.element.id) { index, group in
                        row(group.name, symbol: "sparkles", index: index + 2, group: group) { open(group, false) }
                            .help("\(group.name) · \(group.dimension) · \(group.members.count) 张未整理照片")
                    }
                    if !status.isEmpty {
                        Text(status).font(.caption).foregroundStyle(.secondary).frame(minHeight: 31)
                    }
                }.padding(7)
            }
            .frame(height: panelHeight)
            .background {
                edge.fill(.regularMaterial).overlay { edge.strokeBorder(.primary.opacity(0.18)) }
                    .shadow(color: .black.opacity(0.14), radius: 8, y: 4)
            }
            if above { Color.clear.frame(height: anchor.height + 5).allowsHitTesting(false) }
        }
        .padding(.horizontal, 5)
        .onHover { inside = $0 }
        .offset(y: min(top, anchor.minY))
        .onChange(of: anchor, initial: true) { _, rect in
            if rect.maxY < 0 || rect.minY > height { presentation = .closed }
        }
        .task(id: inside || anchorHovered) {
            if !inside && !anchorHovered {
                try? await Task.sleep(for: .milliseconds(160))
                if !Task.isCancelled && presentation == .hovered { presentation = .closed }
            }
        }
        .task {
            if !reduceMotion {
                try? await Task.sleep(for: .milliseconds(16))
                withAnimation(.easeOut(duration: 0.20)) { unfolded = true }
            }
        }
        .task(id: model.snapshot.dataVersion) {
            await model.loadRecommendations { groups, status in
                self.groups = groups
                self.status = status
            }
        }
    }

    private func row(_ name: String, symbol: String, index: Int, group: PhotoRecommendation? = nil,
                     action: @escaping () -> Void) -> some View {
        let show = reduceMotion || unfolded
        let layer = CGFloat(min(index, 2))
        return Button {
            presentation = .dismissed
            action()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: symbol).foregroundStyle(Color.ipreviewAccent)
                Text(name).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                if let group {
                    Text("\(group.members.count)").monospacedDigit().foregroundStyle(.secondary)
                    Text(group.dimension).font(.caption2.weight(.medium)).padding(.horizontal, 5).padding(.vertical, 2)
                        .background(Color.ipreviewAccent.opacity(0.13), in: Capsule()).fixedSize()
                }
            }
            .font(.caption).padding(.horizontal, 7).frame(height: 31)
            .background { StackedCards.card(.controlBackgroundColor) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .scaleEffect(x: show ? 1 : 0.65, y: show ? 1 : 0.9, anchor: .leading)
        .offset(x: show ? 0 : layer * 5, y: show ? 0 : layer * 4 - CGFloat(index * 36))
        .opacity(show || index <= 2 ? 1 : 0)
        .zIndex(-Double(index))
    }
}
