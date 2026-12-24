import Foundation
import ImageIO
import iPreviewCore

extension CatalogChecks {
    static func photoSamples(in folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let definitions: [(String, String?, Double?, String?)] = [
            ("01-phone.jpg", "2024:02:29 23:45:00", 33.8600, nil),
            ("02-camera.jpg", "2024:02:29 23:55:00", nil, nil),
            ("03-web.jpg", nil, nil, "https://example.org/photos/3"),
            ("04-near.jpg", "2024:03:01 08:30:00", 33.8610, nil),
            ("05-far.jpg", nil, 33.9900, nil)
        ]
        for (i, item) in definitions.enumerated() {
            let (name, time, latitude, link) = item
            let context = try required(CGContext(data: nil, width: 512, height: 320, bitsPerComponent: 8, bytesPerRow: 0,
                                                  space: CGColorSpaceCreateDeviceRGB(),
                                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            context.setFillColor(red: 0.1 + CGFloat(i) * 0.18, green: 0.45, blue: 0.75, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 512, height: 320))
            context.setFillColor(gray: 1, alpha: 1)
            for mark in 0...i {
                context.fillEllipse(in: CGRect(x: 52 + mark * 86, y: 128, width: 64, height: 64))
            }
            var properties: [CFString: Any] = [:]
            if let time {
                properties[kCGImagePropertyExifDictionary] = [kCGImagePropertyExifDateTimeOriginal: time,
                                                              kCGImagePropertyExifOffsetTimeOriginal: "+11:00"]
            }
            if let latitude {
                properties[kCGImagePropertyGPSDictionary] = [
                    kCGImagePropertyGPSLatitude: latitude, kCGImagePropertyGPSLatitudeRef: "S",
                    kCGImagePropertyGPSLongitude: 151.21, kCGImagePropertyGPSLongitudeRef: "E"
                ] as [CFString: Any]
            }
            if let link { properties[kCGImagePropertyIPTCDictionary] = [kCGImagePropertyIPTCSource: link] }
            let destination = try required(CGImageDestinationCreateWithURL(folder.appendingPathComponent(name) as CFURL,
                                                                            "public.jpeg" as CFString, 1, nil))
            CGImageDestinationAddImage(destination, try required(context.makeImage()), properties as CFDictionary)
            try verify(CGImageDestinationFinalize(destination))
        }
    }

    static func checkPhotos() async throws {
        let fixtures = try Fixtures()
        let folder = fixtures.directory("Samples")
        try photoSamples(in: folder)
        try fixtures.file("Samples/06-corrupt.jpg")
        try fixtures.file("Samples/video.mp4")
        let data = fixtures.databaseDirectory
        let catalog = try Catalog(directory: data)
        let inspected = try SourceScanner.inspect(folder, dataDirectory: data)
        try await catalog.importSource(root: folder, candidate: required(inspected.candidates.first))
        let snapshot = try await catalog.snapshot()
        let bytes = try snapshot.media.map { try Data(contentsOf: $0.readableURL()) }
        let photos = try await catalog.indexPhotos(snapshot.media)
        try verify(photos.count == 6 && !photos[5].readable)
        let center = photos[0].fields.location
        try verify(center.latitude == -33.86 && center.longitude == 151.21)
        try verify(photos[0].fields.taken == "2024-02-29 23:45:00 +11:00")
        try verify(photos[1].fields.location.isEmpty && !photos[1].fields.taken.isEmpty)
        try verify(photos[2].fields.taken.isEmpty && photos[2].modified != nil)
        try verify(photos[2].fields.source == "https://example.org/photos/3")
        var filter = PhotoFilter()
        filter.place = .near(center)
        try verify(photos.filter(filter.matches).map(\.id) == [photos[0].id, photos[3].id])
        filter.place = .unknown
        filter.datePrefix = "2024-02"
        try verify(photos.filter(filter.matches) == [photos[1]])

        var edit = PhotoEdit()
        edit.time = .shiftMinutes(30)
        var place = PhotoLocation()
        place.name = "海港"
        edit.location = place
        edit.tags = .add(["假期", "海边", "假期"])
        let plan = try edit.preview(Array(photos.prefix(3)))
        try verify(plan[0].after.fields.taken == "2024-03-01 00:15:00 +11:00")
        try verify(plan[1].after.fields.taken == "2024-03-01 00:25:00 +11:00")
        try verify(plan[2].after.fields.taken.isEmpty && plan[0].after.fields.location == center)
        try verify(plan[1].after.fields.location.name == "海港" && plan[1].after.fields.location.latitude == nil)
        let before = try await catalog.indexPhotos(snapshot.media)
        try verify(before == photos)
        try await catalog.savePhotoChanges(plan)
        try await expectAsyncError(PhotoEditError.self) { try await catalog.savePhotoChanges(plan) }
        try await catalog.savePhotoChanges(plan.map(\.inverse))
        let reverted = try await catalog.indexPhotos(snapshot.media)
        try verify(reverted == photos)
        try await catalog.savePhotoChanges(plan)

        var single = PhotoEdit()
        single.time = .fillDate("2025-02-29")
        try expectError(PhotoEditError.self) { try single.preview([plan[2].after]) }
        single.time = .fillDate("2024-03-01")
        single.source = "file:///private"
        try expectError(PhotoEditError.self) { try single.preview([plan[2].after]) }
        single.source = "https://example.org/revised"
        single.tags = .remove(["假期"])
        try await catalog.savePhotoChanges(single.preview([plan[2].after]))
        let changed = try await catalog.indexPhotos(snapshot.media)
        try verify(changed[2].fields.taken == "2024-03-01" && changed[2].fields.tags == ["海边"])
        try verify(changed[2].fields.source == single.source && changed[2].original == photos[2].original)
        filter.place = .named("海港")
        filter.tags = ["假期", "海边"]
        filter.datePrefix = "2024-03-01"
        let ids = changed.filter(filter.matches).map(\.id)
        try verify(ids == [photos[1].id])
        _ = try await catalog.createAlbum(named: "结果", mediaIDs: ids)
        try await catalog.savePhotoChanges([plan[1].inverse])
        let reopened = try Catalog(directory: data)
        let persisted = try await reopened.snapshot()
        try verify(persisted.albums.first?.mediaIDs == ids)
        let latest = try await reopened.indexPhotos(persisted.media)
        try verify(latest.filter(filter.matches).isEmpty)
        let backupFile = fixtures.directory("photos.json")
        try await reopened.portableBackup().encoded().write(to: backupFile)
        let backup = try PortableLibraryBackup.load(backupFile)
        let dest = fixtures.directory("Restored")
        let restore = try Catalog(directory: dest)
        let preview = try backup.preview(mappings: [snapshot.sources[0].id: folder], dataDirectory: dest)
        try await restore.restorePortableBackup(backup, preview: preview, dataDirectory: dest)
        let restored = try await restore.indexPhotos(restore.snapshot().media)
        try verify(restored.map(\.fields) == latest.map(\.fields))
        try fixtures.sql("""
            UPDATE photo_index SET metadata = json_set(metadata, '$.stamp', json('{"modified":1234,"size":512}'))
            WHERE media_id = \(photos[0].id)
            """)
        let rebuilt = try await reopened.indexPhotos(persisted.media)
        try verify(rebuilt == latest)
        let validStamps = try fixtures.scalar("SELECT COUNT(*) FROM photo_index WHERE json_extract(metadata,'$.stamp.device') IS NOT NULL")
        try verify(validStamps == 5)
        let originalAlbums = persisted.albums
        try await expectAsyncError((any Error).self) {
            try await reopened.createAlbum(named: "失效引用", mediaIDs: [photos[0].id, -1])
        }
        let after = try await reopened.snapshot()
        try verify(after.albums == originalAlbums)
        let currentBytes = try persisted.media.map { try Data(contentsOf: $0.readableURL()) }
        try verify(currentBytes == bytes)
        let phone = try photos[0].media.readableURL()
        let offline = fixtures.directory("temporarily-unavailable.jpg")
        try FileManager.default.moveItem(at: phone, to: offline)
        let missing = try await reopened.indexPhotos([photos[0].media])
        try verify(!missing[0].readable && missing[0].fields == latest[0].fields)
        try FileManager.default.copyItem(at: photos[2].media.readableURL(), to: phone)
        // The source changed after preview, without a fresh index read.
        try await expectAsyncError(PhotoEditError.self) { try await reopened.savePhotoChanges([plan[0].inverse]) }
        let replacement = try await reopened.indexPhotos([photos[0].media])
        try verify(replacement[0].original == photos[2].original && replacement[0].fields.tags == latest[0].fields.tags)
        try await expectAsyncError(PhotoEditError.self) { try await reopened.savePhotoChanges([plan[0].inverse]) }
        let web = photos[2].media
        try FileManager.default.moveItem(at: web.readableURL(), to: fixtures.directory("lost.jpg"))
        try await reopened.update(source: web.source, entries: SourceScanner.rescan(web.source))
        let cleanup = try await reopened.previewCleanup(web.source)
        try verify(cleanup.photoCorrections == 1)
        let camera = photos[1].media
        do {
            _ = try await reopened.renameSourceItem(sourceID: camera.source.id, path: camera.relativePath,
                                                     mediaID: camera.id, to: "03-web")
            try verify(false)
        } catch SourceRenameError.indexedCollision {}
        let current = try await reopened.snapshot()
        try await reopened.deleteSource(snapshot.sources[0].id, expectedDataVersion: current.dataVersion)
        let count = try fixtures.scalar("SELECT count(*) FROM photo_index")
        try verify(count == 0)
    }
}
