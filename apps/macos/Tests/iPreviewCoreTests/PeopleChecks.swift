import Foundation
import iPreviewCore

extension CatalogChecks {
    // The default run uses fixed memberships so CI needs no personal photos or model-specific labels.
    // --check-people accepts an isolated two-directory portrait fixture and runs real Vision detection.
    static func checkPeople(portraits: URL? = nil) async throws {
        let fixtures = try Fixtures()
        let data = fixtures.databaseDirectory
        let catalog = try Catalog(directory: data)
        let plain = fixtures.directory("Plain")
        try photoSamples(in: plain)
        var folders = [plain]
        if let portraits {
            for folder in ["A", "B"] {
                let target = fixtures.directory(folder)
                try FileManager.default.copyItem(at: portraits.appendingPathComponent(folder), to: target)
                folders.append(target)
            }
        }
        for folder in folders {
            let inspection = try SourceScanner.inspect(folder, dataDirectory: data)
            try await catalog.importSource(root: inspection.root, candidate: required(inspection.candidates.first))
        }
        let snapshot = try await catalog.snapshot()
        let photos = try await catalog.indexPhotos(snapshot.media)
        if portraits == nil {
            let ids = photos.map(\.id)
            try fixtures.sql("""
                UPDATE photo_index SET metadata = json_set(metadata, '$.analyzed', json('true'), '$.fields.tags', json('["adult","people","人物","海边"]'));
                INSERT INTO photo_face_scans SELECT media_id, json_extract(metadata, '$.stamp') FROM photo_index;
                INSERT INTO photo_people(id) VALUES(1), (2);
                INSERT INTO photo_faces(person_id, media_id, bounds, feature) VALUES
                    (1, \(ids[0]), '[[0.1,0.2],[0.3,0.4]]', zeroblob(8)),
                    (1, \(ids[1]), '[[0.1,0.2],[0.3,0.4]]', zeroblob(8)),
                    (2, \(ids[1]), '[[0.5,0.2],[0.3,0.4]]', zeroblob(8)),
                    (2, \(ids[2]), '[[0.5,0.2],[0.3,0.4]]', zeroblob(8));
                """)
        }
        let automatic = try await catalog.recommendations(for: snapshot.media, excluding: []) { _ in }
        try verify(automatic.filter { $0.dimension == "人物" }.count == 2)
        let groups = try await catalog.people(in: photos)
        if portraits != nil {
            print(groups.map { $0.faces.map(\.media.name).sorted() })
            let expected = [["bookshop.jpg", "garden.jpg", "home.jpg", "street.jpg"],
                            ["cafe.jpg", "garden.jpg", "park.jpg", "street.jpg"]]
            try verify(Set(groups.map { $0.faces.map(\.media.name).sorted() }) == Set(expected))
        }
        try verify(groups.count == 2 && groups.allSatisfy { $0.name.isEmpty && $0.matches($0.title) })
        let suggestions = try await catalog.recommendations(for: snapshot.media, excluding: [])
        try verify(suggestions.filter { $0.dimension == "人物" }.map(\.members) ==
                   groups.map { Set($0.faces.map { $0.media.id }) })
        if portraits == nil {
            try verify(suggestions.filter { $0.dimension == "标签" }.map(\.name) == ["海边"])
            let cached = try await catalog.indexPhotos(snapshot.media)
            try verify(cached.allSatisfy { $0.fields.tags.contains("people") })
        }
        let hidden = try required(suggestions.first { $0.dimension == "人物" })
        try await catalog.hideRecommendation(hidden)
        let afterRestart = try Catalog(directory: data)
        let visible = try await afterRestart.recommendations(for: snapshot.media.reversed(), excluding: [])
        try verify(visible == suggestions.filter { $0.id != hidden.id })
        if let label = suggestions.first(where: { $0.dimension == "标签" && $0.members.count > 2 }) {
            try await catalog.hideRecommendation(label)
            let changed = try await afterRestart.recommendations(for: snapshot.media, excluding: [try required(label.members.first)])
            try verify(changed.contains { $0.id == label.id && $0.members.count == label.members.count - 1 })
            try await catalog.restoreRecommendation(label.resultKey)
        }
        let dismissals = try await afterRestart.hiddenRecommendations()
        try verify(dismissals.map(\.id) == [hidden.resultKey])
        try await afterRestart.restoreRecommendation(hidden.resultKey)
        let restored = try await catalog.recommendations(for: snapshot.media, excluding: [])
        try verify(restored == suggestions)
        let person = groups[0], other = groups[1]
        let shared = try required(person.faces.first { face in other.faces.contains { $0.media == face.media } })
        try await expectAsyncError(PhotoEditError.self) { try await catalog.mergePerson(other, into: person) }
        try await catalog.namePerson(person, name: "  小林 Alex  ")
        try await catalog.hideRecommendation(hidden)
        let renamed = try await catalog.recommendations(for: snapshot.media, excluding: [])
        try verify(!renamed.contains { $0.id == hidden.id })
        try await catalog.restoreRecommendation(hidden.resultKey)
        let named = try required(try await catalog.people(in: photos).first { $0.matches("alex") })
        try verify(named.matches("小林") && named.name == "小林 Alex")
        try await expectAsyncError(PhotoEditError.self) { try await catalog.namePerson(person, name: "过期") }
        try await expectAsyncError(PhotoEditError.self) {
            try await catalog.splitPerson(named, faceIDs: Set(named.faces.map(\.id)))
        }
        let ids = named.faces.map(\.media.id)
        let album = try await catalog.createAlbum(named: "人物快照", mediaIDs: ids)
        let split = try await catalog.splitPerson(named, faceIDs: [shared.id])
        for source in snapshot.sources {
            try await catalog.update(source: source, entries: SourceScanner.rescan(source))
        }
        let reopened = try Catalog(directory: data)
        let reloaded = try await reopened.snapshot()
        let indexed = try await reopened.indexPhotos(reloaded.media)
        try await reopened.analyzePeople(in: indexed) { _ in }
        let updated = try await reopened.people(in: indexed)
        try verify(updated.count == 3 && reloaded.albums.first(where: { $0.id == album })?.mediaIDs == ids)
        let detached = try required(updated.first { $0.id == split })
        let remaining = try required(updated.first { $0.matches("小林") })
        try verify(detached.faces.map(\.id) == [shared.id] && remaining.faces.count == ids.count - 1)
        try verify(updated.first(where: { $0.id == other.id })?.faces.map(\.id) == other.faces.map(\.id))
        try await reopened.mergePerson(detached, into: remaining)
        let merged = try await reopened.people(in: indexed)
        try verify(merged.count == 2 && merged.first(where: { $0.id == named.id })?.faces.map(\.media.id) == ids)
        let backup = String(decoding: try await reopened.portableBackup().encoded(), as: UTF8.self)
        try verify(!backup.contains("小林") && !backup.contains("photo_faces"))
        // Re-enter People with the original sheet snapshot after a shared portrait goes offline, then changes.
        let original = try shared.media.readableURL()
        let offline = original.appendingPathExtension("offline")
        try FileManager.default.moveItem(at: original, to: offline)
        try await reopened.analyzePeople(in: indexed) { _ in }
        let retained = try await reopened.people(in: indexed)
        try verify(retained.flatMap(\.faces).contains { $0.id == shared.id })
        let blank = plain.appendingPathComponent("03-web.jpg")
        let replacement = blank == original ? plain.appendingPathComponent("01-phone.jpg") : blank
        try FileManager.default.copyItem(at: replacement, to: original)
        try await reopened.analyzePeople(in: indexed) { _ in }
        let refreshed = try await reopened.people(in: indexed)
        try verify(refreshed.count == 2 && refreshed.allSatisfy { $0.faces.count == ids.count - 1 })
        try verify(!refreshed.flatMap(\.faces).contains { $0.media.id == shared.media.id })
        let scans = try fixtures.scalar("SELECT COUNT(*) FROM photo_face_scans WHERE media_id = \(shared.media.id)")
        try verify(scans == 1)
        for source in reloaded.sources {
            try await reopened.deleteSource(source.id, expectedDataVersion: reloaded.dataVersion)
        }
        for table in ["photo_face_scans", "photo_faces", "photo_people"] {
            let count = try fixtures.scalar("SELECT COUNT(*) FROM \(table)")
            try verify(count == 0)
        }
    }
}
