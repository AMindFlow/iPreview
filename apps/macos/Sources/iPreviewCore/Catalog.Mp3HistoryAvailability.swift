import Foundation

extension Catalog {
    public func latestUsableMp3HistoryVersion(_ media: Media) throws -> Mp3MetadataVersion? {
        for version in try mp3MetadataHistory(media) {
            if (try? validatedMp3HistoryBackup(media, version: version)) != nil { return version }
        }
        return nil
    }

    public func mp3HistoryBackup(_ media: Media, version: Mp3MetadataVersion) throws -> URL {
        guard try mp3MetadataHistory(media).contains(version) else { throw Mp3EditError.changedHistory }
        return try validatedMp3HistoryBackup(media, version: version)
    }

    private func validatedMp3HistoryBackup(_ media: Media, version: Mp3MetadataVersion) throws -> URL {
        try Mp3MetadataEdit.validatedHistoryBackup(for: version, media: media, payload: version.audioPayloadSHA256,
                                                  in: directory)
    }
}
