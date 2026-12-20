import Foundation
import SQLite3

enum VideoWorkIndex {
    static func read(from database: Database, media: inout [Media]) throws -> [IndexedVideoWork] {
        let works = try database.select("SELECT video_id, structure FROM video_works ORDER BY video_id") {
            (id: sqlite3_column_int64($0, 0), structure: VideoWork.Structure(rawValue: textColumn($0, 1))!)
        }
        guard !works.isEmpty else { return [] }
        let byVideoID = Dictionary(uniqueKeysWithValues: works.map { ($0.id, $0.structure) })
        let roots = Set(media.compactMap { item -> SourceAlbumKey? in
            guard let structure = byVideoID[item.id] else { return nil }
            return SourceAlbumKey(sourceID: item.source.id,
                                  relativePath: IndexedVideoWork.albumPath(for: item.relativePath, structure: structure))
        })
        for index in media.indices {
            let item = media[index]
            let key = SourceAlbumKey(sourceID: item.source.id, relativePath: item.relativePath)
            media[index].workAlbumPath = key.containingWork(in: roots)?.relativePath
        }

        let mediaByID = Dictionary(uniqueKeysWithValues: media.map { ($0.id, $0) })
        let images = try database.select("""
            SELECT video_id, media_id, role, set_position
            FROM video_work_images ORDER BY set_position, position
            """) {
            (videoID: sqlite3_column_int64($0, 0), media: mediaByID[sqlite3_column_int64($0, 1)]!,
             role: VideoWorkImageRole(rawValue: textColumn($0, 2))!, set: sqlite3_column_int64($0, 3))
        }
        let byVideo = Dictionary(grouping: images, by: \.videoID)
        return works.map { work in
            let video = mediaByID[work.id]!
            let root = IndexedVideoWork.albumPath(for: video.relativePath, structure: work.structure)
            let entries = byVideo[work.id, default: []]
            let samples = entries.filter { $0.role == .sample }.map(\.media)
            let books = Dictionary(grouping: entries.filter { $0.role != .sample }, by: \.set)
            // Older compact works recorded their one root image as a sample.
            let legacyCover = work.structure == .compact && books.count == 1 && samples.count == 1
                && samples[0].parentRelativePath.utf8.elementsEqual(root.utf8) ? samples[0] : nil
            let photoSets = books.keys.sorted().map { index in
                let book = books[index]!
                let photos = book.filter { $0.role == .photo }.map(\.media)
                let parent = photos[0].parentRelativePath
                let title = parent.utf8.elementsEqual(root.utf8) ? "同层图片" : (parent as NSString).lastPathComponent
                return IndexedVideoWork.PhotoSet(title: title, cover: book.first { $0.role == .cover }?.media ?? legacyCover,
                                                 photos: photos)
            }
            return IndexedVideoWork(video: video, structure: work.structure, samples: samples, photoSets: photoSets)
        }
    }

    static func matches(_ indexedWorks: [IndexedVideoWork], entries: [ScanEntry]) -> Bool {
        let scanned = Dictionary(uniqueKeysWithValues: entries.compactMap { entry in
            entry.videoWork.map { (Data(entry.relativePath.utf8), $0) }
        })
        var indexed: [Data: VideoWorkMembership] = [:]
        for work in indexedWorks {
            let video = work.video.relativePath
            indexed[Data(video.utf8)] = .video(work.structure)
            for (position, sample) in work.samples.enumerated() {
                indexed[Data(sample.relativePath.utf8)] = .image(videoPath: video, role: .sample, set: 0, position: position)
            }
            for (set, photos) in work.photoSets.enumerated() {
                if let cover = photos.cover, indexed[Data(cover.relativePath.utf8)] == nil {
                    indexed[Data(cover.relativePath.utf8)] = .image(videoPath: video, role: .cover, set: set, position: 0)
                }
                for (position, photo) in photos.photos.enumerated() {
                    indexed[Data(photo.relativePath.utf8)] = .image(videoPath: video, role: .photo, set: set, position: position)
                }
            }
        }
        return indexed == scanned
    }

    static func albumRoots(in database: Database, sourceID: Int64) throws -> Set<SourceAlbumKey> {
        Set(try roots(in: database, sourceID: sourceID).map {
            SourceAlbumKey(sourceID: sourceID, relativePath: $0.path)
        })
    }

    static func roots(in database: Database, sourceID: Int64) throws -> [(id: Int64, path: String)] {
        try database.select("""
            SELECT media.id, media.relative_path, video_works.structure FROM video_works
            JOIN media ON media.id = video_works.video_id WHERE media.source_id = ?
            """, [.integer(sourceID)]) {
            let structure = VideoWork.Structure(rawValue: textColumn($0, 2))!
            return (sqlite3_column_int64($0, 0), IndexedVideoWork.albumPath(for: textColumn($0, 1), structure: structure))
        }
    }

    static func overlapsUnavailablePath(_ root: String, paths: Set<String>) -> Bool {
        paths.contains { path in
            path.isEmpty || root.isEmpty || path == root || path.hasPrefix(root + "/") || root.hasPrefix(path + "/")
        }
    }

    static func replace(in database: Database, source: SQLiteValue, entries: [ScanEntry],
                        excluding unavailablePaths: Set<String>, removing workIDs: [Int64]?) throws {
        let workEntries: [ScanEntry]
        if let workIDs {
            try database.repeated("DELETE FROM video_works WHERE video_id = ?", bindings: workIDs.map { [.integer($0)] })
            let readableVideos = Set(entries.compactMap { entry -> String? in
                guard case .video(let structure) = entry.videoWork else { return nil }
                let root = IndexedVideoWork.albumPath(for: entry.relativePath, structure: structure)
                return overlapsUnavailablePath(root, paths: unavailablePaths) ? nil : entry.relativePath
            })
            workEntries = entries.filter { entry in
                switch entry.videoWork {
                case .video: readableVideos.contains(entry.relativePath)
                case .image(let videoPath, _, _, _): readableVideos.contains(videoPath)
                case nil: false
                }
            }
        } else {
            try database.execute("DELETE FROM video_works WHERE video_id IN (SELECT id FROM media WHERE source_id = ?)", [source])
            workEntries = entries
        }
        try database.repeated("""
            INSERT INTO video_works (video_id, structure)
            SELECT id, ? FROM media WHERE source_id = ? AND relative_path = ?
            """, bindings: workEntries.compactMap { entry in
                guard case .video(let structure) = entry.videoWork else { return nil }
                return [.text(structure.rawValue), source, .text(entry.relativePath)]
            })
        try database.repeated("""
            INSERT INTO video_work_images (video_id, media_id, role, set_position, position)
            SELECT video.id, image.id, ?, ?, ? FROM media AS video JOIN media AS image USING (source_id)
            WHERE video.source_id = ? AND video.relative_path = ? AND image.relative_path = ?
            """, bindings: workEntries.compactMap { entry in
                guard case .image(let videoPath, let role, let set, let position) = entry.videoWork else { return nil }
                return [.text(role.rawValue), .integer(Int64(set)), .integer(Int64(position)),
                        source, .text(videoPath), .text(entry.relativePath)]
            })
    }
}
