import SwiftUI
import iPreviewCore

extension LibraryModel {
    func loadRecommendations(_ report: @escaping @MainActor @Sendable ([PhotoRecommendation], String) -> Void) async {
        guard let catalog else { return }
        do {
            let managed = Set(snapshot.albums.flatMap(\.mediaIDs))
            let result = try await catalog.recommendations(for: snapshot.media, excluding: managed) { groups in
                if !Task.isCancelled { report(groups, "正在本机分析…") }
            }
            try Task.checkCancellation()
            report(result, result.isEmpty ? "暂无推荐合集" : "")
        } catch is CancellationError {
        } catch { if !Task.isCancelled { report([], error.localizedDescription) } }
    }
}

struct PhotoRecommendations: View {
    @Binding var presentation: SearchTagStackPresentation
    let groups: [PhotoRecommendation]
    let status: String
    let showAll: () -> Void
    let row: (PhotoRecommendation) -> RecommendationRow
    @ViewState private var inside = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                presentation = presentation == .pinned ? .dismissed : .pinned
            } label: {
                HStack(spacing: 9) {
                    Image(systemName: "rectangle.stack")
                        .overlay(alignment: .topTrailing) {
                            Image(systemName: "sparkles").font(.system(size: 9, weight: .semibold)).offset(x: 4, y: -3)
                        }
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(Color.ipreviewAccent)
                        .frame(width: 17)
                    Text("推荐合集").fontWeight(.medium).lineLimit(1)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.caption2.weight(.semibold))
                        .rotationEffect(.degrees(presentation.isExpanded ? 90 : 0))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 10).frame(height: 34).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("photo-recommendations")
            .help("悬停展开，点击固定或收起。只推荐尚未加入合集的照片。")
            if presentation.isExpanded {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(groups) { group in row(group) }
                    if !status.isEmpty {
                        Text(status).font(.caption).foregroundStyle(.secondary).padding(.leading, 14)
                    }
                    Button(action: showAll) {
                        Label("全部照片", systemImage: "photo.on.rectangle")
                            .foregroundStyle(.secondary).padding(.leading, 14)
                            .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
                .transition(.opacity.combined(with: .offset(y: -4)))
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: presentation.isExpanded)
        .contentShape(Rectangle())
        .onHover { hovering in
            inside = hovering
            if hovering && enabled && presentation == .closed { presentation = .hovered }
        }
        .onChange(of: enabled) { _, enabled in
            if !enabled { inside = false; presentation = .closed }
        }
        .task(id: inside || presentation == .pinned) {
            if !inside && presentation != .pinned {
                try? await Task.sleep(for: .milliseconds(180))
                if !Task.isCancelled { presentation = .closed }
            }
        }
    }
}

struct RecommendationRow: View {
    let group: PhotoRecommendation
    let canMerge: Bool
    let open: () -> Void
    let merge: () -> Void
    let hide: () -> Void
    @ViewState private var hovered = false

    var body: some View {
        HStack(spacing: 3) {
            Button(action: open) {
                HStack(spacing: 5) {
                    Image(systemName: "sparkles").font(.caption)
                        .foregroundStyle(Color.ipreviewAccent).frame(width: 15)
                    Text(group.name).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                    Text("\(group.members.count)").font(.caption).monospacedDigit().foregroundStyle(.secondary)
                    Text(group.dimension).font(.caption2.weight(.medium))
                        .padding(.horizontal, 5).padding(.vertical, 2)
                        .background(.tint.opacity(0.10), in: Capsule()).fixedSize()
                }
                .frame(height: 30).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("\(group.name) · \(group.members.count) 张")
            if canMerge && hovered {
                Button(action: merge) { Image(systemName: "rectangle.stack.badge.plus") }
                    .buttonStyle(.plain).help("并入已有合集…")
            }
        }
        .padding(.leading, 15).padding(.trailing, 7)
        .foregroundStyle(.secondary)
        .background(.primary.opacity(hovered ? 0.055 : 0), in: .rect(cornerRadius: 8))
        .overlay(alignment: .topLeading) {
            if hovered {
                Button(action: hide) {
                    Image(systemName: "xmark.circle.fill").symbolRenderingMode(.hierarchical)
                        .frame(width: 18, height: 18).contentShape(Rectangle())
                }
                .buttonStyle(.plain).help("隐藏这条推荐，可在设置中恢复")
            }
        }
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .contextMenu {
            if canMerge { Button("并入已有合集…", action: merge) }
            Button("隐藏这条推荐", action: hide)
        }
        .accessibilityAction(named: "隐藏这条推荐", hide)
    }
}

struct MergeRecommendationSheet: View {
    let group: PhotoRecommendation
    let albums: [VirtualAlbum]
    let merge: (Int64) -> Void
    @ViewState private var target: Int64?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("并入已有合集").font(.headline)
            Text("将「\(group.name)」的 \(group.members.count) 张照片加入所选合集，已有成员不会重复添加。")
            Picker("目标合集", selection: $target) {
                Text("选择合集…").tag(Int64?.none)
                ForEach(albums) { album in Text(album.name).tag(Optional(album.id)) }
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("并入") {
                    if let target { dismiss(); merge(target) }
                }.disabled(target == nil).keyboardShortcut(.defaultAction)
            }
        }.padding(24).frame(width: 380)
    }
}
