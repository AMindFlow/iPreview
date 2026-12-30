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
    let inside: Bool
    let groups: [PhotoRecommendation]
    let status: String
    let showAll: () -> Void
    let row: (PhotoRecommendation) -> RecommendationRow
    @FocusState private var focusedRow: PhotoRecommendation.ID?
    @FocusState private var allFocused: Bool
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
            .buttonStyle(LibraryIconButtonStyle())
            .accessibilityIdentifier("photo-recommendations")
            .help("悬停展开，点击固定或收起。只推荐尚未加入合集的照片。")
            RecommendationReveal(fraction: presentation.isExpanded ? 1 : 0) {
                LazyVStack(alignment: .leading, spacing: 1) {
                    Button(action: showAll) {
                        Label("全部照片", systemImage: "photo.on.rectangle")
                            .foregroundStyle(.secondary).padding(.leading, 14)
                            .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
                            .contentShape(Rectangle())
                    }.buttonStyle(LibraryIconButtonStyle()).focused($allFocused)
                    ForEach(groups) { group in
                        row(group).focused($focusedRow, equals: group.id)
                    }
                    if !status.isEmpty {
                        Text(status).font(.caption).foregroundStyle(.secondary).padding(.leading, 14)
                    }
                }
                .opacity(presentation.isExpanded ? 1 : 0)
            }
            .clipped()
            .disabled(!presentation.isExpanded)
            .allowsHitTesting(presentation.isExpanded)
            .accessibilityHidden(!presentation.isExpanded)
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.26), value: presentation.isExpanded)
        .contentShape(Rectangle())
        .onChange(of: inside, initial: true) { _, inside in
            if inside && enabled && presentation == .closed { presentation = .hovered }
            if !inside && presentation == .dismissed { presentation = .closed }
        }
        .onChange(of: focusedRow != nil || allFocused) { _, focused in
            // Only keyboard navigation can extend a peek. Restored focus from
            // a page change or sheet dismissal must not pin the list.
            if focused && presentation == .hovered && NSApp.currentEvent?.type == .keyDown {
                presentation = .focused
            } else if !focused && presentation == .focused {
                presentation = .hovered
            }
        }
        .onChange(of: presentation) { _, state in
            // A keyboard dismissal outside the list has no subsequent pointer exit.
            if state == .dismissed && !inside { presentation = .closed }
        }
        .onChange(of: enabled) { _, enabled in
            if !enabled { presentation = .closed }
            else if inside { presentation = .hovered }
        }
        .task(id: !inside && presentation == .hovered) {
            guard !inside && presentation == .hovered else { return }
            try? await Task.sleep(for: .milliseconds(180))
            if !Task.isCancelled && presentation == .hovered { presentation = .closed }
        }
    }
}

// Reveal the list from its top edge without compressing the text or moving the header.
private struct RecommendationReveal: SwiftUI.Layout {
    var fraction: CGFloat
    var animatableData: CGFloat {
        get { fraction }
        set { fraction = newValue }
    }

    // SwiftUI rebuilds the cache when the rows change. Reuse their natural height between frames.
    struct Cache {
        var width: CGFloat?
        var size: CGSize?
    }

    func makeCache(subviews: Subviews) -> Cache { Cache() }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        let size: CGSize
        if cache.width == proposal.width, let measured = cache.size {
            size = measured
        } else {
            size = subviews[0].sizeThatFits(.init(width: proposal.width, height: nil))
            cache = Cache(width: proposal.width, size: size)
        }
        return CGSize(width: size.width, height: size.height * fraction)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        subviews[0].place(at: bounds.origin, anchor: .topLeading, proposal: .init(width: bounds.width, height: nil))
    }
}

struct RecommendationRow: View {
    let group: PhotoRecommendation
    let canMerge: Bool
    let open: () -> Void
    let merge: () -> Void
    let hide: () -> Void
    @ViewState private var hovered = false
    @ViewState private var actionsReady = false
    @Environment(\.isEnabled) private var enabled

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: open) {
            HStack(spacing: 5) {
                Image(systemName: "sparkles").font(.caption)
                    .foregroundStyle(Color.ipreviewAccent).frame(width: 15)
                Text(group.name).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                HStack(spacing: 5) {
                    Text("\(group.members.count)").font(.caption).monospacedDigit()
                    Text(group.dimension).font(.caption2.weight(.medium))
                        .padding(.horizontal, 5).padding(.vertical, 2)
                        .background(.tint.opacity(0.10), in: Capsule())
                }
                .fixedSize()
                .frame(minWidth: 52, alignment: .trailing)
                .opacity(hovered ? 0 : 1)
            }
            .frame(height: 30).contentShape(Rectangle())
        }
        .buttonStyle(LibraryIconButtonStyle())
        .accessibilityLabel("\(group.name) · \(group.dimension) · \(group.members.count) 张")
        .help(group.name)
        .overlay(alignment: .trailing) {
            HStack(spacing: 2) {
                if canMerge {
                    Button(action: merge) {
                        MergeAlbumIcon()
                            .frame(width: 25, height: 28).contentShape(Rectangle())
                    }
                    .accessibilityLabel("并入已有合集").help("并入已有合集…")
                }
                Button(action: hide) {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.red)
                        .frame(width: 25, height: 28).contentShape(Rectangle())
                }
                .accessibilityLabel("隐藏这条推荐").help("隐藏这条推荐，可在设置中恢复")
            }
            .buttonStyle(LibraryIconButtonStyle())
            .opacity(hovered ? 1 : 0)
            .offset(x: hovered || !enabled || reduceMotion ? 0 : 18)
            .allowsHitTesting(hovered)
            .disabled(!actionsReady)
            .accessibilityHidden(!actionsReady)
        }
        .clipped()
        .padding(.leading, 15).padding(.trailing, 7)
        .foregroundStyle(.secondary)
        .animation(reduceMotion ? nil : .smooth(duration: 0.18), value: hovered)
        .contentShape(Rectangle())
        .onHover { inside in
            let next = inside && enabled
            guard hovered != next else { return }
            hovered = next
            actionsReady = next && reduceMotion
        }
        .onChange(of: enabled) { _, enabled in
            if !enabled { hovered = false; actionsReady = false }
        }
        .task(id: hovered) {
            guard hovered, !reduceMotion else { return }
            try? await Task.sleep(for: .milliseconds(150))
            if !Task.isCancelled { actionsReady = true }
        }
        .contextMenu {
            if canMerge { Button("并入已有合集…", action: merge) }
            Button("隐藏这条推荐", action: hide)
        }
        .accessibilityActions {
            if canMerge { Button("并入已有合集", action: merge) }
            Button("隐藏这条推荐", action: hide)
        }
    }
}

private struct MergeAlbumIcon: View {
    var body: some View {
        Path { path in
            path.addLines([CGPoint(x: 7, y: 7), CGPoint(x: 5, y: 5), CGPoint(x: 2, y: 5)])
            path.addQuadCurve(to: CGPoint(x: 1, y: 6), control: CGPoint(x: 1, y: 5))
            path.addLine(to: CGPoint(x: 1, y: 15))
            path.addQuadCurve(to: CGPoint(x: 2, y: 16), control: CGPoint(x: 1, y: 16))
            path.addLine(to: CGPoint(x: 16, y: 16))
            path.addQuadCurve(to: CGPoint(x: 17, y: 15), control: CGPoint(x: 17, y: 16))
            path.addLine(to: CGPoint(x: 17, y: 8))
            path.addQuadCurve(to: CGPoint(x: 16, y: 7), control: CGPoint(x: 17, y: 7))
            path.addLine(to: CGPoint(x: 13, y: 7))
            path.addLines([CGPoint(x: 7.5, y: 4.5), CGPoint(x: 7.5, y: 1), CGPoint(x: 13, y: 1),
                           CGPoint(x: 15.5, y: 3.5), CGPoint(x: 15.5, y: 7)])
            path.addLines([CGPoint(x: 13, y: 1), CGPoint(x: 13, y: 3.5), CGPoint(x: 15.5, y: 3.5)])
            path.addLines([CGPoint(x: 10, y: 5.5), CGPoint(x: 10, y: 13)])
            path.addLines([CGPoint(x: 7.25, y: 10.25), CGPoint(x: 10, y: 13), CGPoint(x: 12.75, y: 10.25)])
        }
        .stroke(style: StrokeStyle(lineWidth: 1.35, lineCap: .round, lineJoin: .round))
        .frame(width: 18, height: 18)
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
