import AppKit
import SwiftUI
import iPreviewCore

struct MediaMetadataSheet: View {
    let media: Media
    let model: LibraryModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @State private var result: Result<MediaMetadata, Error>?
    @State private var edit: Mp3MetadataEdit?
    @State private var title = ""
    @State private var artist = ""
    @State private var working = false
    @State private var editError: String?
    @State private var latestHistory: Mp3MetadataVersion?
    @State private var history: [Mp3MetadataVersion]?
    @State private var rollback: Mp3MetadataRollback?

    private var supportsEditing: Bool {
        guard case .success = result else { return false }
        return Mp3MetadataEdit.supports(media)
    }

    private var panelTitle: String {
        if rollback != nil { return "恢复标题和艺人" }
        if history != nil { return "历史" }
        return "媒体元信息"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(panelTitle)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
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
                    revealMp3Backup(rollback.version)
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
                        Task { await loadHistoryAvailability() }
                    }
                    .keyboardShortcut(.defaultAction)
                    .help("返回（↩）")
                } else if let edit {
                    Spacer()
                    Button("取消") {
                        self.edit = nil
                        editError = nil
                    }
                    Button("保存到源文件") { Task { await save(edit) } }
                        .keyboardShortcut(.defaultAction)
                        .help("保存到源文件（↩）")
                } else {
                    if let latestHistory, supportsEditing {
                        revealMp3Backup(latestHistory)
                        Button("历史") { Task { await showHistory() } }
                    }
                    Spacer()
                    if supportsEditing {
                        Button("编辑") { Task { await beginEditing() } }
                    }
                    Button("关闭") { dismiss() }
                        .keyboardShortcut(.defaultAction)
                        .help("关闭（↩）")
                }
            }
            .disabled(working)
        }
        .padding(20)
        .frame(width: 420)
        .interactiveDismissDisabled(working)
        .task(id: media.id) { await reloadPanel() }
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
                if let artist = metadata.artist { field("艺人", artist.isEmpty ? nil : artist) }
            }
        }
    }

    @ViewBuilder
    private func historyList(_ versions: [Mp3MetadataVersion]) -> some View {
        if versions.isEmpty {
            if editError == nil { Text("暂无历史").foregroundStyle(.secondary) }
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(versions) { version in
                        if version.id != versions.first?.id { Divider() }
                        VStack(alignment: .leading, spacing: 5) {
                            HStack {
                                Text(version.date.formatted(date: .abbreviated, time: .standard))
                                Text(version.restores == nil ? "保存" : "恢复").foregroundStyle(.secondary)
                                Spacer()
                                Button("恢复此前版本…") { Task { await previewRestore(version) } }
                            }
                            historyRow("标题", before: version.beforeTitle, after: version.afterTitle)
                            historyRow("艺人", before: version.beforeArtist, after: version.afterArtist)
                        }
                        .textSelection(.enabled)
                    }
                }
            }
            .frame(maxHeight: 300)
            .disabled(working)
        }
    }

    private func historyRow(_ field: String, before: String, after: String) -> some View {
        let values = historyValues(before: before, after: after)
        return Text("\(field)  \(values.old) → \(values.new)")
            .accessibilityLabel("\(field)，原值 \(historyValue(before))，新值 \(historyValue(after))")
    }

    private func rollbackFields(_ plan: Mp3MetadataRollback) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                GridRow {
                    Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                        .accessibilityHidden(true)
                    Text("当前")
                    Text("恢复为")
                }
                rollbackRow("标题", current: plan.currentTitle, restored: plan.version.beforeTitle)
                rollbackRow("艺人", current: plan.currentArtist, restored: plan.version.beforeArtist)
            }
            Text("恢复前会保留当前完整原件。").foregroundStyle(.secondary)
        }
        .textSelection(.enabled)
    }

    private func rollbackRow(_ field: String, current: String, restored: String) -> some View {
        let values = historyValues(before: current, after: restored)
        return GridRow {
            Text(field)
            values.old.accessibilityLabel("当前\(field) \(historyValue(current))")
            values.new.accessibilityLabel("\(field)恢复为 \(historyValue(restored))")
        }
    }

    private func historyValues(before: String, after: String) -> (old: Text, new: Text) {
        let old = Text(historyValue(before))
        let new = Text(historyValue(after))
        guard !before.utf8.elementsEqual(after.utf8) else { return (old, new) }
        guard colorSchemeContrast == .standard else { return (old.strikethrough(), new) }

        let removed = colorScheme == .dark
            ? Color(red: 252/255, green: 165/255, blue: 165/255)
            : Color(red: 180/255, green: 35/255, blue: 24/255)
        let added = colorScheme == .dark
            ? Color(red: 134/255, green: 239/255, blue: 172/255)
            : Color(red: 17/255, green: 99/255, blue: 41/255)
        return (old.foregroundColor(removed).strikethrough(), new.foregroundColor(added))
    }

    private func historyValue(_ value: String) -> String {
        value.isEmpty ? "未提供" : value
    }

    private func revealMp3Backup(_ version: Mp3MetadataVersion) -> some View {
        Button("查看原件备份") {
            Task {
                working = true
                defer { working = false }
                editError = nil
                do {
                    let folder = try await model.mp3HistoryBackup(media, version: version)
                    NSWorkspace.shared.activateFileViewerSelecting([folder])
                } catch {
                    editError = error.localizedDescription
                    if rollback == nil { await loadHistoryAvailability() }
                }
            }
        }
    }

    private func reloadPanel() async {
        latestHistory = nil
        let reading = await readMetadata()
        guard !Task.isCancelled else { return }
        result = reading
        await loadHistoryAvailability()
    }

    private func loadHistoryAvailability() async {
        latestHistory = nil
        guard supportsEditing else { return }
        let available = try? await model.latestUsableMp3HistoryVersion(media)
        if !Task.isCancelled { latestHistory = available }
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
            _ = try await model.rollbackMp3Metadata(plan)
            rollback = nil
            history = nil
            await reloadPanel()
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
            _ = try await model.saveMp3Metadata(edit, title: title, artist: artist)
            self.edit = nil
            await reloadPanel()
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
        let item = media
        let fields = await Task.detached { try? Mp3MetadataEdit.readContainerFields(item) }.value
        do {
            let metadata = try await MediaMetadata.read(from: url, kind: media.kind)
            return .success(fields.map { metadata.applying(title: $0.title, artist: $0.artist) } ?? metadata)
        } catch {
            if let fields {
                return .success(MediaMetadata(resolution: nil, duration: nil, title: nil, author: nil)
                    .applying(title: fields.title, artist: fields.artist))
            }
            return .failure(MediaMetadata.ReadError.unreadable(media.kind))
        }
    }
}
