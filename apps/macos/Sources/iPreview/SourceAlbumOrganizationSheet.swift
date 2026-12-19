import SwiftUI
import iPreviewCore

enum AlbumOrganizationTarget: Identifiable {
    case cover(name: String, key: SourceAlbumKey, media: [Media])
    case addTag(SourceAlbumKey)
    case tags

    enum ID: Hashable {
        case cover(SourceAlbumKey)
        case addTag(SourceAlbumKey)
        case tags
    }

    var id: ID {
        switch self {
        case .cover(_, let key, _): .cover(key)
        case .addTag(let key): .addTag(key)
        case .tags: .tags
        }
    }
}

struct SourceAlbumOrganizationSheet: View {
    let target: AlbumOrganizationTarget
    let model: LibraryModel

    @Environment(\.dismiss) private var dismiss
    @ViewState private var organization: SourceAlbumOrganization?
    @ViewState private var working = false
    @ViewState private var error: String?
    @ViewState private var tagDraft = ""
    @ViewState private var selectedTagSuggestion: Int64?
    @ViewState private var hoveredTagSuggestion: Int64?
    @ViewState private var renamingTag: SourceAlbumTag?
    @ViewState private var deletingTag: SourceAlbumTag?
    @ViewState private var coverDraft: [Int64]?
    @ViewState private var coverSort = MediaSort()
    @FocusState private var tagInputFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            switch target {
            case .cover(let name, let key, let media):
                Text(name).font(.title2.bold())
                if let organization {
                    coverControls(key: key, media: media, organization: organization)
                } else if error == nil {
                    ProgressView().accessibilityLabel("正在读取专辑封面")
                }
            case .addTag(let key):
                Text("添加标签").font(.title2.bold())
                addTagControls(key)
            case .tags:
                Text("管理标签").font(.title2.bold())
                globalTags
            }
            if let error {
                Text(error).foregroundStyle(.red)
                    .accessibilityAddTraits(.updatesFrequently)
            }
            switch target {
            case .addTag:
                EmptyView()
            default:
                HStack {
                    Spacer()
                    doneButton
                }
            }
        }
        .padding(20)
        .frame(width: 490)
        .task {
            do {
                if case .cover(_, let key, _) = target {
                    organization = try await model.organization(for: key)
                }
            } catch {
                self.error = error.localizedDescription
            }
        }
        .alert("删除标签", isPresented: Binding(
            get: { deletingTag != nil }, set: { if !$0 { deletingTag = nil } }
        ), presenting: deletingTag) { tag in
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) { apply { try await $0.deleteTag(tag.id) } }
        } message: { tag in
            Text("将从全库移除「\(tag.name)」及其专辑关联。")
        }
    }

    private var doneButton: some View {
        Button("完成") { dismiss() }
            .keyboardShortcut(.cancelAction)
            .help("完成（Esc）")
            .disabled(working)
    }

    private var isComposingTag: Bool {
        tagInputFocused && (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() == true
    }

    private func addTagControls(_ key: SourceAlbumKey) -> some View {
        let query = SourceAlbumTag.names(from: tagDraft).normalized
        let attached = Set(model.sourceAlbumIndex.tags(for: key).map(\.id))
        let suggestions = query.isEmpty ? [] : SourceAlbumTag.suggestions(matching: query, from:
            model.sourceAlbumIndex.tags.filter { !attached.contains($0.id) && $0.normalizedName.hasPrefix(query) })
        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                TextField("标签名称", text: $tagDraft)
                    .focused($tagInputFocused)
                    .onKeyPress { press in
                        guard !isComposingTag else { return .ignored }
                        if ShortcutAction.tagAdd.matches(press) {
                            if press.phase == .down { addTag(key) }
                            return .handled
                        }
                        guard !suggestions.isEmpty else { return .ignored }
                        let forward = ShortcutAction.tagDown.matches(press)
                        guard forward || ShortcutAction.tagUp.matches(press) else { return .ignored }
                        let current = suggestions.firstIndex { $0.id == selectedTagSuggestion }
                        let next = current.map { min(max(0, $0 + (forward ? 1 : -1)), suggestions.count - 1) }
                            ?? (forward ? 0 : suggestions.count - 1)
                        selectedTagSuggestion = suggestions[next].id
                        return .handled
                    }
                Button("添加") { addTag(key) }
                    .help("添加（\(ShortcutAction.tagAdd.label)，标签输入框）")
                    .disabled(working || query.isEmpty)
                Button("完成") { if !isComposingTag { dismiss() } }
                    .keyboardShortcut(ShortcutAction.tagFinish.shortcut)
                    .help("完成（\(ShortcutAction.tagFinish.label)）")
                    .disabled(working)
            }
            if !suggestions.isEmpty {
                let rowHeight: CGFloat = 32
                let inset: CGFloat = 4
                ScrollViewReader { reader in
                    ScrollView {
                        VStack(spacing: 2) {
                            ForEach(suggestions) { tag in
                                let selected = selectedTagSuggestion == tag.id
                                let hovered = hoveredTagSuggestion == tag.id
                                Button {
                                    addTag(key, suggestion: tag)
                                } label: {
                                    Text(tag.name)
                                        .lineLimit(1)
                                        .foregroundStyle(.primary)
                                        .padding(.horizontal, 8)
                                        .frame(maxWidth: .infinity, minHeight: rowHeight, alignment: .leading)
                                        .background {
                                            if selected {
                                                RoundedRectangle(cornerRadius: 5).fill(Color.accentColor.opacity(0.26))
                                            } else if hovered {
                                                RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.12))
                                            }
                                        }
                                        .overlay {
                                            if selected {
                                                RoundedRectangle(cornerRadius: 5)
                                                    .strokeBorder(Color.accentColor.opacity(0.85))
                                                    .allowsHitTesting(false)
                                            }
                                        }
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .onHover { inside in
                                    if inside { hoveredTagSuggestion = tag.id }
                                    else if hoveredTagSuggestion == tag.id { hoveredTagSuggestion = nil }
                                }
                                .accessibilityAddTraits(selected ? .isSelected : [])
                                .id(tag.id)
                            }
                        }
                        .padding(inset)
                    }
                    .frame(height: CGFloat(min(5, suggestions.count)) * (rowHeight + 2) + inset * 2 - 2)
                    .onChange(of: selectedTagSuggestion) { _, id in
                        if let id { reader.scrollTo(id) }
                    }
                }
                .background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: 8))
                .overlay {
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(Color.primary.opacity(0.35))
                        .allowsHitTesting(false)
                }
                .disabled(working)
                .accessibilityLabel("相关已有标签")
            }
        }
        .onChange(of: tagDraft) { _, _ in
            selectedTagSuggestion = nil
            hoveredTagSuggestion = nil
        }
        .task {
            await Task.yield()
            if !Task.isCancelled { tagInputFocused = true }
        }
    }

    private var globalTags: some View {
        VStack(alignment: .leading, spacing: 9) {
            if model.sourceAlbumIndex.tags.isEmpty {
                Text("没有标签").foregroundStyle(.secondary)
            }
            ScrollView {
                VStack(spacing: 7) {
                    ForEach(model.sourceAlbumIndex.tags) { tag in
                        HStack {
                            if renamingTag?.id == tag.id {
                                TextField("标签名称", text: $tagDraft).onSubmit { saveTagName(tag) }
                                Button("取消") { renamingTag = nil }
                                Button("保存") { saveTagName(tag) }
                                    .disabled(tagDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            } else {
                                Text(tag.name)
                                Spacer()
                                Button("重命名") {
                                    tagDraft = tag.name
                                    renamingTag = tag
                                }
                                Button(role: .destructive) { deletingTag = tag } label: {
                                    Image(systemName: "trash")
                                }
                                .accessibilityLabel("从全库删除标签 \(tag.name)")
                            }
                        }
                    }
                }
            }
            .frame(maxHeight: 260)
        }
        .disabled(working)
    }

    private func coverControls(key: SourceAlbumKey, media: [Media], organization: SourceAlbumOrganization) -> some View {
        let images = media.filter { $0.isAvailable && $0.kind == .image }
        return VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("封面").font(.headline)
                Spacer()
                if coverDraft == nil {
                    let count = organization.configuredCoverIDs.count
                    Text(count == 0 ? "自动" : count == 1 ? "手选" : "\(count) 张拼图")
                        .foregroundStyle(.secondary)
                    Button("选择图片") { coverDraft = [] }.disabled(images.isEmpty)
                    if count != 0 {
                        Button("恢复自动") { apply { try await $0.replaceCover([], for: key) } }
                    }
                } else {
                    MediaSortMenu(sort: $coverSort)
                    Button("取消") { coverDraft = nil }
                    Button("设为封面") {
                        guard let selected = coverDraft, !selected.isEmpty else { return }
                        apply({ try await $0.replaceCover(selected, for: key) }) { coverDraft = nil }
                    }
                    .disabled(coverDraft?.isEmpty != false)
                }
            }
            if let coverDraft {
                SortedMedia(request: MediaSortRequest(items: images, sort: coverSort, revision: model.revision)) { ordered in
                    ScrollView {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 3), spacing: 9) {
                            ForEach(ordered) { item in
                                coverChoice(item, selection: coverDraft)
                            }
                        }
                    }
                    .frame(height: 202)
                }
            } else {
                let byID = Dictionary(uniqueKeysWithValues: images.map { ($0.id, $0) })
                AlbumCoverArtwork(media: organization.effectiveCoverIDs.compactMap { byID[$0] }, revision: model.revision)
                    .frame(width: 180, height: 122)
                    .clipShape(.rect(cornerRadius: 8))
            }
        }
        .disabled(working)
    }

    private func coverChoice(_ item: Media, selection: [Int64]) -> some View {
        let position = selection.firstIndex(of: item.id)
        return Button {
            if let position {
                coverDraft?.remove(at: position)
            } else {
                coverDraft?.append(item.id)
            }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                MediaThumbnail(media: item, revision: model.revision)
                    .frame(height: 74)
                    .clipShape(.rect(cornerRadius: 6))
                    .overlay(alignment: .topTrailing) {
                        if let position {
                            Text("\(position + 1)")
                                .font(.caption.bold())
                                .padding(5)
                                .background(.regularMaterial, in: Circle())
                                .padding(4)
                        }
                    }
                Text(item.name).font(.caption).lineLimit(1)
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(position == nil ? [] : .isSelected)
        .disabled(position == nil && selection.count >= 4)
    }

    private func addTag(_ key: SourceAlbumKey, suggestion: SourceAlbumTag? = nil) {
        let name = tagDraft
        let prefix = SourceAlbumTag.names(from: name).normalized
        guard !isComposingTag, !prefix.isEmpty else { return }
        let tag = suggestion ?? model.sourceAlbumIndex.tags.first {
            $0.id == selectedTagSuggestion && $0.normalizedName.hasPrefix(prefix)
        }
        apply({ catalog in
            if let tag {
                try await catalog.addTag(tag.id, to: key)
            } else {
                _ = try await catalog.addTag(named: name, to: key)
            }
        }) {
            if tagDraft == name { tagDraft = "" }
            tagInputFocused = true
        }
    }

    private func saveTagName(_ tag: SourceAlbumTag) {
        let name = tagDraft
        apply({ try await $0.renameTag(tag.id, to: name) }) { renamingTag = nil }
    }

    private func apply(_ action: @escaping (Catalog) async throws -> Void, success: @escaping () -> Void = {}) {
        guard !working else { return }
        working = true
        error = nil
        Task {
            defer { working = false }
            do {
                try await model.organize(action)
                if case .cover(_, let key, _) = target {
                    organization = try await model.organization(for: key)
                }
                success()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

struct AlbumCoverArtwork: View {
    let media: [Media]
    let revision: Int

    var body: some View {
        if media.isEmpty {
            ZStack {
                Color.mediaSurface
                Image(systemName: "photo").font(.title2).foregroundStyle(.tertiary)
            }
            .accessibilityHidden(true)
        } else if media.count == 1 {
            MediaThumbnail(media: media[0], revision: revision)
        } else {
            VStack(spacing: 2) {
                row(media.prefix(2))
                if media.count > 2 { row(media.dropFirst(2)) }
            }
        }
    }

    private func row(_ items: ArraySlice<Media>) -> some View {
        HStack(spacing: 2) {
            ForEach(items) { MediaThumbnail(media: $0, revision: revision) }
        }
    }
}
