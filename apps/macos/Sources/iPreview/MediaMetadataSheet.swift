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
            if edit != nil {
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
                if let backup, edit == nil {
                    Button("查看原件备份") { NSWorkspace.shared.activateFileViewerSelecting([backup]) }
                }
                Spacer()
                if let edit {
                    Button("取消") {
                        self.edit = nil
                        editError = nil
                    }
                    Button("保存到源文件") { Task { await save(edit) } }
                        .keyboardShortcut(.defaultAction)
                } else {
                    if supportsEditing {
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
            if let saved = try await model.saveMp3Metadata(edit, media: media, title: title, artist: artist) {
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
