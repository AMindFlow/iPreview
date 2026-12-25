import Foundation
import ImageIO
import iPreviewCore

extension CatalogChecks {
    static func checkPhotoWrites() async throws {
        let fixtures = try Fixtures()
        let canonical = try required(realpath(fixtures.directory("").path, nil))
        defer { free(canonical) }
        let root = URL(fileURLWithPath: String(cString: canonical), isDirectory: true)
        let folder = root.appendingPathComponent("Test")
        try photoSamples(in: folder)
        let manager = FileManager.default
        let png = folder.appendingPathComponent("06-image.png")
        let original = folder.appendingPathComponent("01-phone.jpg")
        let src = try required(CGImageSourceCreateWithURL(original as CFURL, nil))
        let dest = try required(CGImageDestinationCreateWithURL(png as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImageFromSource(dest, src, 0, nil)
        try verify(CGImageDestinationFinalize(dest))
        let readOnly = folder.appendingPathComponent("04-near.jpg")
        try manager.setAttributes([.posixPermissions: 0o444], ofItemAtPath: readOnly.path)
        let db = root.appendingPathComponent("Data")
        let catalog = try Catalog(directory: db)
        let inspection = try SourceScanner.inspect(folder, dataDirectory: db)
        try await catalog.importSource(root: folder, candidate: required(inspection.candidates.first))
        let media = try await catalog.snapshot().media
        let photos = try await catalog.indexPhotos(media)
        let paths = try photos.map { try $0.media.readableURL() }
        let initial = try paths.map { try Data(contentsOf: $0) }
        var edit = PhotoEdit()
        edit.time = .set("2026-01-31 23:45:00 -03:30")
        var place = PhotoLocation()
        place.name = "仅库内"
        place.latitude = 35.111111
        place.longitude = -123.222222
        edit.location = place
        edit.fillEmptyOnly = false
        edit.tags = .add(["测试"])
        let changes = try edit.preview(photos)
        try fixtures.sql("""
            INSERT INTO photo_face_scans SELECT media_id, json_extract(metadata, '$.stamp') FROM photo_index;
            INSERT INTO photo_people(id,name,curated) VALUES (1,'小林',1);
            INSERT INTO photo_faces(person_id, media_id, bounds, feature)
                VALUES (1, \(photos[0].id), '[[0.1,0.2],[0.3,0.4]]', zeroblob(8));
            """)
        let plans = await catalog.previewPhotoWrites(changes)
        try verify(plans.map(\.writable) == [true, true, true, false, true, false])
        try await catalog.savePhotoChanges(changes)
        let untouched = try paths.map { try Data(contentsOf: $0) }
        try verify(untouched == initial)
        let fresh = try await catalog.indexPhotos(media)
        var tags = PhotoEdit()
        tags.tags = .add(["仅标签"])
        let libraryOnly = await catalog.previewPhotoWrites(try tags.preview(fresh))
        try verify(libraryOnly.allSatisfy { !$0.writable })
        try verify(fresh.allSatisfy { $0.fields.location == place && $0.fields.tags == ["测试"] })
        // Simulate an external replacement and a failed database commit after staging.
        try initial[1].write(to: paths[4], options: .atomic)
        try fixtures.sql("""
            CREATE TRIGGER fail_photo BEFORE INSERT ON photo_originals WHEN NEW.media_id = \(photos[1].id)
            BEGIN SELECT RAISE(ABORT,'test rollback'); END;
            """)
        let results = await catalog.applyPhotoWrites(plans)
        try verify(results.map { $0.updated != nil } == [true, false, true, false, false, false])
        try fixtures.sql("DROP TRIGGER fail_photo")
        let reopened = try Catalog(directory: db)
        let after = try await reopened.indexPhotos(media)
        try verify(after.map(\.fields) == fresh.map(\.fields))
        let target = root.appendingPathComponent("Migrated")
        try manager.createDirectory(at: target, withIntermediateDirectories: false)
        let moved = try await reopened.migrateWorkspace(to: target, workspaceRoots: [db], sourceRoots: [folder],
                                                        installation: root.appendingPathComponent("Install"))
        let movedPhotos = try await moved.indexPhotos(media)
        _ = try await moved.previewPhotoRestore(movedPhotos[0])
        func pixels(_ bytes: Data) throws -> Data {
            let source = try required(CGImageSourceCreateWithData(bytes as CFData, nil))
            let image = try required(CGImageSourceCreateImageAtIndex(source, 0, nil))
            return try required(image.dataProvider?.data) as Data
        }
        for i in paths.indices {
            let now = try Data(contentsOf: paths[i])
            guard let backup = results[i].backup else {
                try verify(now == initial[i == 4 ? 1 : i])
                continue
            }
            let copy = backup.appendingPathComponent("original.jpg")
            let saved = try Data(contentsOf: copy)
            let beforePixels = try pixels(initial[i]), afterPixels = try pixels(now)
            try verify(now != initial[i] && saved == initial[i] && beforePixels == afterPixels)
            let scan = Data([0xff, 0xda])
            let oldStart = try required(initial[i].range(of: scan)?.lowerBound)
            let newStart = try required(now.range(of: scan)?.lowerBound)
            try verify(now[newStart...] == initial[i][oldStart...])
            try verify(after[i].original.taken == "2026-01-31 23:45:00 -03:30" && after[i].original.source == photos[i].original.source)
            let point = after[i].original.location
            try verify(abs((point.latitude ?? 0) - 35.111111) < 0.000001 && abs((point.longitude ?? 0) + 123.222222) < 0.000001)
            try verify(point.name.isEmpty && after[i].original.tags.isEmpty)
            let plan = try await reopened.previewPhotoRestore(after[i])
            try Data("bad".utf8).write(to: copy)
            let refused = await reopened.applyPhotoWrites([plan])
            let stillCurrent = try Data(contentsOf: paths[i])
            try verify(refused[0].updated == nil && stillCurrent == now)
            try saved.write(to: copy)
            let restored = await reopened.applyPhotoWrites([plan])
            let bytes = try Data(contentsOf: paths[i])
            try verify(restored[0].updated?.fields == fresh[i].fields && bytes == initial[i])
            let inverse = changes[i].inverse.refreshed(using: try required(restored[0].updated))
            try await reopened.savePhotoChanges([inverse])
        }
        let finalPhotos = try await reopened.indexPhotos(media)
        try await reopened.analyzePeople(in: finalPhotos) { _ in }
        let groups = try await reopened.people(in: finalPhotos)
        try verify(groups.count == 1 && groups.first?.name == "小林" && groups.first?.faces.first?.media.id == photos[0].id)
        let remaining = try manager.contentsOfDirectory(atPath: folder.path)
        try verify(!remaining.contains { $0.hasPrefix(".ipreview-") })
    }
}
