import Darwin
import Foundation
import SQLite3

public struct SourceMediaTrashTarget: Identifiable, Sendable {
    public let media: Media
    public let url: URL
    fileprivate let identity: SourceFileNode
    fileprivate let parent: SourceFileNode
    fileprivate let stamp: SourceFileStamp

    public var id: Int64 { media.id }
}

public enum SourceFileStamp: Equatable, Sendable {
    case missing
    case file(device: dev_t, inode: ino_t, size: off_t, modifiedSeconds: Int, modifiedNanoseconds: Int,
              changedSeconds: Int, changedNanoseconds: Int)

    public init?(at path: String) {
        var status = stat()
        guard lstat(path, &status) == 0 else {
            if errno == ENOENT { self = .missing; return }
            return nil
        }
        guard status.st_mode & UInt16(S_IFMT) == UInt16(S_IFREG) else { return nil }
        self.init(status)
    }

    init(_ status: stat) {
        self = .file(device: status.st_dev, inode: status.st_ino, size: status.st_size,
                     modifiedSeconds: status.st_mtimespec.tv_sec, modifiedNanoseconds: status.st_mtimespec.tv_nsec,
                     changedSeconds: status.st_ctimespec.tv_sec, changedNanoseconds: status.st_ctimespec.tv_nsec)
    }

    fileprivate func matchesRestoredContent(_ other: SourceFileStamp) -> Bool {
        guard case let .file(device, inode, size, seconds, nanos, _, _) = self,
              case let .file(otherDevice, otherInode, otherSize, otherSeconds, otherNanos, _, _) = other else { return false }
        // A verified rename can change ctime without changing a file's contents.
        return device == otherDevice && inode == otherInode && size == otherSize && seconds == otherSeconds && nanos == otherNanos
    }
}

struct SourceTrashUndo: Sendable {
    let target: SourceMediaTrashTarget
    let trash: URL
}

struct SourceTrashRedo: Sendable {
    var target: SourceMediaTrashTarget
    var stamp: SourceFileStamp

    mutating func rebase(from node: SourceFileNode, to replacement: SourceFileNode, stamp: SourceFileStamp) {
        guard target.identity == node else { return }
        target = SourceMediaTrashTarget(media: target.media, url: target.url, identity: replacement,
                                        parent: target.parent, stamp: stamp)
        self.stamp = stamp
    }
}

public extension Catalog {
    func prepareMediaTrash(_ media: Media) throws -> SourceMediaTrashTarget {
        try database.transaction(write: false) { try checkedTrashTarget(media) }
    }

    @discardableResult
    func trashMedia(_ target: SourceMediaTrashTarget) throws -> URL {
        let receipt = try moveToTrash(target)
        recordHistory(.trash(receipt))
        return receipt.trash
    }
}

extension Catalog {
    func redoTrash(_ redo: SourceTrashRedo) throws -> SourceTrashUndo {
        try moveToTrash(redo.target, requiring: redo.stamp)
    }

    private func moveToTrash(_ target: SourceMediaTrashTarget, requiring stamp: SourceFileStamp? = nil) throws -> SourceTrashUndo {
        var movedTo: NSURL?
        do {
            let trashed = try database.transaction {
                let current = try checkedTrashTarget(target.media)
                guard current.identity == target.identity, current.parent == target.parent else { throw MediaTrashError.changed }
                if let stamp, !current.stamp.matchesRestoredContent(stamp) { throw SourceUndoError.changed }
                try FileManager.default.trashItem(at: current.url, resultingItemURL: &movedTo)
                guard let result = movedTo as URL?, try trashNode(at: result) == target.identity else {
                    throw MediaTrashError.uncertain(target.url, movedTo as URL?)
                }
                try database.execute("UPDATE media SET available = 0 WHERE id = ?", [.integer(target.id)])
                return result
            }
            return SourceTrashUndo(target: target, trash: trashed)
        } catch {
            if let movedTo { throw MediaTrashError.uncertain(target.url, movedTo as URL) }
            throw error
        }
    }

    private func checkedTrashTarget(_ media: Media) throws -> SourceMediaTrashTarget {
        try requireTrashIndex(media)
        let url = try media.readableURL()
        guard try url.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal == true else {
            throw MediaTrashError.unsupportedVolume
        }
        let parent = try SourceRename.openSourceParent(of: media)
        defer { close(parent) }
        let status = try regularFileStatus(in: parent, name: media.name)
        return SourceMediaTrashTarget(media: media, url: url, identity: SourceFileNode(status),
                                      parent: try directoryNode(parent), stamp: SourceFileStamp(status))
    }

    private func requireTrashSource(_ media: Media) throws {
        let rename = SourceRename(database: database)
        try rename.blockScan(sourceID: media.source.id)
        let matches = try database.select("SELECT 1 FROM sources WHERE id = ? AND path = ? AND available = 1",
                                          [.integer(media.source.id), .text(media.source.path)]) { _ in true }
        guard matches.first == true else { throw MediaTrashError.changed }
        do {
            try rename.checkOverlaps(source: media.source, paths: [media.relativePath], isDirectory: false)
        } catch SourceRenameError.overlappingSources {
            throw MediaTrashError.overlappingSources
        }
    }

    private func requireTrashIndex(_ media: Media) throws {
        try requireTrashSource(media)
        let matches = try database.select("""
            SELECT 1 FROM media WHERE id = ? AND source_id = ? AND relative_path = ? AND available = 1
            """, [.integer(media.id), .integer(media.source.id), .text(media.relativePath)]) { _ in true }
        guard matches.first == true else { throw MediaTrashError.changed }
    }

    private func canReuseTrashIndex(_ media: Media) throws -> Bool {
        try requireTrashSource(media)
        // SQLite reserves the exact spelling. The exclusive filesystem move checks volume-specific aliases.
        let rows = try database.select("""
            SELECT id, source_id, relative_path, kind FROM media
            WHERE id = ? OR (source_id = ? AND relative_path COLLATE BINARY = ?)
            """, [.integer(media.id), .integer(media.source.id), .text(media.relativePath)]) { row in
            (id: sqlite3_column_int64(row, 0), sourceID: sqlite3_column_int64(row, 1), path: textColumn(row, 2), kind: textColumn(row, 3))
        }
        guard !rows.contains(where: { $0.id != media.id }) else {
            throw SourceRenameError.indexedCollision
        }
        guard let previous = rows.first(where: { $0.id == media.id }) else { return false }
        guard previous.sourceID == media.source.id, previous.path.utf8.elementsEqual(media.relativePath.utf8),
              previous.kind == media.kind.rawValue else { throw SourceUndoError.changed }
        return true
    }

}

extension Catalog {
    func undoTrash(_ undo: SourceTrashUndo) throws -> SourceFileStamp {
        let target = undo.target
        let parent = try SourceRename.openSourceParent(of: target.media)
        defer { close(parent) }
        var restored: SourceFileNode?
        var moved = false
        do {
            return try database.transaction {
                let reusesIndex = try canReuseTrashIndex(target.media)
                guard try directoryNode(parent) == target.parent else { throw SourceUndoError.changed }
                guard try trashNode(at: undo.trash) == target.identity else { throw MediaTrashError.changedTrash }
                let current = try SourceRename.openSourceParent(of: target.media)
                defer { close(current) }
                guard try directoryNode(current) == target.parent else { throw SourceUndoError.changed }

                try moveWithoutReplacing(from: AT_FDCWD, name: undo.trash.path, to: parent, name: target.media.name)
                moved = true
                let status = try regularFileStatus(in: parent, name: target.media.name)
                restored = SourceFileNode(status)
                guard restored == target.identity,
                      try trashNode(at: target.url) == target.identity else { throw MediaTrashError.changedTrash }
                guard fsync(parent) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                if reusesIndex {
                    try database.execute("UPDATE media SET available = 1 WHERE id = ?", [.integer(target.id)])
                } else {
                    try database.execute("INSERT INTO media (id, source_id, relative_path, kind) VALUES (?, ?, ?, ?)",
                                         [.integer(target.id), .integer(target.media.source.id),
                                          .text(target.media.relativePath), .text(target.media.kind.rawValue)])
                }
                return SourceFileStamp(status)
            }
        } catch {
            if moved {
                do {
                    guard let restored, try fileNode(in: parent, name: target.media.name) == restored else {
                        throw MediaTrashError.changedTrash
                    }
                    try moveWithoutReplacing(from: parent, name: target.media.name, to: AT_FDCWD, name: undo.trash.path)
                } catch {
                    throw MediaTrashError.uncertain(target.url, undo.trash)
                }
            }
            throw error
        }
    }
}

private func directoryNode(_ descriptor: Int32) throws -> SourceFileNode {
    var value = stat()
    guard fstat(descriptor, &value) == 0, value.st_ino != 0, value.st_birthtimespec.tv_sec != 0 else {
        throw MediaTrashError.unsupportedVolume
    }
    return SourceFileNode(value)
}

private func fileNode(in parent: Int32, name: String) throws -> SourceFileNode {
    SourceFileNode(try regularFileStatus(in: parent, name: name))
}

private func regularFileStatus(in parent: Int32, name: String) throws -> stat {
    var value = stat()
    // Inspect the known item, without listing the Trash directory.
    guard fstatat(parent, name, &value, AT_SYMLINK_NOFOLLOW) == 0,
          value.st_mode & UInt16(S_IFMT) == UInt16(S_IFREG),
          value.st_flags & UInt32(UF_HIDDEN) == 0 else { throw MediaTrashError.changedTrash }
    guard value.st_ino != 0, value.st_birthtimespec.tv_sec != 0 else { throw MediaTrashError.unsupportedVolume }
    return value
}

private func trashNode(at url: URL) throws -> SourceFileNode {
    try fileNode(in: AT_FDCWD, name: url.path)
}

private func moveWithoutReplacing(from source: Int32, name item: String, to destination: Int32, name target: String) throws {
    guard renameatx_np(source, item, destination, target, UInt32(RENAME_EXCL | RENAME_NOFOLLOW_ANY)) == 0 else {
        if errno == EEXIST { throw SourceRenameError.diskCollision }
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
}

private enum MediaTrashError: LocalizedError {
    case changed, changedTrash, overlappingSources, unsupportedVolume
    case uncertain(URL, URL?)

    var errorDescription: String? {
        switch self {
        case .changed: "所选文件已变化，请核对当前位置后重试。"
        case .changedTrash: "废纸篓中的原项目已移走、更名或无法核对。"
        case .overlappingSources: "所选文件也属于另一个已登记来源。"
        case .unsupportedVolume: "此磁盘无法安全核对回收文件的身份。"
        case .uncertain(let original, let destination):
            "未能完成回收结果核对。请检查废纸篓中的「\(destination?.lastPathComponent ?? original.lastPathComponent)」及原路径「\(original.path)」，恢复需要保留的文件后重新扫描。"
        }
    }
}
