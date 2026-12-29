import SwiftUI
import iPreviewCore

struct PhotoLibrarySheet: View {
    let catalog: Catalog
    let media: [Media]
    let albums: [VirtualAlbum]
    let recommendation: PhotoRecommendation?
    let editingDirectly: Bool
    let create: (String, [Int64], Int64?) async -> Void
    @ViewState private var members: Set<Int64>?
    @ViewState private var draftName = ""
    @ViewState private var adding = false
    @ViewState private var previewItems: [Media] = []
    @ViewState private var previewIndex = 0
    @ViewState private var merging: VirtualAlbum?
    @FocusState private var listFocused: Bool
    @Environment(\.dismiss) private var dismiss
    @ViewState private var photos: [ClassifiedPhoto] = []
    @ViewState private var filter = PhotoFilter()
    @ViewState private var showingPeople = false
    @ViewState private var selection: Set<Int64> = []
    @ViewState private var editSelection: [ClassifiedPhoto] = []
    @ViewState private var albumIDs: [Int64] = []
    @ViewState private var undo: [[PhotoChange]] = []
    @ViewState private var loading = true
    @ViewState private var saving = false
    @ViewState private var paused = false
    @ViewState private var progress = ""
    @ViewState private var error: String?

    private var suspended: Bool { !previewItems.isEmpty || merging != nil || showingPeople || paused || !editSelection.isEmpty || !albumIDs.isEmpty || saving }

    var body: some View {
        Group {
            if editingDirectly || !editSelection.isEmpty {
                if loading {
                    ProgressView(progress).frame(width: 820, height: 570)
                } else if photos.isEmpty {
                    VStack {
                        Text(error ?? "没有可编辑的照片")
                        Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
                    }.padding()
                } else {
                    editor
                }
            } else {
                browser
            }
        }
        .interactiveDismissDisabled(saving)
        .task(id: suspended, priority: .utility) {
            if !suspended { await index() }
        }
    }

    private var editor: some View {
        let undoAction: (() async throws -> Void)?
        if editingDirectly { undoAction = undoLast } else { undoAction = nil }
        return PhotoEditorSheet(photos: editingDirectly ? photos : editSelection, catalog: catalog,
                                close: closeEditor, undoLast: undoAction) { changes, writes in
            try await save(changes, writes: writes, undoing: false)
        }
    }

    private func closeEditor() {
        if editingDirectly { dismiss() }
        else { editSelection = [] }
    }

    private var browser: some View {
        Group {
            if !previewItems.isEmpty {
                PhotoGroupPreview(title: draftName.isEmpty ? "照片" : draftName, items: previewItems,
                                  index: $previewIndex) {
                    selection = [previewItems[previewIndex].id]
                    previewItems = []
                } edit: {
                    let current = previewItems[previewIndex]
                    editSelection = photos.filter { $0.id == current.id }
                }
            } else if showingPeople {
                PeopleBrowser(catalog: catalog, photos: photos, back: { showingPeople = false },
                              createAlbum: { albumIDs = $0 })
            } else {
                library
            }
        }
        .padding(22)
        .frame(width: 900, height: 610)
        .onChange(of: filter) { selection.removeAll() }
        .sheet(isPresented: Binding(get: { !albumIDs.isEmpty }, set: { if !$0 { albumIDs = [] } })) {
            NewAlbumSheet(initialName: draftName) { name in
                let ids = albumIDs
                saving = true
                Task { await create(name, ids, nil) }
            }
        }
    }

    private var library: some View {
        let options = filter.results(in: photos, members: members, adding: adding)
        let results = options.photos
        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                if members != nil {
                    Image(systemName: "sparkles").foregroundStyle(Color.ipreviewAccent)
                    TextField("合集名称", text: $draftName).textFieldStyle(.roundedBorder).frame(maxWidth: 215)
                    Text(recommendation?.dimension ?? "").foregroundStyle(.secondary)
                } else {
                    Label("全部照片", systemImage: "photo.stack").font(.title2.bold())
                }
                Text("\(results.count) / \(options.total) 张").foregroundStyle(.secondary)
                if members == nil {
                    Button("人物", systemImage: "person.2") { showingPeople = true }
                    .help("在本机自动分组人脸，按人物查找照片")
                    .accessibilityIdentifier("show-photo-people")
                    .disabled(loading || saving)
                }
                Spacer()
                if !progress.isEmpty {
                    if !suspended { ProgressView().controlSize(.small) }
                    Text(progress).font(.callout).foregroundStyle(.secondary)
                    if !loading {
                        Button(paused ? "继续" : "暂停") { paused.toggle() }
                    }
                }
            }
            if members != nil {
                HStack {
                    if adding {
                        Button("取消添加") { resetFilter(adding: false) }
                        Button("添加所选（\(selection.count)）") {
                            members?.formUnion(selection)
                            resetFilter(adding: false)
                        }.disabled(selection.isEmpty)
                    } else {
                        Button("添加照片…") { resetFilter(adding: true) }
                        Button("移出推荐") { members?.subtract(selection); resetFilter(adding: false) }.disabled(selection.isEmpty)
                        Button("重置") { members = recommendation?.members; draftName = recommendation?.name ?? ""; resetFilter(adding: false) }
                    }
                    Text(adding ? "选择要补入的照片" : "仅调整本次推荐，完成后丢弃未建合集的成员调整。")
                        .font(.callout).foregroundStyle(.secondary)
                }.disabled(loading || saving)
            }
            PhotoFilterBar(options: options, filter: $filter)
            ScrollViewReader { scroll in
                List(results, selection: $selection) { photo in
                    PhotoResultRow(photo: photo) { filter.place = .near(photo.fields.location) }
                        .tag(photo.id)
                }
                .listStyle(.bordered(alternatesRowBackgrounds: true))
                .focused($listFocused)
                .task(id: loading) {
                    guard !loading else { return }
                    await Task.yield()
                    guard !Task.isCancelled else { return }
                    if let current = selection.first { scroll.scrollTo(current) }
                    listFocused = true
                }
                .onKeyPress(.space, phases: .down) { _ in
                    guard !results.isEmpty else { return .ignored }
                    startPreview(results)
                    return .handled
                }
            }
            .overlay {
                if results.isEmpty && !loading {
                    ContentUnavailableView(photos.isEmpty ? "媒体库中没有照片" : "没有符合条件的照片",
                                           systemImage: "photo.on.rectangle",
                                           description: Text(photos.isEmpty ? "请先添加包含图片的媒体源。" : "可清除部分筛选条件。"))
                }
            }
            if let error { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            HStack {
                Button(selection.count == results.count && !results.isEmpty ? "取消全选" : "全选结果") {
                    selection = selection.count == results.count ? [] : Set(results.map(\.id))
                }
                .disabled(loading || results.isEmpty)
                Button("修正所选（\(selection.count)）") {
                    editSelection = results.filter { selection.contains($0.id) }
                }
                .keyboardShortcut(ShortcutAction.metadata.shortcut)
                .disabled(loading || selection.isEmpty)
                Button("撤销上批修正", systemImage: "arrow.uturn.backward") {
                    Task {
                        do { try await undoLast() }
                        catch { self.error = error.localizedDescription }
                    }
                }
                .disabled(undo.isEmpty)
                .help("仅撤销本次窗口中的库内修正，不修改原文件")
                Spacer()
                if !adding {
                    Menu("并入合集") {
                        ForEach(albums) { album in
                            Button(album.name) { merging = album }
                        }
                    }.fixedSize().disabled(albums.isEmpty || results.isEmpty)
                    Button("从当前结果创建合集") { albumIDs = results.map(\.id) }
                        .disabled(loading || results.isEmpty)
                        .buttonStyle(.borderedProminent)
                }
                Button("完成") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .help("完成（Esc）")
            }
            .disabled(saving)
        }
        .alert("并入已有合集", isPresented: Binding(get: { merging != nil }, set: { if !$0 { merging = nil } }),
               presenting: merging) { album in
            Button("取消", role: .cancel) {}
            Button("并入") {
                saving = true
                Task { await create("", results.map(\.id), album.id) }
            }
        } message: { album in
            Text("将当前结果的 \(results.count) 张照片加入「\(album.name)」，已有成员不会重复添加。")
        }
    }

    private func resetFilter(adding: Bool) {
        self.adding = adding
        selection = []
        filter = PhotoFilter()
    }

    private func startPreview(_ results: [ClassifiedPhoto]) {
        listFocused = false
        previewIndex = results.firstIndex { selection.contains($0.id) } ?? 0
        previewItems = results.map(\.media)
    }

    private func index() async {
        do {
            if loading {
                let images = media.filter { $0.kind == .image }
                var indexed: [ClassifiedPhoto] = []
                for start in stride(from: 0, to: images.count, by: 128) {
                    progress = "读取拍摄信息 \(start) / \(images.count)"
                    let batch = try await catalog.indexPhotos(Array(images[start...].prefix(128)))
                    try Task.checkCancellation()
                    indexed.append(contentsOf: batch)
                }
                members = recommendation?.members
                draftName = recommendation?.name ?? ""
                photos = indexed
                sortPhotos()
                loading = false
                progress = ""
            }
            guard !editingDirectly else { return }
            let pending = photos.indices.filter { photos[$0].readable && !photos[$0].analyzed }
            var failed = 0
            for start in stride(from: 0, to: pending.count, by: 16) {
                progress = "本地标签 \(start) / \(pending.count)"
                let indices = pending[start...].prefix(16)
                let result = try await catalog.classifyPhotos(indices.map { photos[$0] })
                try Task.checkCancellation()
                let updates = Dictionary(uniqueKeysWithValues: result.updates.map { ($0.id, $0) })
                for index in indices {
                    if let updated = updates[photos[index].id] {
                        photos[index] = updated
                    }
                }
                if let first = result.failures.first {
                    failed += result.failures.count
                    error = "\(failed) 张照片未能生成标签。\(first)"
                }
            }
            progress = ""
        } catch is CancellationError {
            return
        } catch {
            self.error = error.localizedDescription
            progress = ""
            loading = false
        }
    }

    private func undoLast() async throws {
        guard let last = undo.last else { return }
        _ = try await save(last, writes: [], undoing: true)
    }

    private func save(_ changes: [PhotoChange], writes: [PhotoWritePlan], undoing: Bool) async throws -> [PhotoWriteResult] {
        saving = true
        defer { saving = false }
        if !changes.isEmpty {
            try await catalog.savePhotoChanges(changes)
            if undoing { undo.removeLast() } else { undo.append(changes.map(\.inverse)) }
        }
        let results = await catalog.applyPhotoWrites(writes)
        let refreshed = Dictionary(uniqueKeysWithValues: results.compactMap(\.updated).map { ($0.id, $0) })
        if !refreshed.isEmpty {
            undo = undo.map { batch in
                batch.map { change in refreshed[change.id].map { change.refreshed(using: $0) } ?? change }
            }
        }
        let updates = Dictionary(uniqueKeysWithValues: changes.map { ($0.id, $0) })
        for index in photos.indices {
            let item = photos[index]
            if let replaced = refreshed[item.id] { photos[index] = replaced }
            else if let change = updates[item.id] { photos[index] = change.applying(to: item) }
        }
        selection.removeAll()
        if !editingDirectly { sortPhotos() }
        if members != nil { filter = PhotoFilter() }
        error = nil
        return results
    }

    private func sortPhotos() {
        photos.sort { $0.taken > $1.taken }
    }
}

private struct PhotoFilterBar: View {
    let options: PhotoFilter.Results
    @Binding var filter: PhotoFilter

    private var placeTitle: String {
        switch filter.place {
        case .all: "全部地点"
        case .unknown: "未知地点"
        case .named(let name): name
        case .near(let point): "\(point.display) 附近 1 公里"
        }
    }

    var body: some View {
        let tags = options.tags.union(filter.tags).sorted()
        let months = Dictionary(grouping: options.days.subtracting([""]).sorted(by: >)) { String($0.prefix(7)) }
        HStack {
            Menu {
                Button("全部日期") { filter.datePrefix = "" }
                if options.days.contains("") { Button("未知日期") { filter.datePrefix = "未知日期" } }
                Divider()
                ForEach(months.keys.sorted(by: >), id: \.self) { month in
                    Menu(month) {
                        Button("整月") { filter.datePrefix = month }
                        ForEach(months[month] ?? [], id: \.self) { day in
                            Button(day) { filter.datePrefix = day }
                        }
                    }
                }
            } label: {
                Label(filter.datePrefix.isEmpty ? "全部日期" : filter.datePrefix, systemImage: "calendar")
            }
            .frame(width: 155, alignment: .leading)
            .disabled(options.total == 0)
            Menu {
                Button("全部地点") { filter.place = .all }
                if options.hasUnknownPlace { Button("未知地点") { filter.place = .unknown } }
                ForEach(options.names.sorted(), id: \.self) { name in
                    Button(name) { filter.place = .named(name) }
                }
                Divider()
                Text("点照片旁的定位图标查看附近")
            } label: {
                Label(placeTitle, systemImage: "mappin.and.ellipse")
            }
            .frame(maxWidth: 310)
            .disabled(options.names.isEmpty && !options.hasUnknownPlace && filter.place == .all)
            Menu {
                Button("全部标签") { filter.tags.removeAll() }
                Divider()
                ForEach(tags, id: \.self) { tag in
                    Toggle(tag, isOn: Binding(get: { filter.tags.contains(tag) }, set: { enabled in
                        if enabled { filter.tags.insert(tag) } else { filter.tags.remove(tag) }
                    }))
                }
            } label: {
                Label(filter.tags.isEmpty ? "全部标签" : filter.tags.sorted().joined(separator: " + "), systemImage: "tag")
            }
            .frame(maxWidth: 220)
            .disabled(tags.isEmpty)
            .help("同时包含所有已选标签")
            Button("清除筛选") { filter = PhotoFilter() }
                .disabled(filter == PhotoFilter())
        }
        .lineLimit(1)
    }
}

private struct PhotoResultRow: View {
    let photo: ClassifiedPhoto
    let nearby: () -> Void

    var body: some View {
        let fields = photo.fields
        HStack(spacing: 12) {
            MediaThumbnail(media: photo.media).frame(width: 72, height: 64).clipShape(.rect(cornerRadius: 5))
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(photo.media.name).fontWeight(.medium).truncationMode(.middle)
                    if photo.edited { Image(systemName: "pencil.circle").help("已在库内修正") }
                }
                Text(photo.readable ? photo.media.source.name : "原片不可读").foregroundStyle(.secondary)
                if let date = photo.modified {
                    Text("文件修改 \(date.formatted(date: .numeric, time: .shortened))").font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(width: 195, alignment: .leading)
            VStack(alignment: .leading, spacing: 6) {
                Label(fields.taken.isEmpty ? "—" : fields.taken, systemImage: "calendar")
                HStack(spacing: 6) {
                    if fields.location.latitude != nil {
                        Button(action: nearby) { Image(systemName: "scope") }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("查看附近 1 公里")
                            .help("按这里的坐标筛选附近 1 公里")
                    } else {
                        Image(systemName: "mappin")
                    }
                    Text(fields.location.display).help(fields.location.display)
                }
            }
            .frame(width: 250, alignment: .leading)
            VStack(alignment: .leading, spacing: 6) {
                Text(fields.tags.isEmpty ? "无标签" : fields.tags.joined(separator: " · "))
                    .lineLimit(2).help(fields.tags.joined(separator: "、"))
                if !fields.source.isEmpty {
                    if let page = fields.page {
                        Text(page.summary).lineLimit(2).font(.caption).help(page.summary)
                    }
                    Label(fields.source, systemImage: "link").font(.caption).foregroundStyle(.secondary)
                        .help(fields.source)
                }
            }
            Spacer(minLength: 0)
        }
        .lineLimit(1)
        .padding(.vertical, 5)
        .help(photo.media.relativePath)
    }
}
