import SwiftUI
import iPreviewCore

struct PhotoEditorSheet: View {
    let photos: [ClassifiedPhoto]
    let catalog: Catalog
    let close: () -> Void
    let undoLast: (() async throws -> Void)?
    let commit: ([PhotoChange], [PhotoWritePlan]) async throws -> [PhotoWriteResult]
    private enum TimeMode { case keep, fill, shift, set }
    private enum TagMode { case keep, add, remove, replace }
    @ViewState private var timeMode = TimeMode.keep
    @ViewState private var date = ""
    @ViewState private var minutes = ""
    @ViewState private var editPlace = false
    @ViewState private var fillOnly = true
    @ViewState private var name = ""
    @ViewState private var latitude = ""
    @ViewState private var longitude = ""
    @ViewState private var tagMode = TagMode.keep
    @ViewState private var tags = ""
    @ViewState private var editSource = false
    @ViewState private var source = ""
    @ViewState private var sourcePage: PhotoSourcePage?
    @ViewState private var showingSource = false
    @ViewState private var reset = false
    @ViewState private var writeOriginals = false
    @ViewState private var writes: [PhotoWritePlan] = []
    @ViewState private var results: [PhotoWriteResult] = []
    @ViewState private var restoring = false
    @ViewState private var preview: [PhotoChange]?
    @ViewState private var error: String?
    @ViewState private var saving = false
    @ViewState private var saved = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(!results.isEmpty ? "原件处理结果" : saved ? "已保存照片信息" : restoring ? "确认恢复原件" :
                        preview == nil ? "修正照片信息" : "确认照片修正").font(.title2.bold())
                Spacer()
                if restoring || writeOriginals {
                    Label("先备份再替换 · 库内撤销不会恢复原件", systemImage: "externaldrive").foregroundStyle(.orange)
                } else {
                    Label("仅保存在资料库，不修改原文件", systemImage: "lock").foregroundStyle(.secondary)
                }
            }
            if preview == nil && !restoring {
                controls
            }
            List {
                ForEach(photos.indices, id: \.self) { index in
                    let photo = photos[index]
                    VStack(alignment: .leading, spacing: 5) {
                        Text("\(photo.media.source.name) / \(photo.media.relativePath)").fontWeight(.medium)
                        if !results.isEmpty {
                            let result = results[index]
                            Text(result.message).foregroundStyle(result.updated != nil ? Color.primary : .orange)
                            if let backup = result.backup {
                                Button("在访达中显示备份") { NSWorkspace.shared.activateFileViewerSelecting([backup]) }
                            }
                        } else {
                            value("原片与识别", photo.original)
                            value("当前", photo.fields)
                            if !saved, let change = preview?[index] {
                                value(change.changed ? "保存后" : "保持不变", change.after.fields)
                                    .foregroundStyle(change.changed ? Color.accentColor : Color.secondary)
                            }
                            if !writes.isEmpty {
                                Text(writes[index].summary).foregroundStyle(writes[index].writable ? Color.orange : .secondary)
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
            .listStyle(.bordered(alternatesRowBackgrounds: true))
            if let error { Text(error).foregroundStyle(.red) }
            footer
        }
        .padding(22)
        .frame(width: 820, height: 570)
        .disabled(saving)
        .interactiveDismissDisabled(saving)
        .sheet(isPresented: $showingSource) {
            if let photo = photos.first {
                PhotoSourceSheet(photo: photo, address: source, candidate: sourcePage) { page in
                    sourcePage = page
                    source = page.url
                    editSource = true
                }
            }
        }
        .onAppear {
            guard photos.count == 1, let current = photos.first?.fields else { return }
            date = current.taken
            name = current.location.name
            latitude = current.location.latitude.map { String($0) } ?? ""
            longitude = current.location.longitude.map { String($0) } ?? ""
            fillOnly = current.location.isEmpty
            source = current.source
            sourcePage = current.page
        }
    }

    @ViewBuilder private var footer: some View {
        let count = writes.filter(\.writable).count
        if !results.isEmpty || saved {
            HStack {
                let completed = results.filter { $0.updated != nil }.count
                if !results.isEmpty {
                    Text("成功 \(completed) 张，跳过或失败 \(results.count - completed) 张。库内修正保留。")
                }
                if saved, let undoLast {
                    Button("撤销上批修正", systemImage: "arrow.uturn.backward") {
                        saving = true
                        Task {
                            defer { saving = false }
                            do { try await undoLast(); close() }
                            catch { self.error = error.localizedDescription }
                        }
                    }
                    .help("只撤销库内修正，不恢复原文件")
                }
                Spacer()
                Button("完成") { close() }.keyboardShortcut(.cancelAction)
            }
        } else {
            if writeOriginals && !restoring {
                Text("仅写本次修改的 JPEG 完整时刻、时区和 GPS。日期补录、地名和标签仅留库内。旧信息可能保留在文件中。")
                    .font(.callout).foregroundStyle(.secondary)
            }
            HStack {
                Button("取消") { close() }.keyboardShortcut(.cancelAction)
                if preview == nil && !restoring {
                    Toggle("同时写入原文件", isOn: $writeOriginals).disabled(reset)
                    if photos.count == 1 { Button("恢复原件…") { previewRestore() } }
                }
                Spacer()
                if saving { ProgressView().controlSize(.small) }
                if restoring {
                    Button("确认恢复原件") { save([]) }.buttonStyle(.borderedProminent)
                } else if let preview {
                    let changed = preview.filter(\.changed)
                    Text("库内修正 \(changed.count) 张" + (writeOriginals ? " · 原件可写 \(count) / \(photos.count) 张" : ""))
                    Button("返回修改") { self.preview = nil; writes = []; error = nil }
                    Button(count > 0 ? "保存并写入 \(count) 张原件" : "保存到资料库") { save(changed) }
                        .disabled(changed.isEmpty && count == 0)
                        .buttonStyle(.borderedProminent)
                } else {
                    Button("预览 \(photos.count) 张") { prepare() }.buttonStyle(.borderedProminent)
                }
            }
        }
    }

    private func previewRestore() {
        guard let photo = photos.first else { return }
        saving = true
        Task {
            defer { saving = false }
            do {
                writes = [try await catalog.previewPhotoRestore(photo)]
                restoring = true
                error = nil
            } catch { self.error = error.localizedDescription }
        }
    }

    private func save(_ changes: [PhotoChange]) {
        saving = true
        Task {
            defer { saving = false }
            do {
                results = try await commit(changes, writes)
                error = nil
                saved = undoLast != nil && !changes.isEmpty
                if results.isEmpty && !saved { close() }
            } catch { self.error = error.localizedDescription }
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle("恢复为原片信息和自动标签", isOn: $reset)
                .onChange(of: reset) { if reset { writeOriginals = false } }
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 10) {
                GridRow {
                    Picker("拍摄时间", selection: $timeMode) {
                        Text("不修改").tag(TimeMode.keep)
                        Text("补空白日期").tag(TimeMode.fill)
                        Text("统一偏移").tag(TimeMode.shift)
                        Text("指定日期或时间").tag(TimeMode.set)
                    }
                    .frame(width: 210)
                    switch timeMode {
                    case .keep: Text("缺少拍摄时间时不使用文件时间").foregroundStyle(.secondary)
                    case .fill: TextField("YYYY-MM-DD", text: $date)
                    case .set: TextField("YYYY-MM-DD HH:mm:ss +08:00，可只写日期或留空清除", text: $date)
                    case .shift: TextField("分钟，如 -60 或 90，无时刻的照片将跳过", text: $minutes)
                    }
                }
                GridRow {
                    Toggle("修正地点", isOn: $editPlace)
                    HStack {
                        TextField("地名", text: $name)
                        TextField("纬度", text: $latitude)
                        TextField("经度", text: $longitude)
                        Toggle("仅补空白", isOn: $fillOnly)
                    }
                    .disabled(!editPlace)
                }
                GridRow {
                    Picker("内容标签", selection: $tagMode) {
                        Text("不修改").tag(TagMode.keep)
                        Text("添加").tag(TagMode.add)
                        Text("移除").tag(TagMode.remove)
                        Text("替换全部").tag(TagMode.replace)
                    }
                    .frame(width: 210)
                    TextField("多个标签用逗号分隔，替换时留空可清除", text: $tags)
                        .disabled(tagMode == .keep)
                }
                GridRow {
                    Toggle("修正来源链接", isOn: $editSource)
                    HStack {
                        TextField("粘贴网址，留空清除", text: $source)
                            .disabled(!editSource)
                            .onChange(of: source) {
                                if sourcePage?.url != source.trimmedPhotoInput { sourcePage = nil }
                            }
                        if photos.count == 1 {
                            Button("网页来源与搜图…") { showingSource = true }
                        }
                    }
                }
            }
            .disabled(reset)
            .textFieldStyle(.roundedBorder)
        }
    }

    private func value(_ title: String, _ fields: PhotoFields) -> some View {
        HStack(alignment: .top) {
            Text(title).frame(width: 82, alignment: .leading).foregroundStyle(.secondary)
            Text([fields.taken.isEmpty ? "—" : fields.taken, fields.location.display,
                  fields.tags.isEmpty ? "无标签" : fields.tags.joined(separator: "、"),
                  fields.source.isEmpty ? "无来源" : fields.source,
                  fields.page?.summary ?? ""].filter { !$0.isEmpty }.joined(separator: "  ·  "))
                .textSelection(.enabled)
        }
        .font(.callout)
    }

    private func prepare() {
        var edit = PhotoEdit()
        error = nil
        if reset {
            edit.reset = true
        } else {
            switch timeMode {
            case .keep: break
            case .fill: edit.time = .fillDate(date.trimmedPhotoInput)
            case .set: edit.time = .set(date.trimmedPhotoInput)
            case .shift:
                guard let amount = Int(minutes.trimmedPhotoInput), amount != 0 else {
                    error = "请填写非零整数分钟。"
                    return
                }
                edit.time = .shiftMinutes(amount)
            }
            if editPlace {
                var place = PhotoLocation()
                place.name = name.trimmedPhotoInput
                if !latitude.trimmedPhotoInput.isEmpty || !longitude.trimmedPhotoInput.isEmpty {
                    guard let lat = Double(latitude.trimmedPhotoInput), let lon = Double(longitude.trimmedPhotoInput) else {
                        error = "请同时填写有效的纬度和经度，或只填写地名。"
                        return
                    }
                    place.latitude = lat
                    place.longitude = lon
                }
                edit.location = place
                edit.fillEmptyOnly = fillOnly
            }
            let values = tags.components(separatedBy: CharacterSet(charactersIn: ",，、"))
                .map(\.trimmedPhotoInput).filter { !$0.isEmpty }
            if (tagMode == .add || tagMode == .remove) && values.isEmpty {
                error = "请填写要添加或移除的标签。"
                return
            }
            switch tagMode {
            case .keep: break
            case .add: edit.tags = .add(values)
            case .remove: edit.tags = .remove(values)
            case .replace: edit.tags = .replace(values)
            }
            if editSource {
                edit.source = source.trimmedPhotoInput
                edit.page = sourcePage
            }
        }
        do {
            let changes = try edit.preview(photos)
            if writeOriginals && !reset {
                saving = true
                Task {
                    writes = await catalog.previewPhotoWrites(changes)
                    preview = changes
                    saving = false
                }
            } else {
                preview = changes
            }
        }
        catch { self.error = error.localizedDescription }
    }
}

private extension String {
    var trimmedPhotoInput: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
