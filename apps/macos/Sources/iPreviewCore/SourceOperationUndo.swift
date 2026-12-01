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
}

enum SourceOperationUndo: Sendable {
    case rename(SourceRenameUndo)
    case trash(SourceTrashUndo)
    case mp3(Mp3SourceUndo)
}

public enum SourceUndoResult: Sendable {
    case media(Int64)
    case directory(sourceID: Int64, from: String, to: String)
}

public enum SourceUndoError: LocalizedError {
    case changed

    public var errorDescription: String? {
        "文件或媒体源与操作完成时的状态不同，无法安全撤销。"
    }
}

public extension Catalog {
    var canUndoSourceOperation: Bool { !sourceUndoStack.isEmpty }

    func undoSourceOperation() throws -> SourceUndoResult? {
        try undoSourceOperationWithRestoredFile().result
    }

    func undoSourceOperationWithRestoredFile() throws -> (
        result: SourceUndoResult?, file: (media: Media, url: URL, stamp: SourceFileStamp)?
    ) {
        guard let operation = sourceUndoStack.last else { return (nil, nil) }
        let result: SourceUndoResult
        var restoredFile: (media: Media, url: URL, stamp: SourceFileStamp)?
        switch operation {
        case .rename(let undo):
            try SourceRename(database: database).undo(undo)
            if let id = undo.mediaID {
                result = .media(id)
            } else {
                result = .directory(sourceID: undo.source.id, from: undo.after, to: undo.before)
            }
        case .trash(let undo):
            let stamp = try undoTrash(undo)
            restoredFile = (undo.target.media, undo.target.url, stamp)
            result = .media(undo.target.id)
        case .mp3(let undo):
            let restored = try undoMp3SourceEdit(undo)
            // An undo creates a verified replacement inode. Only older receipts that match
            // the original pre-edit state of this media can follow that replacement.
            rebaseUndoAfterMp3Write(undo, restored: restored)
            result = .media(undo.media.id)
        }
        sourceUndoStack.removeLast()
        return (result, restoredFile)
    }
}

extension Catalog {
    private func rebaseUndoAfterMp3Write(_ undone: Mp3SourceUndo, restored: Mp3SourceVersion) {
        for index in sourceUndoStack.indices.dropLast() {
            switch sourceUndoStack[index] {
            case .rename(var rename) where rename.source.id == undone.media.source.id && rename.mediaID == undone.media.id
                && rename.source.path.utf8.elementsEqual(undone.media.source.path.utf8):
                let suffix = undone.previous.node.renameIdentitySuffix
                if rename.identity.hasSuffix(suffix) {
                    rename.identity = String(rename.identity.dropLast(suffix.count)) + restored.node.renameIdentitySuffix
                    sourceUndoStack[index] = .rename(rename)
                }
            case .mp3(var edit) where edit.media.source.id == undone.media.source.id && edit.media.id == undone.media.id
                && edit.media.source.path.utf8.elementsEqual(undone.media.source.path.utf8):
                if edit.current == undone.previous {
                    edit.current = restored
                    sourceUndoStack[index] = .mp3(edit)
                }
            default:
                break
            }
        }
    }
}
