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
            report(result, result.isEmpty ? "暂无成组照片，可在全部照片中识别人物。" : "")
        } catch is CancellationError {
        } catch { report([], error.localizedDescription) }
    }
}

struct PhotoRecommendations: View {
    let model: LibraryModel
    let open: (PhotoRecommendation?) -> Void
    @ViewState private var expanded = false
    @ViewState private var pinned = false
    @ViewState private var groups: [PhotoRecommendation] = []
    @ViewState private var status = ""
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 2) {
            Button {
                pinned.toggle()
                expanded = pinned
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "square.3.layers.3d")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(LinearGradient(colors: [.cyan, .indigo], startPoint: .top, endPoint: .bottom))
                    Text("智能推荐").fontWeight(.medium).lineLimit(1).minimumScaleFactor(0.8)
                    Spacer(minLength: 0)
                    Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.caption2)
                }
                .padding(.horizontal, 7).frame(height: 32)
                .background(Color.ipreviewAccent.opacity(0.10), in: .rect(cornerRadius: 8))
                .background {
                    if !expanded {
                        ForEach(1...2, id: \.self) { layer in
                            RoundedRectangle(cornerRadius: 7)
                                .fill(Color.ipreviewAccent.opacity(0.08))
                                .padding(.horizontal, CGFloat(layer * 4)).offset(y: CGFloat(layer * 3))
                        }
                    }
                }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("photo-recommendations")
            .help("悬停展开，点击固定或收起。只推荐尚未加入合集的照片。")
            if expanded {
                row("全部照片", badge: "筛选", symbol: "photo.on.rectangle") { open(nil) }
                if !status.isEmpty { Text(status).font(.caption).foregroundStyle(.secondary).padding(5) }
                LazyVStack(spacing: 1) {
                    ForEach(groups) { group in
                        row(group.name, badge: group.dimension, symbol: "sparkles", count: group.members.count) {
                            open(group)
                        }
                        .help("\(group.name) · \(group.dimension) · \(group.members.count) 张未整理照片")
                    }
                }
                .task(id: model.snapshot.dataVersion) {
                    await model.loadRecommendations { groups, status in
                        self.groups = groups
                        self.status = status
                    }
                }
            }
        }
        .padding(.bottom, expanded ? 0 : 6)
        .contentShape(Rectangle())
        .onHover { if enabled && !pinned { expanded = $0 } }
        .onChange(of: enabled) { if !enabled { expanded = false; pinned = false } }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: expanded)
    }

    private func row(_ name: String, badge: String, symbol: String, count: Int? = nil,
                     action: @escaping () -> Void) -> some View {
        Button {
            pinned = false
            expanded = false
            action()
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                if count != nil {
                    Text(name).font(.callout.weight(.medium)).lineLimit(1).minimumScaleFactor(0.78)
                        .truncationMode(.middle)
                }
                HStack(spacing: 4) {
                    Image(systemName: symbol).foregroundStyle(Color.ipreviewAccent)
                    if let count {
                        Text("\(count) 张").monospacedDigit().foregroundStyle(.secondary)
                    } else {
                        Text(name).lineLimit(1).minimumScaleFactor(0.85)
                    }
                    Spacer(minLength: 0)
                    Text(badge).font(.caption2.weight(.medium)).padding(.horizontal, 5).padding(.vertical, 2)
                        .background(Color.ipreviewAccent.opacity(0.13), in: Capsule()).fixedSize()
                }.font(.caption)
            }
            .padding(.horizontal, 6).padding(.vertical, 6)
            .background(Color.ipreviewAccent.opacity(count == nil ? 0 : 0.045), in: .rect(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
