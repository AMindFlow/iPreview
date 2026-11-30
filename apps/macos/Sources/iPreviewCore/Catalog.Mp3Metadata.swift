import Foundation

extension Catalog {
    public func editMp3Metadata(_ media: Media) throws -> Mp3MetadataEdit {
        try requireIndexedMp3(media)
        return try Mp3MetadataEdit(media: media)
    }

    public func saveMp3Metadata(_ edit: Mp3MetadataEdit, title: String, artist: String, in directory: URL) throws -> URL? {
        try requireIndexedMp3(edit.media)
        return try edit.save(title: title, artist: artist, in: directory) { replace in
            try database.transaction {
                try requireIndexedMp3(edit.media)
                try replace()
            }
        }
    }

    private func requireIndexedMp3(_ media: Media) throws {
        guard try !database.select("""
            SELECT 1 FROM media
            JOIN sources ON sources.id = media.source_id
            WHERE media.id = ? AND media.source_id = ? AND media.relative_path COLLATE BINARY = ?
              AND sources.path COLLATE BINARY = ? AND media.kind = 'audio'
              AND media.available = 1 AND sources.available = 1
            """, [.integer(media.id), .integer(media.source.id), .text(media.relativePath), .text(media.source.path)],
            row: { _ in true }).isEmpty else { throw FileError.unavailable }
        let rename = SourceRename(database: database)
        try rename.blockScan(sourceID: media.source.id)
        if try rename.hasOtherSource(containing: media.readableURL(), sourceID: media.source.id) {
            throw Mp3EditError.overlappingSources
        }
    }
}
