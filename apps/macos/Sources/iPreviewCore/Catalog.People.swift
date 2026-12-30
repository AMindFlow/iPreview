import Foundation
import SQLite3

public struct PhotoPerson: Sendable, Identifiable {
    public struct Face: Identifiable, Sendable {
        public let id: Int64
        public let media: Media
        public let bounds: CGRect
    }

    public let id: Int64
    public let name: String
    public let faces: [Face]
    public var title: String { name.isEmpty ? "人物 \(id)" : name }

    public func matches(_ query: String) -> Bool {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty || title.localizedStandardContains(text) || String(id) == text
    }
}

public struct PeopleProgress: Sendable {
    public let people: [PhotoPerson]
    public let remaining: Int
    public let failed: Int
    public let lastFailure: String?
}

extension Catalog {
    private func faceCenters() throws -> FaceGroups {
        var groups = FaceGroups()
        _ = try database.select("SELECT person_id, feature FROM photo_faces ORDER BY id") { row in
            let bytes = Int(sqlite3_column_bytes(row, 1))
            guard bytes > 0, bytes.isMultiple(of: MemoryLayout<Float>.size),
                  let data = sqlite3_column_blob(row, 1) else { return }
            let feature = Data(bytes: data, count: bytes).withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
            groups.include(feature, in: sqlite3_column_int64(row, 0))
        }
        return groups
    }

    private func people(byID media: [Int64: Media]) throws -> [PhotoPerson] {
        let rows = try database.select("""
            SELECT p.id, p.name, f.id, f.media_id, f.bounds
            FROM photo_people p JOIN photo_faces f ON p.id = f.person_id ORDER BY f.id
            """) { row in
                (person: sqlite3_column_int64(row, 0), name: textColumn(row, 1), face: sqlite3_column_int64(row, 2),
                 media: sqlite3_column_int64(row, 3), bounds: textColumn(row, 4))
            }
        var names: [Int64: String] = [:]
        var members: [Int64: [PhotoPerson.Face]] = [:]
        let decoder = JSONDecoder()
        for row in rows {
            guard let item = media[row.media] else { continue }
            let box = try decoder.decode(CGRect.self, from: Data(row.bounds.utf8))
            names[row.person] = row.name
            members[row.person, default: []].append(.init(id: row.face, media: item, bounds: box))
        }
        return members.map { PhotoPerson(id: $0.key, name: names[$0.key]!, faces: $0.value) }
            .sorted { (-$0.faces.count, $0.id) < (-$1.faces.count, $1.id) }
    }

    public func people(in photos: [ClassifiedPhoto]) throws -> [PhotoPerson] {
        try people(byID: Dictionary(uniqueKeysWithValues: photos.map { ($0.id, $0.media) }))
    }

    // Exclude changed files from the starting centers before classifying any new image.
    private func pendingFaces(_ photos: [ClassifiedPhoto]) throws -> [(media: Media, stamp: PhotoStamp)] {
        let scans = try database.select("SELECT media_id, stamp FROM photo_face_scans") {
            (sqlite3_column_int64($0, 0), textColumn($0, 1))
        }
        let stamps = Dictionary(uniqueKeysWithValues: scans)
        var pending: [(Media, PhotoStamp)] = []
        var changed: [[SQLiteValue]] = []
        for photo in photos {
            try Task.checkCancellation()
            // The classification sheet can stay open while files change. Keep offline memberships.
            guard let url = try? photo.media.readableURL(), let live = PhotoStamp(url) else { continue }
            if let raw = stamps[photo.id] {
                if try JSONDecoder().decode(PhotoStamp.self, from: Data(raw.utf8)) == live { continue }
                changed.append([.integer(photo.id)])
            }
            pending.append((photo.media, live))
        }
        if !changed.isEmpty {
            try database.transaction {
                try database.repeated("DELETE FROM photo_face_scans WHERE media_id = ?", bindings: changed)
            }
        }
        return pending
    }

    public func analyzePeople(in photos: [ClassifiedPhoto],
                              report: @MainActor @Sendable (PeopleProgress) -> Void) async throws {
        let media = Dictionary(uniqueKeysWithValues: photos.map { ($0.id, $0.media) })
        let pending = try pendingFaces(photos)
        await report(try PeopleProgress(people: people(byID: media), remaining: pending.count, failed: 0, lastFailure: nil))
        guard !pending.isEmpty else { return }
        var groups = try faceCenters()
        var failed = 0
        var lastFailure: String?
        var lastUpdate = ContinuousClock.now
        for (index, photo) in pending.enumerated() {
            try Task.checkCancellation()
            let faces: [FaceDescriptor]
            do {
                faces = try await FaceDescriptor.detect(photo.media, stamp: photo.stamp)
            } catch {
                try Task.checkCancellation()
                failed += 1
                lastFailure = "\(photo.media.name) · \(error.localizedDescription)"
                continue
            }
            try Task.checkCancellation()
            try storeFaces(faces, mediaID: photo.media.id, stamp: photo.stamp, groups: &groups)
            if ContinuousClock.now - lastUpdate > .seconds(1), index + 1 < pending.count {
                await report(try PeopleProgress(people: people(byID: media), remaining: pending.count - index - 1,
                                                failed: failed, lastFailure: lastFailure))
                lastUpdate = .now
            }
        }
        try Task.checkCancellation()
        await report(try PeopleProgress(people: people(byID: media), remaining: 0, failed: failed, lastFailure: lastFailure))
    }

    private func storeFaces(_ faces: [FaceDescriptor], mediaID: Int64, stamp: PhotoStamp,
                            groups: inout FaceGroups) throws {
        let encoder = JSONEncoder()
        let matches = groups.assignments(for: faces)
        try database.transaction {
            try database.execute("INSERT INTO photo_face_scans(media_id, stamp) VALUES (?, ?)",
                                 [.integer(mediaID), .text(String(decoding: try encoder.encode(stamp), as: UTF8.self))])
            for (index, face) in faces.enumerated() {
                let person: Int64
                if let matched = matches[index] {
                    person = matched
                } else {
                    try database.execute("INSERT INTO photo_people DEFAULT VALUES")
                    person = database.insertedID
                }
                let bounds = String(decoding: try encoder.encode(face.bounds), as: UTF8.self)
                try database.execute("""
                    INSERT INTO photo_faces(media_id, person_id, bounds, feature) VALUES (?, ?, ?, ?)
                    """, [.integer(mediaID), .integer(person), .text(bounds), .blob(face.feature.withUnsafeBytes { Data($0) })])
                groups.include(face.feature, in: person)
            }
        }
    }

    private func validate(_ person: PhotoPerson) throws {
        let rows = try database.select("""
            SELECT f.id, p.name FROM photo_faces f JOIN photo_people p ON p.id = f.person_id
            WHERE p.id = ? ORDER BY f.id
            """, [.integer(person.id)]) { (sqlite3_column_int64($0, 0), textColumn($0, 1)) }
        guard rows.first?.1 == person.name, rows.map(\.0) == person.faces.map(\.id) else {
            throw PhotoEditError(message: "人物组已变化，请重新打开人物后再试。")
        }
    }

    public func namePerson(_ person: PhotoPerson, name: String) throws {
        let value = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.contains("\0") else { throw PhotoEditError(message: "请输入有效名称。") }
        try database.transaction {
            try validate(person)
            try database.execute("UPDATE photo_people SET name = ?, curated = 1 WHERE id = ?", [.text(value), .integer(person.id)])
        }
    }

    public func splitPerson(_ person: PhotoPerson, faceIDs: Set<Int64>) throws -> Int64 {
        guard !faceIDs.isEmpty, faceIDs.isStrictSubset(of: Set(person.faces.map(\.id))) else {
            throw PhotoEditError(message: "请选择要拆出的人脸，并在原组保留至少一张。")
        }
        return try database.transaction {
            try validate(person)
            try database.execute("INSERT INTO photo_people(curated) VALUES (1)")
            let id = database.insertedID
            try database.repeated("UPDATE photo_faces SET person_id = ? WHERE id = ?",
                                  bindings: faceIDs.map { [.integer(id), .integer($0)] })
            try database.execute("UPDATE photo_people SET curated = 1 WHERE id = ?", [.integer(person.id)])
            return id
        }
    }

    public func mergePerson(_ person: PhotoPerson, into destination: PhotoPerson) throws {
        guard Set(person.faces.map(\.media.id)).isDisjoint(with: destination.faces.map(\.media.id)) else {
            throw PhotoEditError(message: "两组在同一张照片中出现，不能合并。")
        }
        try database.transaction {
            try validate(person)
            try validate(destination)
            try database.execute("UPDATE photo_faces SET person_id = ? WHERE person_id = ?",
                                 [.integer(destination.id), .integer(person.id)])
            try database.execute("DELETE FROM photo_people WHERE id = ?", [.integer(person.id)])
            try database.execute("UPDATE photo_people SET curated = 1 WHERE id = ?", [.integer(destination.id)])
        }
    }
}
