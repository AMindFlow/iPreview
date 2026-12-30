import Foundation

extension Catalog {
    public func editMp3Metadata(_ media: Media) throws -> Mp3MetadataEdit {
        try requireIndexedMp3(media)
        return try Mp3MetadataEdit(media: media)
    }

    public func saveMp3Metadata(_ edit: Mp3MetadataEdit, title: String, artist: String) throws -> URL? {
        try requireIndexedMp3(edit.media)
        let written = try edit.save(title: title, artist: artist, in: directory) { replace in
            try database.transaction {
                try requireIndexedMp3(edit.media)
                try replace()
            }
        }
        if let written { recordHistory(.mp3(written.undo)) }
        return written?.backup
    }

    public func mp3MetadataHistory(_ media: Media) throws -> [Mp3MetadataVersion] {
        try requireIndexedMp3(media)
        let versions = try Mp3MetadataHistory.versions(in: directory, media: media)
        guard !versions.isEmpty else { return [] }
        let payload = try Mp3MetadataEdit.historyPayload(for: media)
        let matching = versions.filter { $0.audioPayloadSHA256 == payload }
        guard !matching.isEmpty else { throw Mp3EditError.differentAudio }
        return matching
    }

    public func previewMp3MetadataRollback(_ media: Media, to version: Mp3MetadataVersion) throws -> Mp3MetadataRollback {
        let edit = try editMp3Metadata(media)
        let history = try Mp3MetadataHistory.versions(in: directory, media: media)
        guard history.contains(version) else { throw Mp3EditError.changedHistory }
        try edit.validateOriginal(for: version, in: directory)
        return Mp3MetadataRollback(version: version,
                                   originalBackup: Mp3MetadataHistory.bundle(in: directory, media: media, version: version),
                                   edit: edit, history: history)
    }

    public func rollbackMp3Metadata(_ plan: Mp3MetadataRollback) throws -> URL? {
        let written = try writeMp3Rollback(plan)
        if let written { recordHistory(.mp3(written.undo)) }
        return written?.backup
    }

    func undoMp3SourceEdit(_ undo: Mp3SourceUndo) throws -> Mp3SourceWrite {
        let plan = try previewMp3MetadataRollback(undo.media, to: undo.version)
        guard plan.edit.sourceVersion == undo.current else { throw SourceUndoError.changed }
        guard let written = try writeMp3Rollback(plan) else { throw SourceUndoError.changed }
        return written
    }

    private func writeMp3Rollback(_ plan: Mp3MetadataRollback) throws -> Mp3SourceWrite? {
        let edit = plan.edit
        let version = plan.version
        try requireIndexedMp3(edit.media)
        try validateMp3Rollback(plan)
        return try edit.save(title: version.beforeTitle, artist: version.beforeArtist, restores: version.id,
                             in: directory) { replace in
            try database.transaction {
                try requireIndexedMp3(edit.media)
                try validateMp3Rollback(plan)
                try replace()
            }
        }
    }

    private func validateMp3Rollback(_ plan: Mp3MetadataRollback) throws {
        let history = try Mp3MetadataHistory.versions(in: directory, media: plan.edit.media)
        guard history == plan.history else { throw Mp3EditError.changedHistory }
        try plan.edit.validateOriginal(for: plan.version, in: directory)
    }

    private func requireIndexedMp3(_ media: Media) throws {
        guard Mp3MetadataEdit.supports(media) else { throw Mp3EditError.unavailable }
        try requireWritableMedia(media)
    }

    func requireWritableMedia(_ media: Media) throws {
        guard try !database.select("""
            SELECT 1 FROM media
            JOIN sources ON sources.id = media.source_id
            WHERE media.id = ? AND media.source_id = ? AND media.relative_path COLLATE BINARY = ?
              AND sources.path COLLATE BINARY = ? AND media.kind = ?
              AND media.available = 1 AND sources.available = 1
            """, [.integer(media.id), .integer(media.source.id), .text(media.relativePath), .text(media.source.path),
                  .text(media.kind.rawValue)],
            row: { _ in true }).isEmpty else { throw FileError.unavailable }
        let rename = SourceRename(database: database)
        try rename.blockScan(sourceID: media.source.id)
        if try rename.hasOtherSource(containing: media.readableURL(), sourceID: media.source.id) {
            throw Mp3EditError.overlappingSources
        }
    }
}
