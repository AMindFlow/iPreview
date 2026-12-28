import SwiftUI
import iPreviewCore

struct ImportSheet: View {
    let inspection: SourceInspection
    let confirm: (ImportCandidate, String) -> Void
    @Environment(\.dismiss) private var dismiss
    @ViewState private var layout: iPreviewCore.Layout?
    @State private var displayName = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("导入「\(inspection.root.lastPathComponent)」")
                .font(.title2.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            Text(inspection.root.path)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            LabeledContent("显示名称") {
                TextField(inspection.root.lastPathComponent, text: $displayName)
                    .textFieldStyle(.roundedBorder)
            }
            if inspection.candidates.count > 1 {
                Picker("目录结构", selection: $layout) {
                    ForEach(inspection.candidates) { candidate in
                        Text(summary(candidate)).tag(Optional(candidate.layout))
                    }
                }
                .pickerStyle(.radioGroup)
            } else if let candidate = inspection.candidates.first {
                Label(summary(candidate), systemImage: "folder")
            }
            if let candidate = inspection.candidates.first(where: { $0.layout == layout }) {
                SourceScanSummaryView(summary: inspection.summary(for: candidate))
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                    .help("取消（Esc）")
                    .keyboardShortcut(.cancelAction)
                Button("导入") {
                    if let candidate = inspection.candidates.first(where: { $0.layout == layout }) {
                        confirm(candidate, displayName)
                    }
                }
                .keyboardShortcut(.defaultAction)
                .help("导入（↩）")
                .disabled(layout == nil)
            }
        }
        .padding(24)
        .frame(width: 460)
        .onAppear {
            if inspection.candidates.count == 1 { layout = inspection.candidates.first?.layout }
        }
    }

    private func summary(_ candidate: ImportCandidate) -> String {
        if candidate.layout == .flat && candidate.videoWorkCount > 0 {
            return "视频作品 · \(candidate.entries.count) 项"
        }
        return "\(candidate.layout.title) · \(candidate.albumCount) 个专辑，\(candidate.entries.count) 项"
    }
}

struct SourceScanSummaryView: View {
    let summary: SourceScanSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("忽略 \(summary.ignoredCount) 项，扫描问题 \(summary.issues.count) 项")
            if !summary.issues.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(summary.issues) { issue in
                            Text("\(issue.path)：\(issue.reason)")
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 140)
            }
        }
        .font(.callout)
        .foregroundStyle(.secondary)
    }
}

struct SourceMaintenanceSheet: View {
    let title: String
    let path: String?
    let summary: String
    let paths: [String]
    let action: String
    let confirm: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.title2.weight(.semibold))
            if let path { Text(path).textSelection(.enabled) }
            Text(summary).foregroundStyle(.secondary)
            if !paths.isEmpty {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(paths, id: \.self) { path in Text(path) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 150)
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .help("取消（Esc）")
                Button(action, action: confirm)
            }
        }
        .padding(24)
        .frame(width: 460)
    }
}

struct NewAlbumSheet: View {
    init(initialName: String = "", confirm: @escaping (String) -> Void) {
        _name = ViewState(initialValue: initialName)
        self.confirm = confirm
    }

    let confirm: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool
    @ViewState private var name = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Text("新建合集")
                .font(.title2.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            TextField("合集名称", text: $name)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .accessibilityIdentifier("album-name")
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                    .help("取消（Esc）")
                    .keyboardShortcut(.cancelAction)
                Button("创建") {
                    confirm(name)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .help("创建（↩）")
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(24)
        .frame(width: 380)
        .onAppear { focused = true }
    }
}

struct SourceNameEdit: Identifiable {
    let id = UUID()
    let source: Source
    let path: String
    let mediaID: Int64?
    let expectedFolderMemberID: Int64?
    let folder: LibraryPage?

    init(media: Media) {
        source = media.source
        path = media.relativePath
        mediaID = media.id
        expectedFolderMemberID = nil
        folder = nil
    }

    init(folder: LibraryFolder) {
        self.init(folder: folder.page, source: folder.cover.source, expectedMember: folder.cover)
    }

    init(folder: LibraryPage, source: Source, expectedMember: Media?) {
        self.source = source
        mediaID = nil
        expectedFolderMemberID = expectedMember.flatMap { $0.isAvailable ? $0.id : nil }
        self.folder = folder
        switch folder {
        case .creator(_, let path), .folder(_, let path):
            self.path = path
        default:
            preconditionFailure("A folder card must represent an indexed directory")
        }
    }

    var sourcePath: String { source.url.appendingPathComponent(path).path }
    var name: String {
        let leaf = (path as NSString).lastPathComponent
        return mediaID == nil ? leaf : (leaf as NSString).deletingPathExtension
    }
    var fileExtension: String? { mediaID == nil ? nil : (path as NSString).pathExtension }
}

struct SourceNameSheet: View {
    let edit: SourceNameEdit
    let save: (String) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool
    @ViewState private var name: String
    @ViewState private var selection: TextSelection?
    @ViewState private var isSaving = false
    @ViewState private var error: String?

    init(edit: SourceNameEdit, save: @escaping (String) async throws -> Void) {
        self.edit = edit
        self.save = save
        _name = ViewState(initialValue: edit.name)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Text(edit.mediaID == nil ? "重命名源文件夹" : "重命名源文件")
                .font(.title2.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            Text(edit.sourcePath)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .truncationMode(.middle)
            HStack(spacing: 5) {
                TextField("名称", text: $name, selection: $selection)
                    .textFieldStyle(.roundedBorder)
                    .focused($focused)
                    .accessibilityIdentifier("source-item-name")
                    .onSubmit(submit)
                if let fileExtension = edit.fileExtension {
                    Text("." + fileExtension)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("文件扩展名 \(fileExtension)")
                }
            }
            .disabled(isSaving)
            if let error {
                Text(error)
                    .font(.callout)
                    .foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .help("取消（Esc）")
                    .disabled(isSaving)
                Button("重命名", action: submit)
                    .keyboardShortcut(.defaultAction)
                    .help("重命名（↩）")
                    .disabled(isSaving || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(24)
        .frame(width: 460)
        .interactiveDismissDisabled(isSaving)
        .task {
            focused = true
            await Task.yield()
            selection = TextSelection(range: name.startIndex..<name.endIndex)
        }
    }

    private func submit() {
        guard !isSaving, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        isSaving = true
        error = nil
        Task {
            defer { isSaving = false }
            do {
                try await save(name)
                dismiss()
            } catch {
                self.error = error.localizedDescription
                focused = true
            }
        }
    }
}
