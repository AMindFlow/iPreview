import SwiftUI
import iPreviewCore

struct PhotoEditorSheet: View {
    let photos: [ClassifiedPhoto]
    let commit: ([PhotoChange]) async -> Void
    @Environment(\.dismiss) private var dismiss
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
    @ViewState private var preview: [PhotoChange]?
    @ViewState private var error: String?
    @ViewState private var saving = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(preview == nil ? "修正照片信息" : "确认库内修正").font(.title2.bold())
                Spacer()
                Label("仅保存在资料库，不修改原文件", systemImage: "lock").foregroundStyle(.secondary)
            }
            if preview == nil {
                controls
            }
            List {
                ForEach(photos.indices, id: \.self) { index in
                    let photo = photos[index]
                    VStack(alignment: .leading, spacing: 5) {
                        Text("\(photo.media.source.name) / \(photo.media.relativePath)").fontWeight(.medium)
                        value("原片与识别", photo.original)
                        value("当前", photo.fields)
                        if let change = preview?[index] {
                            value(change.changed ? "保存后" : "保持不变", change.after.fields)
                                .foregroundStyle(change.changed ? Color.accentColor : Color.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
            .listStyle(.bordered(alternatesRowBackgrounds: true))
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction).help("取消（Esc）")
                Spacer()
                if let preview {
                    let changed = preview.filter(\.changed)
                    Text("\(photos.count) 张中将修正 \(changed.count) 张").foregroundStyle(.secondary)
                    Button("返回修改") { self.preview = nil }
                    Button("保存到资料库") {
                        saving = true
                        Task {
                            await commit(changed)
                            dismiss()
                        }
                    }
                    .disabled(changed.isEmpty)
                    .buttonStyle(.borderedProminent)
                } else {
                    Button("预览 \(photos.count) 张") { prepare() }
                        .buttonStyle(.borderedProminent)
                }
            }
        }
        .padding(22)
        .frame(width: 780, height: 560)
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

    private var controls: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle("恢复为原片信息和自动标签", isOn: $reset)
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
                            Button("核对网页来源…") { showingSource = true }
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
        do { preview = try edit.preview(photos) }
        catch { self.error = error.localizedDescription }
    }
}

private extension String {
    var trimmedPhotoInput: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
