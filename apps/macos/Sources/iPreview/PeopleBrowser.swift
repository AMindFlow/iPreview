import SwiftUI
import iPreviewCore

struct PeopleBrowser: View {
    let catalog: Catalog
    let photos: [ClassifiedPhoto]
    let back: () -> Void
    let createAlbum: ([Int64]) -> Void

    @ViewState private var people: [PhotoPerson] = []
    @ViewState private var query = ""
    @ViewState private var selection: Int64?
    @ViewState private var preview: PhotoPerson?
    @ViewState private var photoIndex = 0
    @ViewState private var remaining = 0
    @ViewState private var scanComplete = false
    @ViewState private var paused = false
    @ViewState private var saving = false
    @ViewState private var error: String?
    @ViewState private var splitting = false
    @ViewState private var splitIDs: Set<Int64> = []
    @ViewState private var naming: PhotoPerson?
    @ViewState private var name = ""
    @ViewState private var destination: PhotoPerson?

    private var suspended: Bool {
        paused || saving || splitting || naming != nil || destination != nil || preview != nil
    }

    var body: some View {
        let matches = people.filter { $0.matches(query) }
        let current = matches.first(where: { $0.id == selection }) ?? matches.first
        Group {
            if let preview {
                PhotoGroupPreview(title: preview.title, items: preview.faces.map(\.media), index: $photoIndex) { self.preview = nil }
            } else {
                VStack(spacing: 14) {
                    HStack {
                        Button("全部照片", systemImage: "chevron.left", action: back)
                            .keyboardShortcut(.cancelAction)
                            .help("返回全部照片（Esc）")
                        Text("人物").font(.title2.bold())
                        Text("\(people.count) 组").foregroundStyle(.secondary)
                        Spacer()
                        if remaining > 0 {
                            if !paused { ProgressView().controlSize(.small) }
                            Text("本地分析 · 剩余 \(remaining) 张").foregroundStyle(.secondary)
                            Button(paused ? "继续" : "暂停") { paused.toggle() }
                        }
                    }
                    .disabled(splitting)
                    HStack(spacing: 16) {
                        sidebar(matches, selected: current?.id)
                            .frame(width: 222)
                            .disabled(splitting)
                        Divider()
                        if let current {
                            results(current)
                        } else {
                            ContentUnavailableView(remaining > 0 ? "正在查找人脸" : "没有匹配的人物",
                                                   systemImage: "person.2",
                                                   description: Text(query.isEmpty ? "在本机分析照片，无需预先命名。" : "试试其他名称或编号。"))
                        }
                    }
                    if let error {
                        Text(error).foregroundStyle(.red).lineLimit(2).help(error)
                    }
                }
            }
        }
        .disabled(saving)
        .interactiveDismissDisabled(saving)
        .task(id: suspended, priority: .utility) {
            guard !suspended, !scanComplete else { return }
            do {
                try await catalog.analyzePeople(in: photos) { progress in
                    guard !Task.isCancelled else { return }
                    people = progress.people
                    remaining = progress.remaining
                    scanComplete = progress.remaining == 0
                    if selection == nil { selection = people.first?.id }
                    if let last = progress.lastFailure {
                        error = "\(progress.failed) 张分析失败。\(last)"
                    }
                }
            } catch is CancellationError {
                return
            } catch {
                remaining = 0
                self.error = error.localizedDescription
            }
        }
        .sheet(item: $naming) { person in
            VStack(alignment: .leading, spacing: 14) {
                Text("命名人物").font(.title2.bold())
                TextField("姓名，留空恢复编号", text: $name).textFieldStyle(.roundedBorder)
                HStack {
                    Spacer()
                    Button("取消") { naming = nil }.keyboardShortcut(.cancelAction)
                    Button("保存") {
                        let value = name
                        change {
                            try await catalog.namePerson(person, name: value)
                            return person.id
                        }
                        naming = nil
                    }
                    .keyboardShortcut(.defaultAction)
                }
            }
            .padding(22)
            .frame(width: 340)
        }
        .alert("合并人物", isPresented: Binding(get: { destination != nil }, set: { if !$0 { destination = nil } }),
               presenting: destination) { target in
            Button("取消", role: .cancel) {}
            Button("合并", role: .destructive) {
                guard let current else { return }
                change {
                    try await catalog.mergePerson(current, into: target)
                    return target.id
                }
            }
        } message: { target in
            Text("将「\(current?.title ?? "")」的全部照片归入「\(target.title)」，仅保留目标组名称。")
        }
    }

    private func sidebar(_ matches: [PhotoPerson], selected: Int64?) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("搜索人物名称或编号", text: $query)
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("person-search")
            ScrollView {
                LazyVStack(spacing: 4) {
                    ForEach(matches) { person in
                        Button {
                            selection = person.id
                            photoIndex = 0
                        } label: {
                            HStack(spacing: 10) {
                                FaceThumbnail(face: person.faces[0]).frame(width: 46, height: 46)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(person.title).fontWeight(.medium).lineLimit(1)
                                    Text("\(person.faces.count) 张").foregroundStyle(.secondary).font(.caption)
                                }
                                Spacer()
                            }
                            .padding(7)
                            .background(selected == person.id ? Color.accentColor.opacity(0.17) : .clear,
                                        in: .rect(cornerRadius: 9))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(person.title)，\(person.faces.count) 张")
                        .accessibilityAddTraits(selected == person.id ? .isSelected : [])
                    }
                }
            }
            Label("仅在当前工作区处理和保存", systemImage: "lock").font(.caption).foregroundStyle(.secondary)
        }
    }

    private func results(_ person: PhotoPerson) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(person.title).font(.title3.bold()).lineLimit(1).help(person.title)
                Text("\(person.faces.count) 张").foregroundStyle(.secondary)
                Spacer()
                if splitting {
                    Button("取消") { finishSplit() }.keyboardShortcut(.cancelAction)
                    Button("拆出 \(splitIDs.count) 张") {
                        let ids = splitIDs
                        change { try await catalog.splitPerson(person, faceIDs: ids) }
                    }
                    .disabled(splitIDs.isEmpty || splitIDs.count == person.faces.count)
                    .buttonStyle(.borderedProminent)
                } else {
                    Button("命名", systemImage: "pencil") { name = person.name; naming = person }
                    Button("拆分") { splitting = true }.disabled(person.faces.count < 2)
                    Menu("合并到") {
                        ForEach(people.filter { $0.id != person.id }) { target in
                            Button(target.title) { destination = target }
                        }
                    }
                    .fixedSize()
                    .disabled(people.count < 2)
                }
            }
            if splitting {
                Text("选择误归入的人脸，拆到新组。合照中的其他人不受影响。").foregroundStyle(.secondary)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 158), spacing: 12)], spacing: 12) {
                        ForEach(Array(person.faces.enumerated()), id: \.element.id) { index, face in
                            Button {
                                if splitting {
                                    if !splitIDs.insert(face.id).inserted { splitIDs.remove(face.id) }
                                } else {
                                    photoIndex = index
                                    preview = person
                                }
                            } label: {
                                VStack(alignment: .leading, spacing: 5) {
                                    ZStack(alignment: .bottomLeading) {
                                        MediaThumbnail(media: face.media)
                                            .frame(height: 137)
                                            .clipShape(.rect(cornerRadius: 8))
                                        FaceThumbnail(face: face).frame(width: 44, height: 44)
                                            .overlay(Circle().stroke(.white, lineWidth: 2)).padding(8)
                                    }
                                    .overlay(alignment: .topTrailing) {
                                        if splitting {
                                            Image(systemName: splitIDs.contains(face.id) ? "checkmark.circle.fill" : "circle")
                                                .font(.title2).foregroundStyle(.white).shadow(radius: 2).padding(8)
                                        }
                                    }
                                    Text(face.media.name).lineLimit(1).truncationMode(.middle).font(.callout)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .id(face.id)
                            .help(face.media.relativePath)
                            .accessibilityLabel((splitting ? "选择 " : "预览 ") + face.media.name)
                        }
                    }
                }
                .onAppear {
                    if person.faces.indices.contains(photoIndex) {
                        proxy.scrollTo(person.faces[photoIndex].id, anchor: .center)
                    }
                }
            }
            HStack {
                Text("点击照片预览 · 方向键切换").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("从当前结果创建合集") { createAlbum(person.faces.map(\.media.id)) }
                    .buttonStyle(.borderedProminent)
            }
            .disabled(splitting)
        }
    }

    private func finishSplit() {
        splitting = false
        splitIDs.removeAll()
    }

    private func change(_ action: @escaping @MainActor () async throws -> Int64) {
        saving = true
        Task {
            defer { saving = false }
            do {
                let id = try await action()
                people = try await catalog.people(in: photos)
                query = ""
                selection = id
                photoIndex = 0
                finishSplit()
                error = nil
            } catch { self.error = error.localizedDescription }
        }
    }
}

private struct FaceThumbnail: View {
    let face: PhotoPerson.Face
    @ViewState private var image: CGImage?

    var body: some View {
        ZStack {
            Color.mediaSurface
            if let image {
                Image(decorative: image, scale: 1).resizable().scaledToFill()
            } else {
                Image(systemName: "person.fill").foregroundStyle(.secondary)
            }
        }
        .clipShape(Circle())
        .accessibilityHidden(true)
        .task(id: face.id) {
            image = nil
            guard let photo = await MediaImages.thumbnail(for: face.media, limit: 800), !Task.isCancelled else { return }
            let rect = face.bounds.applying(.init(scaleX: CGFloat(photo.width), y: CGFloat(photo.height)))
            image = photo.cropping(to: rect.insetBy(dx: -rect.width * 0.12, dy: -rect.height * 0.12))
        }
    }
}

struct PhotoGroupPreview: View {
    let title: String
    let items: [Media]
    @Binding var index: Int
    let close: () -> Void
    var edit: (() -> Void)? = nil

    var body: some View {
        let item = items[index]
        VStack(spacing: 12) {
            HStack {
                Button("返回列表", systemImage: "chevron.left", action: close)
                    .keyboardShortcut(.cancelAction).help("返回列表（Esc）")
                Text(title).font(.headline).lineLimit(1)
                Spacer()
                Text(item.name).lineLimit(1).truncationMode(.middle)
                Text("\(index + 1) / \(items.count)").monospacedDigit().foregroundStyle(.secondary)
            }
            PhotoCanvas(media: item).id(item.id)
                .background(.black, in: .rect(cornerRadius: 8))
                .clipShape(.rect(cornerRadius: 8))
            HStack {
                if let edit {
                    Button("媒体元信息", action: edit).keyboardShortcut(ShortcutAction.metadata.shortcut)
                }
                Button("收起预览", action: close).keyboardShortcut(.space, modifiers: [])
                Button("上一张", systemImage: "chevron.left") { index -= 1 }
                    .keyboardShortcut(.leftArrow, modifiers: []).disabled(index == 0).help("上一张（←）")
                Button("下一张", systemImage: "chevron.right") { index += 1 }
                    .keyboardShortcut(.rightArrow, modifiers: []).disabled(index + 1 == items.count).help("下一张（→）")
            }
        }
    }
}
