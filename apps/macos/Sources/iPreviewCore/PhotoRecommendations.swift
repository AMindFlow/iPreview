import Foundation
import SQLite3

public struct PhotoRecommendation: Identifiable, Sendable, Equatable {
    public let id: String
    public let dimension: String
    public let name: String
    public let members: Set<Int64>

    public var resultKey: String { id + ":" + members.sorted().map(String.init).joined(separator: ",") }

    // Category labels describe the scene, not a particular identity. Keep them in tag filters.
    private static let peopleTags: Set<String> = ["adult", "people", "person", "human", "portrait", "face",
                                                  "人物", "人类", "人像", "合照"]

    static func groups(_ photos: [ClassifiedPhoto], excluding managed: Set<Int64>,
                              people: [PhotoPerson] = [], districts: PhotoDistricts? = nil) -> [Self] {
        var groups: [String: [String: Set<Int64>]] = [:]
        var eligible: Set<Int64> = []
        for photo in photos where photo.readable && !managed.contains(photo.id) {
            eligible.insert(photo.id)
            let fields = photo.fields
            if !fields.day.isEmpty { groups["日期", default: [:]][fields.day, default: []].insert(photo.id) }
            let place = fields.location
            let name = place.name.isEmpty ? districts?.name(at: place) : place.name
            if let name { groups["地点", default: [:]][name, default: []].insert(photo.id) }
            for tag in fields.tags where !tag.isEmpty {
                if peopleTags.contains(tag.lowercased()) && !photo.overrides.added.contains(tag) { continue }
                groups["标签", default: [:]][tag, default: []].insert(photo.id)
            }
        }
        var result = personGroups(people, eligible: eligible)
        for dimension in ["地点", "日期", "标签"] {
            for (name, ids) in (groups[dimension] ?? [:]).sorted(by: {
                $0.value.count == $1.value.count ? $0.key < $1.key : $0.value.count > $1.value.count
            }) where ids.count > 1 {
                result.append(Self(id: dimension + name, dimension: dimension, name: name, members: ids))
            }
        }
        return result
    }

    static func personGroups(_ people: [PhotoPerson], eligible: Set<Int64>) -> [Self] {
        var result: [Self] = []
        for person in people {
            let ids = eligible.intersection(person.faces.map { $0.media.id })
            if ids.count > 1 {
                result.append(Self(id: "person-\(person.id)", dimension: "人物", name: person.title, members: ids))
            }
        }
        return result
    }
}

public struct HiddenRecommendation: Sendable, Identifiable {
    public let id: String
    public let name: String
    public let dimension: String
    public let count: Int
}

extension Catalog {
    public func hiddenRecommendations() throws -> [HiddenRecommendation] {
        try database.select("SELECT result_key,name,dimension,member_count FROM photo_hidden_recommendations ORDER BY rowid DESC") {
            HiddenRecommendation(id: textColumn($0, 0), name: textColumn($0, 1),
                                 dimension: textColumn($0, 2), count: Int(sqlite3_column_int64($0, 3)))
        }
    }

    public func hideRecommendation(_ group: PhotoRecommendation) throws {
        try database.execute("INSERT OR IGNORE INTO photo_hidden_recommendations VALUES (?, ?, ?, ?)",
                             [.text(group.resultKey), .text(group.dimension), .text(group.name), .integer(Int64(group.members.count))])
    }

    public func restoreRecommendation(_ key: String) throws {
        try database.execute("DELETE FROM photo_hidden_recommendations WHERE result_key = ?", [.text(key)])
    }

    public func recommendations(for media: [Media], excluding managed: Set<Int64>,
                                initial: (@MainActor @Sendable ([PhotoRecommendation]) -> Void)? = nil) async throws -> [PhotoRecommendation] {
        let images = media.filter { $0.kind == .image && $0.isAvailable && !managed.contains($0.id) }
        var photos: [ClassifiedPhoto] = []
        for start in stride(from: 0, to: images.count, by: 64) {
            photos += try await indexPhotos(Array(images[start...].prefix(64)))
        }
        let districts = try activeDistricts()
        let readable = photos.filter(\.readable)
        let hidden = Set(try hiddenRecommendations().map(\.id))
        if let initial {
            let metadata = PhotoRecommendation.groups(readable, excluding: managed, districts: districts)
                .filter { hidden.isEmpty || !hidden.contains($0.resultKey) }
            let eligible = Set(readable.map(\.id))
            // Label-only caches still need a face scan.
            try await analyzePeople(in: readable) { progress in
                guard !Task.isCancelled else { return }
                let groups = PhotoRecommendation.personGroups(progress.people, eligible: eligible)
                initial(groups.filter { hidden.isEmpty || !hidden.contains($0.resultKey) } + metadata)
            }
        }
        try Task.checkCancellation()
        let stamps = try database.select("SELECT media_id, stamp FROM photo_face_scans") {
            (sqlite3_column_int64($0, 0), textColumn($0, 1))
        }
        let scanned = try Dictionary(uniqueKeysWithValues: stamps).mapValues {
            try JSONDecoder().decode(PhotoStamp.self, from: Data($0.utf8))
        }
        let people = try people(in: readable.filter { scanned[$0.id] == $0.stamp })
        let pending = readable.filter { !$0.analyzed }
        var updates: [Int64: ClassifiedPhoto] = [:]
        if initial != nil {
            for start in stride(from: 0, to: pending.count, by: 16) {
                let batch = try await classifyPhotos(Array(pending[start...].prefix(16)))
                for photo in batch.updates { updates[photo.id] = photo }
            }
        }
        return PhotoRecommendation.groups(readable.map { updates[$0.id] ?? $0 }, excluding: managed,
                                          people: people, districts: districts).filter { hidden.isEmpty || !hidden.contains($0.resultKey) }
    }
}
