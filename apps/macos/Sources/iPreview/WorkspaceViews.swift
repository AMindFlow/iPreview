import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct WorkspaceHost: View {
    @Binding var theme: LibraryTheme
    @AppStorage("librarySidebarCollapse") private var sidebarCollapse = LibrarySidebarCollapse.hidden
    @State private var workspace = WorkspaceSession()
    @State private var settingsSheet = false
    @State private var settingsPage = LibrarySettingsSheet.Page.general

    var body: some View {
        Group {
            if let model = workspace.model {
                LibraryView(theme: $theme, settingsSheet: $settingsSheet, settingsPage: $settingsPage,
                            sidebarCollapse: sidebarCollapse, model: model)
                    .id(model.dataDirectory)
                    .frame(minWidth: 760, minHeight: 500)
            } else {
                WorkspaceChooser(workspace: workspace)
                    .frame(minWidth: 520, idealWidth: 680, minHeight: 380, idealHeight: 440)
            }
        }
        .task { await workspace.start() }
        .sheet(isPresented: $settingsSheet) {
            if let model = workspace.model {
                LibrarySettingsSheet(model: model, workspace: workspace, page: $settingsPage,
                                     sidebarCollapse: $sidebarCollapse)
            }
        }
    }
}

private struct WorkspaceChooser: View {
    let workspace: WorkspaceSession
    @State private var selection: URL?

    var body: some View {
        GeometryReader { geometry in
            if geometry.size.width >= 600 {
                HStack(spacing: 0) {
                    history.frame(width: 232)
                    Divider()
                        .ignoresSafeArea(.container, edges: .top)
                    actions
                }
            } else {
                VStack(spacing: 0) {
                    actions
                    Divider()
                    history.frame(height: workspace.recent.isEmpty ? 105 : 165)
                }
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var history: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("最近打开").font(.headline).padding(.horizontal, 16).padding(.vertical, 12)
            if workspace.recent.isEmpty {
                Text("暂无历史工作区")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(workspace.recent, id: \.self, selection: $selection) { url in
                    WorkspaceRow(url: url, status: workspace.isAvailable(url) ? nil : "不可访问")
                        .tag(url)
                        .onTapGesture(count: 2) { open(url) }
                }
                .listStyle(.sidebar)
                .onKeyPress(phases: .down) { press in
                    guard ShortcutAction.workspaceOpen.matches(press), let selection else { return .ignored }
                    open(selection)
                    return .handled
                }
            }
            if !workspace.recent.isEmpty {
                Divider()
                Button("打开所选") { if let selection { open(selection) } }
                    .help("打开所选（\(ShortcutAction.workspaceOpen.label)，最近打开列表）")
                    .disabled(selection.map { !workspace.isAvailable($0) } ?? true)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .background(.bar)
        .disabled(workspace.operation != nil)
    }

    private var actions: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("选择工作区").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                    Text("工作区保存 iPreview 的索引、专辑和合集。媒体源文件保留在原位置。")
                        .foregroundStyle(.secondary)
                }

                WorkspaceFeedback(workspace: workspace)

                if !workspace.isIsolated {
                    WorkspaceAction(title: "默认位置") {
                        WorkspacePath(url: workspace.defaultDirectory)
                    } action: {
                        Button("使用默认位置") { Task { await workspace.openDefault() } }
                            .buttonStyle(.borderedProminent)
                            .keyboardShortcut(.defaultAction)
                            .help("使用默认位置（↩）")
                    }
                    Divider()
                    WorkspaceAction(title: "选择目录") {
                        Text("打开已有工作区，或选择空文件夹创建工作区。")
                    } action: {
                        Button("选择目录…") { WorkspacePicker.choose(in: workspace) }
                    }
                }
                if workspace.compatibility != nil {
                    Button("备份旧库…") { WorkspacePicker.saveOldCatalog(in: workspace) }
                }
            }
            .padding(24)
            .frame(maxWidth: 660, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .disabled(workspace.operation != nil)
    }

    private func open(_ url: URL) {
        guard workspace.isAvailable(url) else { return }
        Task { await workspace.switchTo(url) }
    }
}

struct WorkspaceSettingsPane: View {
    let workspace: WorkspaceSession
    @State private var migrationTarget: URL?

    var body: some View {
        let recentWorkspaces = workspace.inactiveRegistrations
        let lastRegisteredPath = workspace.lastRegisteredPath
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("工作区").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                WorkspaceFeedback(workspace: workspace)

                if let current = workspace.currentDirectory {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("当前工作区").font(.headline)
                        WorkspaceRow(url: current, status: workspace.isAvailable(current) ? nil : "不可访问")
                    }
                }

                Divider()
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("已有工作区").font(.headline).accessibilityAddTraits(.isHeader)
                        Spacer()
                        Button("清理失效登记") { Task { await workspace.cleanUnavailableRegistrations() } }
                            .buttonStyle(.borderless)
                            .disabled(recentWorkspaces.isEmpty)
                    }
                    if !recentWorkspaces.isEmpty {
                        Text("只移除登记。暂时断开的工作区也会被清理。")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(recentWorkspaces, id: \.self) { url in
                        let available = workspace.isAvailable(url)
                        HStack(spacing: 16) {
                            WorkspaceRow(url: url, status: available ? nil : "不可访问")
                            Spacer(minLength: 0)
                            Button("切换") { Task { await workspace.switchTo(url) } }
                                .disabled(!available)
                                .accessibilityLabel("切换到工作区 \(url.lastPathComponent)")
                            Button("移除登记") {
                                Task { await workspace.removeRegistration(url, lastRegisteredPath: lastRegisteredPath) }
                            }
                                .buttonStyle(.borderless)
                                .accessibilityLabel("移除工作区登记 \(url.lastPathComponent)")
                        }
                    }
                    WorkspaceAction(title: "选择其他目录") {
                        Text("打开已有工作区，或在空文件夹创建工作区并切换。")
                    } action: {
                        Button("选择目录…") { WorkspacePicker.choose(in: workspace) }
                    }
                }
                .disabled(isWorking)

                Divider()
                WorkspaceAction(title: "迁移当前工作区") {
                    Text("将工作区复制到空目录，校验通过后切换。原工作区会保留，媒体源文件留在原位置。")
                } action: {
                    Button("迁移工作区…") {
                        migrationTarget = LibraryBackupPicker.directory(title: "选择迁移目标目录")
                    }
                    .disabled(isWorking || !(workspace.currentDirectory.map(workspace.isAvailable) ?? false))
                }

                if workspace.operation == .migrating {
                    Button("取消迁移") { workspace.cancelMigration() }
                        .keyboardShortcut(ShortcutAction.cancelMigration.shortcut)
                        .help("取消迁移（\(ShortcutAction.cancelMigration.label)）")
                }
                if workspace.compatibility != nil {
                    Button("备份旧库…") { WorkspacePicker.saveOldCatalog(in: workspace) }
                        .disabled(isWorking)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(24)
        }
        .alert("迁移工作区？", isPresented: Binding(
            get: { migrationTarget != nil }, set: { if !$0 { migrationTarget = nil } }
        ), presenting: migrationTarget) { target in
            Button("取消", role: .cancel) { migrationTarget = nil }
            Button("迁移并切换") { workspace.migrate(to: target) }
        } message: { target in
            Text("将工作区复制到\n\(target.path)\n校验成功后切换。原工作区和媒体源文件保留原位。")
        }
    }

    private var isWorking: Bool { workspace.operation != nil || workspace.model?.isWorking == true }
}

private struct WorkspaceAction<Detail: View, Action: View>: View {
    let title: String
    @ViewBuilder let detail: () -> Detail
    @ViewBuilder let action: () -> Action

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 20) {
                label.frame(minWidth: 215, maxWidth: .infinity, alignment: .leading)
                action().fixedSize()
            }
            VStack(alignment: .leading, spacing: 8) {
                label
                action().frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
    }

    private var label: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.headline)
            detail().font(.callout).foregroundStyle(.secondary)
        }
    }
}

private struct WorkspaceRow: View {
    let url: URL
    let status: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(url.lastPathComponent).fontWeight(.medium)
                if let status {
                    Label(status, systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
            WorkspacePath(url: url)
        }
        .padding(.vertical, 4)
    }
}

private struct WorkspacePath: View {
    let url: URL

    var body: some View {
        Text(url.path)
            .font(.callout)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
            .help(url.path)
    }
}

private struct WorkspaceFeedback: View {
    let workspace: WorkspaceSession

    var body: some View {
        if let operation = workspace.operation {
            ProgressView(operation.message)
                .progressViewStyle(.linear)
        } else if let error = workspace.error {
            Label(error, systemImage: "exclamationmark.triangle")
                .font(.callout)
                .foregroundStyle(.red)
                .textSelection(.enabled)
                .accessibilityAddTraits(.updatesFrequently)
        } else if let notice = workspace.notice {
            Text(notice).font(.callout).foregroundStyle(.secondary)
                .accessibilityAddTraits(.updatesFrequently)
        }
    }
}

private enum WorkspacePicker {
    @MainActor
    static func choose(in workspace: WorkspaceSession) {
        guard let selected = LibraryBackupPicker.directory(title: "选择工作区目录") else { return }
        Task { await workspace.choose(selected) }
    }

    @MainActor
    static func saveOldCatalog(in workspace: WorkspaceSession) {
        guard let destination = LibraryBackupPicker.save(name: "旧资料库-快照", type: .data) else { return }
        Task { await workspace.saveCompatibilitySnapshot(to: destination) }
    }
}
