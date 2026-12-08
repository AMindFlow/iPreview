import Darwin
import Foundation

struct SourceFileNode: Equatable, Sendable {
    let device: dev_t
    let inode: ino_t
    let birthSeconds: Int
    let birthNanoseconds: Int

    init(_ value: stat) {
        device = value.st_dev
        inode = value.st_ino
        birthSeconds = value.st_birthtimespec.tv_sec
        birthNanoseconds = value.st_birthtimespec.tv_nsec
    }

    var renameIdentitySuffix: String { ":\(inode):\(birthSeconds):\(birthNanoseconds)" }
}

struct Mp3SourceVersion: Equatable, Sendable {
    let node: SourceFileNode
    let sha256: String
}

struct Mp3SourceUndo: Sendable {
    let media: Media
    let version: Mp3MetadataVersion
    let previous: Mp3SourceVersion
    var current: Mp3SourceVersion
}

struct Mp3SourceWrite: Sendable {
    let backup: URL
    let undo: Mp3SourceUndo
    let stamp: SourceFileStamp
}

enum SourceOperationUndo: Sendable {
    case album(AlbumHistoryChange)
    case rename(SourceRenameUndo)
    case trash(SourceTrashUndo)
    case restore(SourceTrashRedo)
    case mp3(Mp3SourceUndo)
}

struct WorkspaceOperationHistory: Sendable {
    var undo: [SourceOperationUndo] = []
    var redo: [SourceOperationUndo] = []
}

public struct SuspendedWorkspaceHistory: Sendable {
    fileprivate let operations: WorkspaceOperationHistory
    fileprivate let stamp: WorkspaceHistoryStamp?
    fileprivate let dataVersion: Int64?
}

private struct WorkspaceHistoryStamp: Equatable, Sendable {
    let catalog: SourceFileStamp
    let wal: SourceFileStamp
}

public enum HistoryDirection: Sendable {
    case undo, redo
}

public enum SourceUndoResult: Sendable {
    case media(Int64)
    case directory(sourceID: Int64, from: String, to: String)
    case album(Int64, exists: Bool, addedMediaID: Int64?)
}

public enum SourceUndoError: LocalizedError {
    case changed, changedAlbum

    public var errorDescription: String? {
        switch self {
        case .changed: "文件或媒体源与操作完成时的状态不同。"
        case .changedAlbum: "合集或其成员与操作完成时的状态不同。"
        }
    }
}

public extension Catalog {
    var canUndoSourceOperation: Bool { !operationHistory.undo.isEmpty }
    var canRedoSourceOperation: Bool { !operationHistory.redo.isEmpty }

    func undoSourceOperation() throws -> SourceUndoResult? {
        try replayHistory(.undo).result
    }

    func replayHistory(_ direction: HistoryDirection) throws -> (
        result: SourceUndoResult?, file: (media: Media, url: URL, stamp: SourceFileStamp)?
    ) {
        let entry = direction == .undo ? operationHistory.undo.last : operationHistory.redo.last
        guard let entry else { return (nil, nil) }
        let result: SourceUndoResult
        let inverse: SourceOperationUndo
        var changedFile: (media: Media, url: URL, stamp: SourceFileStamp)?
        var replacement: Mp3SourceWrite?
        switch entry {
        case .album(let receipt):
            result = try applyAlbumHistory(receipt)
            inverse = .album(receipt.inverse)
        case .rename(let receipt):
            let reversed = try SourceRename(database: database).undo(receipt)
            inverse = .rename(reversed)
            if let id = receipt.mediaID {
                result = .media(id)
            } else {
                result = .directory(sourceID: receipt.source.id, from: receipt.after, to: receipt.before)
            }
        case .trash(let receipt):
            let stamp = try undoTrash(receipt)
            inverse = .restore(SourceTrashRedo(target: receipt.target, stamp: stamp))
            changedFile = (receipt.target.media, receipt.target.url, stamp)
            result = .media(receipt.target.id)
        case .restore(let receipt):
            let reversed = try redoTrash(receipt)
            inverse = .trash(reversed)
            changedFile = (receipt.target.media, receipt.target.url, .missing)
            result = .media(receipt.target.id)
        case .mp3(let receipt):
            let reversed = try undoMp3SourceEdit(receipt)
            inverse = .mp3(reversed.undo)
            replacement = reversed
            result = .media(receipt.media.id)
        }

        if direction == .undo {
            operationHistory.undo.removeLast()
        } else {
            operationHistory.redo.removeLast()
        }
        if case .mp3(let receipt) = entry, let replacement {
            rebaseHistoryAfterMetadata(receipt, replacement: replacement)
        }
        if direction == .undo {
            operationHistory.redo.append(inverse)
        } else {
            operationHistory.undo.append(inverse)
        }
        return (result, changedFile)
    }

    func suspendHistory() -> SuspendedWorkspaceHistory {
        let stamp: WorkspaceHistoryStamp?
        do {
            try database.checkpointWAL()
            stamp = historyStamp()
        } catch {
            // A blocked checkpoint cannot establish a stable database version for album receipts.
            stamp = nil
        }
        return SuspendedWorkspaceHistory(operations: operationHistory, stamp: stamp, dataVersion: try? scanVersion())
    }

    func resumeHistory(_ suspended: SuspendedWorkspaceHistory) {
        let currentVersion = try? scanVersion()
        let newVersion = suspended.stamp != nil && suspended.stamp == historyStamp() ? currentVersion : nil
        func rebind(_ entry: SourceOperationUndo) -> SourceOperationUndo {
            guard case .album(var receipt) = entry else { return entry }
            receipt.dataVersion = suspended.dataVersion != nil && receipt.dataVersion == suspended.dataVersion ? newVersion : nil
            return .album(receipt)
        }
        operationHistory = WorkspaceOperationHistory(undo: suspended.operations.undo.map(rebind),
                                                     redo: suspended.operations.redo.map(rebind))
    }
}

extension Catalog {
    func recordHistory(_ action: SourceOperationUndo) {
        operationHistory.undo.append(action)
        operationHistory.redo.removeAll()
    }

    private func historyStamp() -> WorkspaceHistoryStamp? {
        let file = Self.catalogFile(in: directory).path
        guard let catalog = SourceFileStamp(at: file), case .file = catalog,
              let wal = SourceFileStamp(at: file + "-wal") else { return nil }
        // Closing or reopening SQLite may remove or recreate an empty WAL.
        if case .file(_, _, 0, _, _, _, _) = wal {
            return WorkspaceHistoryStamp(catalog: catalog, wal: .missing)
        }
        return WorkspaceHistoryStamp(catalog: catalog, wal: wal)
    }

    private func rebaseHistoryAfterMetadata(_ previous: Mp3SourceUndo, replacement: Mp3SourceWrite) {
        let restored = replacement.undo.current
        // Only receipts tied to the logical version just recreated may follow its new inode.
        func matches(_ media: Media) -> Bool {
            media.source.id == previous.media.source.id && media.id == previous.media.id
                && media.source.path.utf8.elementsEqual(previous.media.source.path.utf8)
        }
        func rebase(_ entry: SourceOperationUndo) -> SourceOperationUndo {
            switch entry {
            case .rename(var rename) where rename.mediaID == previous.media.id && rename.source.id == previous.media.source.id
                && rename.source.path.utf8.elementsEqual(previous.media.source.path.utf8):
                let suffix = previous.previous.node.renameIdentitySuffix
                if rename.identity.hasSuffix(suffix) {
                    rename.identity = String(rename.identity.dropLast(suffix.count)) + restored.node.renameIdentitySuffix
                    return .rename(rename)
                }
            case .mp3(var edit) where matches(edit.media):
                if edit.current == previous.previous {
                    edit.current = restored
                    return .mp3(edit)
                }
            case .restore(var redo) where matches(redo.target.media):
                redo.rebase(from: previous.previous.node, to: restored.node, stamp: replacement.stamp)
                return .restore(redo)
            default:
                break
            }
            return entry
        }
        operationHistory.undo = operationHistory.undo.map(rebase)
        operationHistory.redo = operationHistory.redo.map(rebase)
    }
}
