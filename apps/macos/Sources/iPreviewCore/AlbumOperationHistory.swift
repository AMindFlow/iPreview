import Foundation
import SQLite3

struct AlbumHistoryMember: Equatable, Sendable {
    let id: Int64
    let position: Int64
}

struct AlbumHistoryState: Equatable, Sendable {
    let name: String
    let members: [AlbumHistoryMember]

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.name.utf8.elementsEqual(rhs.name.utf8) && lhs.members == rhs.members
    }
}

struct AlbumHistoryChange: Sendable {
    let albumID: Int64
    let expected: AlbumHistoryState?
    let restored: AlbumHistoryState?
    var dataVersion: Int64?

    var inverse: Self {
        Self(albumID: albumID, expected: restored, restored: expected, dataVersion: dataVersion)
    }
}

extension Catalog {
    func albumHistoryState(_ id: Int64) throws -> AlbumHistoryState? {
        let album = SQLiteValue.integer(id)
        guard let name = try database.select("SELECT name FROM albums WHERE id = ?", [album],
                                             row: { textColumn($0, 0) }).first else { return nil }
        let members = try albumHistoryMembers(id)
        return AlbumHistoryState(name: name, members: members)
    }

    func albumHistoryMembers(_ id: Int64) throws -> [AlbumHistoryMember] {
        try database.select("SELECT media_id, position FROM album_media WHERE album_id = ? ORDER BY position, media_id",
                            [.integer(id)]) { row in
            AlbumHistoryMember(id: sqlite3_column_int64(row, 0), position: sqlite3_column_int64(row, 1))
        }
    }

    func changeAlbum(_ id: Int64, _ change: () throws -> Void) throws {
        let receipt = try database.transaction {
            let before = try albumHistoryState(id)
            try change()
            let after = try albumHistoryState(id)
            return AlbumHistoryChange(albumID: id, expected: after, restored: before, dataVersion: try scanVersion())
        }
        if receipt.expected != receipt.restored { recordHistory(.album(receipt)) }
    }

    func applyAlbumHistory(_ receipt: AlbumHistoryChange) throws -> SourceUndoResult {
        let previous = receipt.expected
        let next = receipt.restored
        let album = SQLiteValue.integer(receipt.albumID)
        let previousPositions = Dictionary(uniqueKeysWithValues: (previous?.members ?? []).map { ($0.id, $0.position) })
        let nextPositions = Dictionary(uniqueKeysWithValues: (next?.members ?? []).map { ($0.id, $0.position) })
        let added = next?.members.first { previousPositions[$0.id] == nil }?.id
        try database.transaction {
            guard let version = receipt.dataVersion, try scanVersion() == version,
                  try albumHistoryState(receipt.albumID) == previous else { throw SourceUndoError.changedAlbum }
            guard let next else {
                try database.execute("DELETE FROM albums WHERE id = ?", [album])
                return
            }
            if let previous {
                if !previous.name.utf8.elementsEqual(next.name.utf8) {
                    try database.execute("UPDATE albums SET name = ? WHERE id = ?", [.text(next.name), album])
                }
            } else {
                try database.execute("INSERT INTO albums (id, name) VALUES (?, ?)", [album, .text(next.name)])
            }
            let removed = (previous?.members ?? []).filter { nextPositions[$0.id] == nil }
            try database.repeated("DELETE FROM album_media WHERE album_id = ? AND media_id = ?",
                                  bindings: removed.map { [album, .integer($0.id)] })
            let changed = next.members.filter { previousPositions[$0.id] != $0.position }
            for member in changed where previousPositions[member.id] == nil {
                guard try !database.select("SELECT 1 FROM media WHERE id = ?", [.integer(member.id)], row: { _ in true }).isEmpty
                else { throw SourceUndoError.changedAlbum }
            }
            try database.repeated("""
                INSERT INTO album_media (album_id, media_id, position) VALUES (?, ?, ?)
                ON CONFLICT(album_id, media_id) DO UPDATE SET position = excluded.position
                """, bindings: changed.map { [album, .integer($0.id), .integer($0.position)] })
        }
        return .album(receipt.albumID, exists: next != nil, addedMediaID: added)
    }
}
