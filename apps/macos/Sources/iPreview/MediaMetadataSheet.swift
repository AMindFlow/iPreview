import AppKit
import SwiftUI
import iPreviewCore

struct MediaMetadataSheet: View {
    let media: Media
    let model: LibraryModel
    @Environment(\.dismiss) private var dismiss
    @State private var result: Result<MediaMetadata, Error>?
    @State private var edit: Mp3MetadataEdit?
    @State private var title = ""
    @State private var artist = ""
    @State private var working = false
    @State private var editError: String?
    @State private var backup: URL?
    @State private var history: [Mp3MetadataVersion]?
    @State private var rollback: Mp3MetadataRollback?

    private var supportsEditing: Bool {
        guard case .success = result else { return false }
        return media.kind == .audio && (media.name as NSString).pathExtension.caseInsensitiveCompare("mp3") == .orderedSame
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("媒体元信息")
                .font(.headline)
            Text(media.name)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            if let rollback {
                rollbackFields(rollback)
            } else if let history {
                historyList(history)
            } else if edit != nil {
                Grid(alignment: .leading) {
                    GridRow {
                        Text("标题")
                        TextField("标题", text: $title).labelsHidden()
                    }
                    GridRow {
                        Text("艺人")
                        TextField("艺人", text: $artist).labelsHidden()
                    }
                }
                .disabled(working)
                Text("保存前会保留可恢复的原件。").foregroundStyle(.secondary)
            } else {
                metadataFields
            }
            if let editError {
                Text(editError).foregroundStyle(.secondary).textSelection(.enabled)
            }
            if working { ProgressView().controlSize(.small) }
            HStack {
                if let rollback {
                    revealMp3Backup(rollback.originalBackup)
                    Spacer()
                    Button("取消") {
                        self.rollback = nil
                        editError = nil
                    }
                    Button("确认恢复") { Task { await restore(rollback) } }
                } else if history != nil {
                    Spacer()
                    Button("返回") {
                        history = nil
                        editError = nil
                    }
                    .keyboardShortcut(.defaultAction)
                } else if let edit {
                    Spacer()
                    Button("取消") {
                        self.edit = nil
                        editError = nil
                    }
                    Button("保存到源文件") { Task { await save(edit) } }
                        .keyboardShortcut(.defaultAction)
                } else {
                    if let backup { revealMp3Backup(backup) }
                    Spacer()
                    if supportsEditing {
                        Button("编辑历史") { Task { await showHistory() } }
                        Button("编辑") { Task { await beginEditing() } }
                    }
                    Button("关闭") { dismiss() }
                        .keyboardShortcut(.defaultAction)
                }
            }
            .disabled(working)
        }
        .padding(20)
        .frame(width: 420)
        .interactiveDismissDisabled(working)
        .task {
            let reading = await readMetadata()
            if !Task.isCancelled { result = reading }
        }
    }

    @ViewBuilder
    private var metadataFields: some View {
        switch result {
        case .none:
            ProgressView("正在读取…").controlSize(.small)
        case .some(.failure(let error)):
            Text(error.localizedDescription).foregroundStyle(.secondary)
        case .some(.success(let metadata)):
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                if media.kind == .video { field("分辨率（像素）", metadata.resolution) }
                field("时长", metadata.duration.map(videoTimeLabel))
                field("标题", metadata.title)
                field("作者", metadata.author)
            }
        }
    }

    @ViewBuilder
    private func historyList(_ versions: [Mp3MetadataVersion]) -> some View {
        Text("编辑历史").font(.headline)
        if versions.isEmpty {
            if editError == nil { Text("暂无编辑历史").foregroundStyle(.secondary) }
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(versions) { version in
                        VStack(alignment: .leading, spacing: 5) {
                            HStack {
                                Text(version.date.formatted(date: .abbreviated, time: .standard))
                                Text(version.restores == nil ? "保存" : "恢复").foregroundStyle(.secondary)
                                Spacer()
                                Button("恢复此前版本…") { Task { await previewRestore(version) } }
                            }
                            Text("标题  \(value(version.beforeTitle)) → \(value(version.afterTitle))")
                            Text("艺人  \(value(version.beforeArtist)) → \(value(version.afterArtist))")
                        }
                        .textSelection(.enabled)
                    }
                }
            }
            .frame(maxHeight: 300)
            .disabled(working)
        }
    }

    private func rollbackFields(_ plan: Mp3MetadataRollback) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("恢复标题和艺人").font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                GridRow {
                    Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                    Text("当前")
                    Text("恢复为")
                }
                GridRow {
                    Text("标题")
                    Text(value(plan.currentTitle))
                    Text(value(plan.version.beforeTitle))
                }
                GridRow {
                    Text("艺人")
                    Text(value(plan.currentArtist))
                    Text(value(plan.version.beforeArtist))
                }
            }
            Text("恢复前会保留当前完整原件。").foregroundStyle(.secondary)
        }
        .textSelection(.enabled)
    }

    private func revealMp3Backup(_ backup: URL) -> some View {
        Button("查看原件备份") { NSWorkspace.shared.activateFileViewerSelecting([backup]) }
    }

    private func value(_ field: String) -> String {
        field.isEmpty ? "未提供" : field
    }

    private func showHistory() async {
        working = true
        editError = nil
        defer { working = false }
        do {
            history = try await model.mp3MetadataHistory(media)
        } catch {
            history = []
            editError = error.localizedDescription
        }
    }

    private func previewRestore(_ version: Mp3MetadataVersion) async {
        working = true
        editError = nil
        defer { working = false }
        do {
            rollback = try await model.previewMp3MetadataRollback(media, to: version)
        } catch {
            editError = error.localizedDescription
        }
    }

    private func restore(_ plan: Mp3MetadataRollback) async {
        working = true
        editError = nil
        defer { working = false }
        do {
            if let saved = try await model.rollbackMp3Metadata(plan) {
                backup = saved
            }
            rollback = nil
            history = nil
            result = await readMetadata()
        } catch {
            rollback = nil
            editError = error.localizedDescription
        }
    }

    private func beginEditing() async {
        working = true
        editError = nil
        defer { working = false }
        do {
            let edit = try await model.editMp3Metadata(media)
            title = edit.title
            artist = edit.artist
            self.edit = edit
        } catch {
            editError = error.localizedDescription
        }
    }

    private func save(_ edit: Mp3MetadataEdit) async {
        working = true
        editError = nil
        defer { working = false }
        do {
            if let saved = try await model.saveMp3Metadata(edit, title: title, artist: artist) {
                backup = saved
            }
            self.edit = nil
            result = await readMetadata()
        } catch {
            editError = error.localizedDescription
        }
    }

    private func field(_ label: String, _ value: String?) -> some View {
        GridRow(alignment: .firstTextBaseline) {
            Text(label)
                .foregroundStyle(.secondary)
            Text(value ?? "未提供")
                .textSelection(.enabled)
        }
    }

    nonisolated private func readMetadata() async -> Result<MediaMetadata, Error> {
        let url: URL
        do {
            url = try media.readableURL()
            if media.kind == .audio, !FileManager.default.isReadableFile(atPath: url.path) {
                return .failure(FileError.unavailable)
            }
        } catch {
            return .failure(FileError.unavailable)
        }
        do {
            return .success(try await MediaMetadata.read(from: url, kind: media.kind))
        } catch {
            return .failure(MediaMetadata.ReadError.unreadable(media.kind))
        }
    }
}
