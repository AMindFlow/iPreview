import AppKit
import SwiftUI
import UniformTypeIdentifiers
import iPreviewCore

@MainActor
enum LibraryBackupPicker {
    static func directory(title: String) -> URL? {
        let panel = NSOpenPanel()
        panel.title = title
        panel.prompt = "选择"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        return panel.runModal() == .OK ? panel.url : nil
    }

    static func save(name: String, type: UTType) -> URL? {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [type]
        panel.nameFieldStringValue = name
        panel.canCreateDirectories = true
        return panel.runModal() == .OK ? panel.url : nil
    }

    static func json() -> URL? {
        let panel = NSOpenPanel()
        panel.title = "选择组织备份"
        panel.prompt = "打开"
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        return panel.runModal() == .OK ? panel.url : nil
    }
}

struct LibrarySettingsSheet: View {
    enum Page { case general, shortcuts, backup, workspace }
    let model: LibraryModel
    let workspace: WorkspaceSession
    @Binding var page: Page
    @Binding var sidebarCollapse: LibrarySidebarCollapse
    @Environment(\.dismiss) private var dismiss
    @State private var restore: PortableLibraryBackup?
    @State private var feedback = ""
    @State private var failure = false

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 16) {
                Text("设置").font(.title2.bold())
                VStack(alignment: .leading, spacing: 4) {
                    pageButton(.general, title: "常规", symbol: "gearshape")
                    pageButton(.shortcuts, title: "快捷键", symbol: "keyboard")
                    pageButton(.backup, title: "备份", symbol: "externaldrive")
                    if !workspace.isIsolated {
                        pageButton(.workspace, title: "工作区", symbol: "folder")
                    }
                }
                .disabled(model.isWorking || workspace.operation != nil)
                Spacer(minLength: 0)
            }
            .padding(16)
            .frame(width: 150)
            .background(.bar)

            Divider()
            Group {
                if page == .general {
                    general
                } else if page == .shortcuts {
                    ShortcutSettings()
                } else if page == .workspace {
                    VStack(spacing: 0) {
                        WorkspaceSettingsPane(workspace: workspace)
                        HStack {
                            Spacer()
                            Button("关闭") { dismiss() }
                                .disabled(model.isWorking || workspace.operation != nil)
                        }
                        .padding([.horizontal, .bottom], 24)
                    }
                } else if let restore {
                    LibraryRestorePanel(backup: restore, model: model, back: { self.restore = nil }, close: { dismiss() })
                } else {
                    menu
                }
            }
            .frame(width: 560, height: 470, alignment: .topLeading)
        }
        .interactiveDismissDisabled(model.isWorking || workspace.operation != nil)
    }

    private var general: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("常规").font(.title2.bold())
            Picker("侧边栏收起时", selection: $sidebarCollapse) {
                ForEach(LibrarySidebarCollapse.allCases, id: \.self) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .fixedSize()
            .accessibilityIdentifier("sidebar-collapse-mode")
            if let catalog = model.catalog {
                Divider()
                DistrictSettings(catalog: catalog)
                Divider()
                HiddenRecommendationSettings(catalog: catalog)
            }
            Spacer()
            HStack {
                Spacer()
                Button("关闭") { dismiss() }
                    .help("关闭（Esc）")
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(24)
    }

    private func pageButton(_ destination: Page, title: String, symbol: String) -> some View {
        Button {
            restore = nil
            page = destination
        } label: {
            Label(title, systemImage: symbol)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(Color.accentColor.opacity(page == destination ? 0.16 : 0), in: .rect(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(page == destination ? .isSelected : [])
    }

    private var menu: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("资料库备份与恢复").font(.title2.bold())
            ScrollView {
                backupOptions
            }
            HStack {
                Spacer()
                Button("关闭") { dismiss() }
                    .help("关闭（Esc）")
                    .keyboardShortcut(.cancelAction)
                    .disabled(model.isWorking)
            }
        }
        .padding(24)
    }

    private var backupOptions: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Button("导出组织备份…", action: export)
                    Button("恢复组织备份…", action: openRestore)
                }
                .disabled(model.isWorking)
                Text("JSON 保存资料库组织、相对路径及手动修正的照片时间、地点、标签和来源。人物分组和人脸特征仅保留在本机工作区。请在空资料库中恢复，并为每个来源选择目录。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            Divider()
            VStack(alignment: .leading, spacing: 7) {
                Text("自动备份").font(.headline)
                if let folder = model.backupSettings.folder {
                    Text(folder.path).font(.callout).textSelection(.enabled)
                    if let last = model.backupSettings.lastBackupAt {
                        Text("上次备份 \(last.formatted(date: .abbreviated, time: .shortened))")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Text("未启用").foregroundStyle(.secondary)
                }
                Picker("备份频率", selection: Binding(
                    get: { model.backupSettings.interval },
                    set: { interval in
                        report("") { try await model.setAutomaticBackupInterval(interval) }
                    }
                )) {
                    ForEach(LibraryBackupInterval.allCases, id: \.self) { interval in
                        Text(interval.rawValue).tag(interval)
                    }
                }
                .fixedSize()
                .help("小时按经过时间计算，天和月按本地日历计算。")
                HStack {
                    Button("选择备份目录…") {
                        guard let folder = LibraryBackupPicker.directory(title: "选择自动备份目录") else { return }
                        report("自动备份已启用。") { try await model.setAutomaticBackupDirectory(folder) }
                    }
                    if model.backupSettings.folder != nil {
                        Button("停用") {
                            report("自动备份已停用。") { try await model.setAutomaticBackupDirectory(nil) }
                        }
                    }
                }
            }
            .disabled(model.isWorking)

            if let automaticBackupNotice = model.automaticBackupNotice {
                Text(automaticBackupNotice).foregroundStyle(.red)
            }
            if !feedback.isEmpty {
                Text(feedback)
                    .foregroundStyle(failure ? Color.red : .secondary)
                    .accessibilityAddTraits(.updatesFrequently)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func export() {
        guard let url = LibraryBackupPicker.save(name: "iPreview-library", type: .json) else { return }
        report("组织备份已导出。") { try await model.exportBackup(to: url) }
    }

    private func openRestore() {
        guard let url = LibraryBackupPicker.json() else { return }
        report("") { restore = try await model.openBackupForRestore(url) }
    }

    private func report(_ success: String, operation: @escaping () async throws -> Void) {
        feedback = ""
        Task {
            do {
                try await operation()
                failure = false
                feedback = success
            } catch {
                failure = true
                feedback = error.localizedDescription
            }
        }
    }
}

private struct LibraryRestorePanel: View {
    let backup: PortableLibraryBackup
    let model: LibraryModel
    let back: () -> Void
    let close: () -> Void

    @State private var mappings: [Int64: URL] = [:]
    @State private var preview: LibraryRestorePreview?
    @State private var failure: String?
    @State private var recheck = 0

    private struct Request: Equatable {
        let mappings: [Int64: URL]
        let recheck: Int
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("恢复预览").font(.title2.bold())
            Text("为每个来源选择原媒体所在的文件夹。缺失媒体和合集引用会保留，以便之后重新扫描。")
                .foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(backup.sources) { source in
                        sourceRow(source)
                        Divider()
                    }
                    if let preview, !preview.collections.isEmpty {
                        Text("合集").font(.headline)
                        ForEach(preview.collections) { collection in
                            LabeledContent(collection.name) {
                                Text("匹配 \(collection.matching) 项，缺失 \(collection.missing) 项")
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .padding(.trailing, 10)
            }
            if let failure {
                Text(failure).foregroundStyle(.red)
            } else if preview == nil {
                ProgressView().controlSize(.small).accessibilityLabel("正在核对文件")
            }
            HStack {
                Button("返回", action: back)
                    .keyboardShortcut(.cancelAction)
                    .help("返回（Esc）")
                Button("刷新预览") { recheck += 1 }
                Spacer()
                Button("确认恢复", action: apply)
                    .keyboardShortcut(.defaultAction)
                    .help("确认恢复（↩）")
                    .disabled(preview == nil || mappings.count != backup.sources.count)
            }
            .disabled(model.isWorking)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: Request(mappings: mappings, recheck: recheck)) {
            let selected = mappings
            preview = nil
            failure = nil
            do {
                let result = try await model.previewRestore(backup, mappings: selected)
                if !Task.isCancelled { preview = result }
            } catch {
                if !Task.isCancelled { failure = error.localizedDescription }
            }
        }
    }

    private func sourceRow(_ source: PortableLibraryBackup.SourceMapping) -> some View {
        let result = preview?.sources.first { $0.id == source.id }
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(source.displayName ?? source.name).font(.headline)
                if let name = source.displayName, name != source.name {
                    Text(source.name).foregroundStyle(.secondary)
                }
                Spacer()
                Button(mappings[source.id] == nil ? "选择目录…" : "更换目录…") {
                    guard let folder = LibraryBackupPicker.directory(title: "映射\(source.displayName ?? source.name)") else { return }
                    mappings[source.id] = folder
                }
                .disabled(model.isWorking)
            }
            if let folder = mappings[source.id] {
                Text(folder.path).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                if let result {
                    paths("匹配", result.matching)
                    paths("缺失", result.missing)
                }
            } else {
                Text("尚未映射，\(source.mediaCount) 项").foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func paths(_ title: String, _ values: [String]) -> some View {
        if values.isEmpty {
            Text("\(title) 0 项").foregroundStyle(.secondary)
        } else {
            DisclosureGroup("\(title) \(values.count) 项") {
                Text(values.joined(separator: "\n")).font(.callout).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func apply() {
        guard let preview,
              preview.sources.allSatisfy({ $0.folder == mappings[$0.id]?.standardizedFileURL }) else { return }
        Task {
            do {
                try await model.restoreBackup(backup, preview: preview)
                close()
            } catch {
                failure = error.localizedDescription
                self.preview = nil
            }
        }
    }
}

private struct DistrictSettings: View {
    let catalog: Catalog
    @State private var status = DistrictStatus.absent
    @State private var busy = false
    @State private var error = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("按区县推荐照片", systemImage: "map").font(.headline)
            Text("在本工作区离线查找区县。优先采用手填地名，无法匹配的坐标不分组。不会上传位置或修改照片。")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                if status == .absent {
                    Button("安装离线边界…") {
                        let picker = NSOpenPanel()
                        picker.title = "选择区县边界 GeoJSON"
                        picker.allowedContentTypes = [.json, UTType(filenameExtension: "geojson") ?? .data]
                        if picker.runModal() == .OK, let file = picker.url {
                            update { try await catalog.installDistricts(from: file) }
                        }
                    }
                    Text("WGS84 · GeoJSON · 最大 64 MB").font(.caption).foregroundStyle(.secondary)
                } else {
                    Toggle("启用区县边界", isOn: Binding(get: { status == .enabled }, set: { value in
                        update { try await catalog.enableDistricts(value) }
                    })).toggleStyle(.switch)
                    Spacer()
                    Button("卸载边界") { update { try await catalog.uninstallDistricts() } }
                        .help("只移除本工作区的安装副本，保留导入文件及已有合集。")
                }
                if busy { ProgressView().controlSize(.small) }
            }
            .disabled(busy)
            if !error.isEmpty { Text(error).foregroundStyle(.red) }
        }
        .task { status = await catalog.districtStatus }
    }

    private func update(_ action: @escaping @MainActor () async throws -> Void) {
        busy = true
        error = ""
        Task {
            do { try await action() } catch { self.error = error.localizedDescription }
            status = await catalog.districtStatus
            busy = false
        }
    }
}

private struct HiddenRecommendationSettings: View {
    let catalog: Catalog
    @State private var hidden: [HiddenRecommendation] = []
    @State private var error = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("已隐藏的推荐合集", systemImage: "eye.slash").font(.headline)
            if hidden.isEmpty {
                Text("暂无隐藏的推荐").font(.caption).foregroundStyle(.secondary)
            } else {
                ScrollView {
                    LazyVStack {
                        ForEach(hidden) { group in
                            HStack {
                                Text(group.name).lineLimit(1)
                                Spacer()
                                Text("\(group.dimension) · \(group.count) 张").foregroundStyle(.secondary)
                                Button("恢复") {
                                    Task {
                                        do {
                                            try await catalog.restoreRecommendation(group.id)
                                            hidden.removeAll { $0.id == group.id }
                                            error = ""
                                        } catch { self.error = error.localizedDescription }
                                    }
                                }
                                .help("恢复后，仍符合条件的照片会重新出现在推荐合集中。")
                            }
                        }
                    }
                }.frame(maxHeight: 92)
            }
            if !error.isEmpty { Text(error).foregroundStyle(.red) }
        }
        .task {
            do { hidden = try await catalog.hiddenRecommendations() }
            catch { self.error = error.localizedDescription }
        }
    }
}
