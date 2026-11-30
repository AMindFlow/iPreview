import Darwin
import Foundation
import SQLite3

public struct SourceMediaTrashTarget: Identifiable, Sendable {
    public let media: Media
    public let url: URL
    fileprivate let identity: TrashFileIdentity

    public var id: Int64 { media.id }
}

public extension Catalog {
    func prepareMediaTrash(_ media: Media) throws -> SourceMediaTrashTarget {
        try database.transaction(write: false) { try checkedTrashTarget(media) }
    }

    @discardableResult
    func trashMedia(_ target: SourceMediaTrashTarget) throws -> URL {
        var movedTo: NSURL?
        do {
            return try database.transaction {
                let current = try checkedTrashTarget(target.media)
                guard current.identity == target.identity else { throw MediaTrashError.changed }
                try FileManager.default.trashItem(at: current.url, resultingItemURL: &movedTo)
                guard let result = movedTo as URL?, try TrashFileIdentity(at: result) == target.identity else {
                    throw MediaTrashError.uncertain(target.url, movedTo as URL?)
                }
                try database.execute("UPDATE media SET available = 0 WHERE id = ?", [.integer(target.id)])
                return result
            }
        } catch {
            if let movedTo { throw MediaTrashError.uncertain(target.url, movedTo as URL) }
            throw error
        }
    }

    private func checkedTrashTarget(_ media: Media) throws -> SourceMediaTrashTarget {
        let rename = SourceRename(database: database)
        try rename.blockScan(sourceID: media.source.id)
        let matches = try database.select("""
            SELECT 1 FROM media JOIN sources ON sources.id = media.source_id
            WHERE media.id = ? AND media.source_id = ? AND media.relative_path = ? AND sources.path = ?
            AND media.available = 1 AND sources.available = 1
            """, [.integer(media.id), .integer(media.source.id), .text(media.relativePath), .text(media.source.path)]) { _ in true }
        guard matches.first == true else { throw MediaTrashError.changed }

        let url = try media.readableURL()
        do {
            try rename.checkOverlaps(source: media.source, paths: [media.relativePath], isDirectory: false)
            guard try url.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal == true else {
                throw MediaTrashError.unsupportedVolume
            }
            return SourceMediaTrashTarget(media: media, url: url, identity: try TrashFileIdentity(at: url))
        } catch SourceRenameError.overlappingSources {
            throw MediaTrashError.overlappingSources
        }
    }
}

private struct TrashFileIdentity: Equatable, Sendable {
    let device: dev_t
    let inode: ino_t
    let birthSeconds: time_t
    let birthNanoseconds: Int

    init(at url: URL) throws {
        var value = stat()
        // Check a known item directly. Listing the Trash directory requires broader macOS access.
        guard lstat(url.path, &value) == 0,
              value.st_mode & UInt16(S_IFMT) == UInt16(S_IFREG),
              value.st_flags & UInt32(UF_HIDDEN) == 0 else { throw MediaTrashError.changed }
        guard value.st_ino != 0, value.st_birthtimespec.tv_sec != 0 else { throw MediaTrashError.unsupportedVolume }
        device = value.st_dev
        inode = value.st_ino
        birthSeconds = value.st_birthtimespec.tv_sec
        birthNanoseconds = value.st_birthtimespec.tv_nsec
    }
}

private enum MediaTrashError: LocalizedError {
    case changed, overlappingSources, unsupportedVolume
    case uncertain(URL, URL?)

    var errorDescription: String? {
        switch self {
        case .changed: "所选文件已变化，请核对当前位置后重试。"
        case .overlappingSources: "所选文件也属于另一个已登记来源。"
        case .unsupportedVolume: "此磁盘无法安全核对回收文件的身份。"
        case .uncertain(let original, let destination):
            "未能完成回收结果核对。请检查废纸篓中的「\(destination?.lastPathComponent ?? original.lastPathComponent)」及原路径「\(original.path)」，恢复需要保留的文件后重新扫描。"
        }
    }
}
