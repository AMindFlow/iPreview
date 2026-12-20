import AppKit
import SwiftUI
import iPreviewCore

struct LibrarySearchActions {
    let show: (@MainActor (LibrarySearchDomain) -> Void)?
}

private struct LibrarySearchActionsKey: FocusedValueKey {
    typealias Value = LibrarySearchActions
}

extension FocusedValues {
    var librarySearchActions: LibrarySearchActions? {
        get { self[LibrarySearchActionsKey.self] }
        set { self[LibrarySearchActionsKey.self] = newValue }
    }
}

struct LibrarySearchCommands: Commands {
    @FocusedValue(\.librarySearchActions) private var actions

    var body: some Commands {
        CommandGroup(after: .pasteboard) {
            Button("搜索当前范围") { actions?.show?(.current) }
                .keyboardShortcut(ShortcutAction.searchLocal.shortcut)
                .disabled(actions?.show == nil)
            Button("全局搜索") { actions?.show?(.global) }
                .keyboardShortcut(ShortcutAction.searchGlobal.shortcut)
                .disabled(actions?.show == nil)
        }
    }
}

enum LibrarySearchDomain: Sendable {
    case current, global

    var title: String { self == .current ? "当前范围" : "全局" }
    var prompt: String { self == .current ? "搜索当前范围" : "搜索所有媒体源" }
}

struct LibrarySearchPanel: View {
    let index: SearchIndex
    let revision: Int
    let page: LibraryPage
    let sourceAlbums: SourceAlbumIndex
    let albumMembers: Set<Int64>
    let domain: LibrarySearchDomain
    let isPreviewing: Bool
    let closingPreviewSelection: Int64?
    let focus: FocusState<LibraryView.Focus?>.Binding
    let switchDomain: () -> Void
    let dismiss: () -> Void
    let open: (GlobalSearchResult) -> Void
    let preview: (Media, [Media]) -> Void

    @ViewState private var query = ""
    @ViewState private var mode = MatchMode.fuzzy
    @ViewState private var selection: GlobalSearchResult?
    @ViewState private var matches: (request: Request, results: [GlobalSearchResult])?
    @ViewState private var scope = Scope.all
    @ViewState private var selectedTagIDs: [Int64] = []
    @ViewState private var selectedSuggestion: Int?
    @ViewState private var tagStackPresentation = SearchTagStackPresentation.closed

    private enum Scope: Sendable { case all, files, directories }

    private struct Request: Equatable, Sendable {
        let query: String
        let mode: MatchMode
        let scope: Scope
        let domain: LibrarySearchDomain
        let page: LibraryPage
        let albumMembers: Set<Int64>
        let revision: Int
        let taggedAlbums: Set<SourceAlbumKey>?
    }

    private var request: Request {
        let text = tagTrigger.map { query[..<$0] } ?? query[...]
        return Request(query: text.trimmingCharacters(in: .whitespacesAndNewlines), mode: mode, scope: scope,
                       domain: domain, page: page, albumMembers: albumMembers, revision: revision,
                       taggedAlbums: sourceAlbums.albums(matchingAnyTagIDs: Set(selectedTagIDs)))
    }

    private var tagTrigger: String.Index? {
        query.indices.reversed().first { index in
            let symbol = query[index]
            return (symbol == "#" || symbol == "＃")
                && (index == query.startIndex || query[query.index(before: index)].isWhitespace)
        }
    }

    private var tagPrefix: String? {
        tagTrigger.map { String(query[query.index(after: $0)...]) }
    }

    private var selectedTags: [SourceAlbumTag] {
        let tagsByID = Dictionary(uniqueKeysWithValues: sourceAlbums.tags.map { ($0.id, $0) })
        return selectedTagIDs.compactMap { tagsByID[$0] }
    }

    private var availableTags: [SourceAlbumTag] {
        sourceAlbums.tags.filter { !selectedTagIDs.contains($0.id) }
    }

    private var suggestions: [SourceAlbumTag] {
        tagPrefix.map { SourceAlbumTag.suggestions(matching: $0, from: availableTags) } ?? []
    }

    private var groups: [(category: SearchResultCategory, items: [GlobalSearchResult])] {
        let grouped = Dictionary(grouping: results, by: \.category)
        return SearchResultCategory.allCases.compactMap { category in
            grouped[category].map { (category, $0) }
        }
    }

    private var results: [GlobalSearchResult] {
        guard let matches, matches.request == request else { return [] }
        return matches.results
    }

    private var highlighted: GlobalSearchResult? {
        guard let first = results.first else { return nil }
        return selection ?? first
    }

    var body: some View {
        let request = request
        ZStack {
            Color.black.opacity(0.18)
                .onTapGesture(perform: dismiss)
                .accessibilityHidden(true)
            surface
                .frame(maxWidth: 585)
                .padding(25)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier("library-search-panel")
        .background(KeyCapture { event in
            guard !isPreviewing, !isComposingQuery else { return false }
            // These keys can also be assigned to the library's view menu.
            let target: Scope
            if ShortcutAction.searchFiles.matches(event) { target = .files }
            else if ShortcutAction.searchFolders.matches(event) { target = .directories }
            else { return false }
            if !event.isARepeat { toggleScope(target) }
            return true
        })
        .onKeyPress { press in
            guard ShortcutAction.searchExit.matches(press), !isComposingQuery, !isPreviewing else { return .ignored }
            if press.phase == .down { cancelSearchStep() }
            return .handled
        }
        .onChange(of: selectedTags.isEmpty) { _, empty in
            if empty { tagStackPresentation = .closed }
        }
        .task {
            await Task.yield()
            if !Task.isCancelled { focus.wrappedValue = .searchQuery }
        }
        .onChange(of: closingPreviewSelection) { _, mediaID in
            if let mediaID, let result = results.first(where: {
                if case .file(let item) = $0 { return item.id == mediaID }
                return false
            }) {
                selection = result
            }
        }
        .task(id: request) {
            selection = nil
            guard !request.query.isEmpty || request.taggedAlbums != nil else {
                matches = nil
                return
            }
            let result = await Task.detached(priority: .userInitiated) {
                index.globalSearch(request.query, mode: request.mode,
                                   directories: request.scope != .files, files: request.scope != .directories,
                                   taggedAlbums: request.taggedAlbums) { result in
                    request.domain == .global || request.page.containsSearchResult(result, virtualMembers: request.albumMembers)
                }
            }.value
            if !Task.isCancelled {
                matches = (request, SearchResultCategory.allCases.flatMap { category in
                    result.filter { $0.category == category }
                })
            }
        }
    }

    @ViewBuilder
    private var surface: some View {
        if #available(macOS 26, *) {
            panel
                .background(Color(nsColor: .windowBackgroundColor).opacity(0.63), in: .rect(cornerRadius: 25))
                .glassEffect(.regular, in: .rect(cornerRadius: 25))
        } else {
            panel.background(.regularMaterial, in: .rect(cornerRadius: 25))
                .overlay {
                    RoundedRectangle(cornerRadius: 25)
                        .strokeBorder(.quaternary)
                        .allowsHitTesting(false)
                }
                .shadow(color: .black.opacity(0.2), radius: 22, y: 10)
        }
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: 0) {
            queryField
                .padding(.horizontal, 19)
                .padding(.vertical, 16)
                .zIndex(1)
                .layoutPriority(1)
            Divider().padding(.horizontal, 14)
            if tagPrefix != nil {
                suggestionList
                Divider().padding(.horizontal, 14)
            } else if !request.query.isEmpty || !selectedTagIDs.isEmpty {
                if !results.isEmpty {
                    resultsList
                    Divider().padding(.horizontal, 14)
                } else {
                    Text(matches?.request == request ? "没有匹配结果" : "正在搜索…")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 54)
                }
            }
            shortcutHints
                .padding(.horizontal, 17)
                .padding(.vertical, 10)
                .layoutPriority(1)
        }
        .contentShape(.rect(cornerRadius: 25))
    }

    private var queryField: some View {
        HStack(spacing: 11) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 21, weight: .medium))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField(domain.prompt, text: $query)
                .font(.title2)
                .textFieldStyle(.plain)
                .focused(focus, equals: .searchQuery)
                .accessibilityIdentifier("library-search-query")
                .onKeyPress(action: handleKey)
                .onChange(of: query) { _, value in
                    selectedSuggestion = nil
                    let term = GlobalSearchTerm(value)
                    if mode == .fuzzy, term.mode == .exact, !isComposingQuery {
                        mode = .exact
                        query = term.text
                    }
                }
            if mode == .exact {
                Text("精确匹配")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Color.accentColor.opacity(0.13), in: Capsule())
                    .accessibilityIdentifier("library-search-match-mode")
                    .accessibilityAddTraits(.updatesFrequently)
            }
            tagFilter
            if !query.isEmpty {
                Button {
                    query = ""
                    focus.wrappedValue = .searchQuery
                } label: {
                    Image(systemName: "xmark.circle.fill")
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除搜索")
            }
        }
    }

    @ViewBuilder
    private var tagFilter: some View {
        if !selectedTags.isEmpty {
            SearchTagStack(tags: selectedTags, presentation: $tagStackPresentation, dismiss: dismissTagStack) { tag in
                selectedTagIDs.removeAll { $0 == tag.id }
                focus.wrappedValue = .searchQuery
            }
            .disabled(isPreviewing)
        }
    }

    private var suggestionList: some View {
        ScrollViewReader { reader in
            ScrollView {
                if suggestions.isEmpty {
                    Text("没有匹配标签").frame(maxWidth: .infinity, minHeight: 44)
                        .foregroundStyle(.secondary)
                } else {
                    VStack(spacing: 2) {
                        ForEach(Array(suggestions.enumerated()), id: \.element.id) { index, tag in
                            Button { applyTag(tag) } label: {
                                Label(tag.name, systemImage: "tag")
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(7)
                                    .background(index == (selectedSuggestion ?? 0) ? Color.accentColor.opacity(0.17) : .clear,
                                                in: .rect(cornerRadius: 7))
                            }
                            .buttonStyle(.plain)
                            .id(index)
                        }
                    }
                    .padding(7)
                }
            }
            .frame(minHeight: 48, maxHeight: CGFloat(max(1, min(suggestions.count, 5))) * 34 + 14)
            .onChange(of: selectedSuggestion) { _, index in
                if let index { reader.scrollTo(index) }
            }
        }
    }

    private func applyTag(_ tag: SourceAlbumTag) {
        if let tagTrigger { query.removeSubrange(tagTrigger...) }
        if !selectedTagIDs.contains(tag.id) { selectedTagIDs.append(tag.id) }
        focus.wrappedValue = .searchQuery
    }

    private var shortcutHints: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                Button {
                    if !isComposingQuery { switchDomain() }
                } label: {
                    Text("\(ShortcutAction.searchScope.label) \(domain.title)")
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .foregroundStyle(Color.accentColor)
                        .background(Color.accentColor.opacity(0.15), in: .rect(cornerRadius: 4))
                }
                .buttonStyle(.plain)
                .keyboardShortcut(ShortcutAction.searchScope.shortcut)
                .accessibilityLabel("搜索域：\(domain.title)")
                .help("在当前范围和全局之间切换（\(ShortcutAction.searchScope.label)）")
                .disabled(isPreviewing)
                scopeShortcut(.files, action: .searchFiles, label: "文件")
                scopeShortcut(.directories, action: .searchFolders, label: "目录")
            }
            Text("输入 # 搜索标签 · @ 后按空格精确匹配")
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 4)
            Text(navigationHint)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 4)
            Divider()
            ApplicationShortcutGuide()
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    private var navigationHint: String {
        let exitKey = ShortcutAction.searchExit.label
        if tagStackPresentation.isExpanded { return "\(exitKey) 收起已选标签" }
        let exit = mode == .exact ? "\(exitKey) 退出精确匹配" : "\(exitKey) 关闭"
        let move = "\(ShortcutAction.searchUp.label) / \(ShortcutAction.searchDown.label)"
        let confirm = ShortcutAction.searchConfirm.label
        if tagPrefix != nil { return "\(move) 选标签 · \(confirm) 应用 · \(exit)" }
        return "\(move) 选结果 · \(confirm) 前往 · 结果区 \(ShortcutAction.searchPreview.label) 预览所选文件 / \(ShortcutAction.searchInput.label) 回到输入框 · \(exit)"
    }

    private func toggleScope(_ target: Scope) {
        scope = scope == target ? .all : target
        focus.wrappedValue = .searchQuery
    }

    private func scopeShortcut(_ target: Scope, action: ShortcutAction, label: String) -> some View {
        let isActive = scope == target
        return Button {
            toggleScope(target)
        } label: {
            Text("\(action.label) \(label)")
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .foregroundStyle(isActive ? Color.accentColor : Color.secondary)
                .background(isActive ? Color.accentColor.opacity(0.15) : .clear, in: .rect(cornerRadius: 4))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("仅搜索\(label)")
        .accessibilityAddTraits(isActive ? .isSelected : [])
        .help("\(isActive ? "恢复搜索全部" : "仅搜索\(label)")（\(action.label)）")
        .disabled(isPreviewing)
    }

    private var resultsList: some View {
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(groups, id: \.category) { group in
                        Text(group.category.title)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.leading, 9)
                            .padding(.top, 4)
                            .accessibilityAddTraits(.isHeader)
                        ForEach(group.items) { result in
                            resultRow(result)
                                .id(result)
                        }
                    }
                }
                .padding(7)
            }
            .frame(minHeight: 48, maxHeight: CGFloat(min(results.count, 5)) * 44 + CGFloat(groups.count) * 19 + 14)
            .focusable()
            .focusEffectDisabled()
            .focused(focus, equals: .searchResults)
            .onKeyPress(action: handleKey)
            .onChange(of: selection) { _, result in
                if let result { reader.scrollTo(result) }
            }
        }
    }

    private func resultRow(_ result: GlobalSearchResult) -> some View {
        let isSelected = result == highlighted
        return Button {
            selection = result
            focus.wrappedValue = .searchResults
        } label: {
            HStack(spacing: 11) {
                Image(systemName: result.symbol)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 25)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(result.name)
                        .font(.callout.weight(isSelected ? .semibold : .regular))
                        .lineLimit(1)
                    Text(result.details)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 9)
            .frame(height: 42)
            .background(isSelected ? Color.accentColor.opacity(0.16) : .clear, in: .rect(cornerRadius: 9))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
        .accessibilityAction(named: Text("前往")) { open(result) }
    }

    private func confirmResult() {
        if tagPrefix != nil {
            let options = suggestions
            let index = selectedSuggestion ?? 0
            if options.indices.contains(index) { applyTag(options[index]) }
        } else if let highlighted {
            open(highlighted)
        }
    }

    private var isComposingQuery: Bool {
        focus.wrappedValue == .searchQuery
            && (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() == true
    }

    private func dismissTagStack() {
        tagStackPresentation = .dismissed
        focus.wrappedValue = .searchQuery
    }

    private func cancelSearchStep() {
        guard !isPreviewing && !isComposingQuery else { return }
        if tagStackPresentation.isExpanded {
            dismissTagStack()
        } else if mode == .exact {
            mode = .fuzzy
            focus.wrappedValue = .searchQuery
        } else {
            dismiss()
        }
    }

    private func handleKey(_ press: KeyPress) -> KeyPress.Result {
        guard !isComposingQuery, !isPreviewing else { return .ignored }
        let up = ShortcutAction.searchUp.matches(press)
        if up || ShortcutAction.searchDown.matches(press) {
            if tagPrefix != nil {
                let options = suggestions
                guard !options.isEmpty else { return .ignored }
                if let selectedSuggestion {
                    let next = selectedSuggestion + (up ? -1 : 1)
                    self.selectedSuggestion = min(max(0, next), options.count - 1)
                } else {
                    selectedSuggestion = up ? options.count - 1 : 0
                }
                return .handled
            }
            guard !results.isEmpty else { return .ignored }
            if focus.wrappedValue == .searchQuery {
                selection = up ? results.last : results.first
                focus.wrappedValue = .searchResults
            } else if let highlighted, let offset = results.firstIndex(of: highlighted) {
                let next = offset + (up ? -1 : 1)
                if results.indices.contains(next) { selection = results[next] }
            }
        } else if ShortcutAction.searchConfirm.matches(press) {
            if press.phase == .down { confirmResult() }
        } else if focus.wrappedValue == .searchResults, ShortcutAction.searchPreview.matches(press) {
            if press.phase == .down, case .file(let item) = highlighted {
                let files: [Media] = results.compactMap {
                    if case .file(let item) = $0 { item } else { nil }
                }
                preview(item, files)
            }
        } else if focus.wrappedValue == .searchResults, ShortcutAction.searchInput.matches(press) {
            if press.phase == .down { focus.wrappedValue = .searchQuery }
        } else {
            return .ignored
        }
        return .handled
    }
}

private extension LibraryPage {
    func containsSearchResult(_ result: GlobalSearchResult, virtualMembers: Set<Int64>) -> Bool {
        if self == .library { return true }
        switch result {
        case .file(let item):
            return contains(item, virtualMembers: virtualMembers)
        case .directory(let directory):
            guard directory.source.id == sourceID else { return false }
            let path = directory.relativePath
            switch self {
            case .source: return true
            case .creator(_, let creator): return path == creator || path.hasPrefix(creator + "/")
            case .folder(_, let folder): return path == folder
            case .library, .virtual: return false
            }
        }
    }
}

private extension GlobalSearchResult {
    var name: String {
        switch self {
        case .directory(let directory): directory.name
        case .file(let item): item.name
        }
    }

    var path: String {
        switch self {
        case .directory(let directory):
            return directory.relativePath.isEmpty
                ? directory.source.url.deletingLastPathComponent().path
                : directory.components.dropLast().joined(separator: " / ")
        case .file(let item):
            return item.directories.joined(separator: " / ")
        }
    }

    var details: String {
        switch category {
        case .creator: "创作者 · \(path)"
        case .album: "专辑 · \(path)"
        case .file, .directory: path
        }
    }

    var symbol: String {
        switch (self, category) {
        case (.file(let item), _): item.kind.icon
        case (_, .creator): "person.crop.square"
        case (_, .album): "photo.on.rectangle"
        case (.directory, _): "folder"
        }
    }
}
