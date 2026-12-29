import CoreLocation
import Foundation

public struct PhotoLocation: Codable, Sendable, Equatable {
    public var name = ""
    public var latitude: Double?
    public var longitude: Double?

    public init() {}

    public var isEmpty: Bool { name.isEmpty && latitude == nil }
    public var display: String {
        guard let latitude, let longitude else { return isEmpty ? "未知地点" : name }
        let point = String(format: "%.5f, %.5f", latitude, longitude)
        return name.isEmpty ? point : "\(name) · \(point)"
    }

    var isValid: Bool {
        guard let latitude, let longitude else { return latitude == nil && longitude == nil }
        return (-90...90).contains(latitude) && (-180...180).contains(longitude)
    }

    public func isNear(_ other: Self) -> Bool {
        guard let latitude, let longitude, let lat = other.latitude, let lon = other.longitude else { return false }
        return CLLocation(latitude: latitude, longitude: longitude)
            .distance(from: CLLocation(latitude: lat, longitude: lon)) <= 1000
    }
}

// Preserve the camera's wall clock, including an optional explicit offset. Never infer the host zone.
enum PhotoClock {
    static let timestamp = formatter(dayOnly: false)
    private static let day = formatter(dayOnly: true)

    private static func formatter(dayOnly: Bool) -> DateFormatter {
        let result = DateFormatter()
        result.locale = Locale(identifier: "en_US_POSIX")
        result.timeZone = TimeZone(secondsFromGMT: 0)
        result.dateFormat = dayOnly ? "yyyy-MM-dd" : "yyyy-MM-dd HH:mm:ss"
        return result
    }

    static func validOffset(_ value: String) -> Bool {
        guard value.wholeMatch(of: /[+-][0-9]{2}:[0-9]{2}/) != nil,
              let hours = Int(value.dropFirst().prefix(2)), let minutes = Int(value.suffix(2)) else { return false }
        return minutes < 60 && hours * 60 + minutes <= 14 * 60
    }

    static func valid(_ value: String) -> Bool {
        if value.isEmpty { return true }
        guard [10, 19, 26].contains(value.count) else { return false }
        if value.count == 26 {
            guard value.suffix(7).first == " ", validOffset(String(value.suffix(6))) else { return false }
        }
        let stamp = String(value.prefix(19))
        let format = stamp.count == 10 ? day : timestamp
        guard let date = format.date(from: stamp) else { return false }
        return format.string(from: date) == stamp
    }
}

public struct PhotoFields: Codable, Equatable, Sendable {
    public var taken = ""
    public var location = PhotoLocation()
    public var tags: [String] = []
    public var source = ""
    public var page: PhotoSourcePage?

    public var day: String { String(taken.prefix(10)) }

    static func validSource(_ text: String) -> Bool {
        guard let url = URL(string: text, encodingInvalidCharacters: false),
              let scheme = url.scheme?.lowercased(), ["https", "http"].contains(scheme),
              url.host?.isEmpty == false, url.user == nil, url.password == nil else { return false }
        return true
    }
}

struct PhotoOverrides: Codable, Equatable, Sendable {
    var taken: String?
    var location: PhotoLocation?
    // Adding a tag before Vision finishes must not prevent subsequent automatic labels.
    var added: Set<String> = []
    var removed: Set<String> = []
    var replaceTags = false
    var source: String?
    var page: PhotoSourcePage?

    var isValid: Bool {
        PhotoClock.valid(taken ?? "") && (location?.isValid ?? true)
            && (page == nil || page?.url == source)
            && (source?.isEmpty != false || PhotoFields.validSource(source ?? ""))
    }

    func applying(to original: PhotoFields) -> PhotoFields {
        let tags = replaceTags ? added.sorted() :
            (added.isEmpty && removed.isEmpty ? original.tags : Set(original.tags).subtracting(removed).union(added).sorted())
        return PhotoFields(taken: taken ?? original.taken, location: location ?? original.location,
                           tags: tags, source: source ?? original.source, page: page)
    }
}

public struct ClassifiedPhoto: Identifiable, Equatable, Sendable {
    public let media: Media
    public var id: Int64 { media.id }
    let stamp: PhotoStamp?
    let liveStamp: PhotoStamp?
    public var modified: Date? { liveStamp?.modified }
    public internal(set) var original: PhotoFields
    public var readable: Bool { stamp != nil && stamp == liveStamp }
    public internal(set) var analyzed: Bool
    var overrides: PhotoOverrides

    public var taken: String { overrides.taken ?? original.taken }
    public var fields: PhotoFields { overrides.applying(to: original) }
    public var edited: Bool { overrides != PhotoOverrides() }
}

public struct PhotoFilter: Equatable, Sendable {
    public enum Place: Equatable, Sendable {
        case all, unknown, named(String), near(PhotoLocation)
    }

    public var datePrefix = ""
    public var place = Place.all
    public var tags: Set<String> = []

    public init() {}

    public func matches(_ photo: ClassifiedPhoto) -> Bool {
        let fields = photo.fields
        return matchesDate(fields) && matchesPlace(fields) && tags.isSubset(of: fields.tags)
    }

    private func matchesDate(_ fields: PhotoFields) -> Bool {
        datePrefix.isEmpty || (datePrefix == "未知日期" ? fields.day.isEmpty : fields.day.hasPrefix(datePrefix))
    }

    private func matchesPlace(_ fields: PhotoFields) -> Bool {
        switch place {
        case .all: true
        case .unknown: fields.location.isEmpty
        case .named(let name): fields.location.name == name
        case .near(let center): fields.location.isNear(center)
        }
    }

    public struct Results {
        public fileprivate(set) var total = 0
        public fileprivate(set) var photos: [ClassifiedPhoto] = []
        public fileprivate(set) var days: Set<String> = []
        public fileprivate(set) var names: Set<String> = []
        public fileprivate(set) var tags: Set<String> = []
        public fileprivate(set) var hasUnknownPlace = false
    }

    // A date or place replaces the previous choice. A tag narrows the existing intersection.
    public func results(in photos: [ClassifiedPhoto], members: Set<Int64>?, adding: Bool) -> Results {
        var result = Results()
        for photo in photos {
            if let members, members.contains(photo.id) == adding { continue }
            result.total += 1
            let fields = photo.fields
            guard tags.isSubset(of: fields.tags) else { continue }
            let date = matchesDate(fields), location = matchesPlace(fields)
            if location { result.days.insert(fields.day) }
            if date {
                if fields.location.isEmpty { result.hasUnknownPlace = true }
                if !fields.location.name.isEmpty { result.names.insert(fields.location.name) }
            }
            if date && location {
                result.photos.append(photo)
                result.tags.formUnion(fields.tags)
            }
        }
        return result
    }
}

public struct PhotoEditError: LocalizedError {
    let message: String
    public var errorDescription: String? { message }
}

public struct PhotoEdit: Sendable {
    public enum TimeChange: Sendable {
        case keep, fillDate(String), set(String), shiftMinutes(Int)
    }
    public enum TagChange: Sendable {
        case keep, add([String]), remove([String]), replace([String])
    }
    public var time = TimeChange.keep
    public var location: PhotoLocation?
    public var fillEmptyOnly = true
    public var tags = TagChange.keep
    public var source: String?
    public var page: PhotoSourcePage?
    public var reset = false

    public init() {}

    public func preview(_ photos: [ClassifiedPhoto]) throws -> [PhotoChange] {
        let clock = PhotoClock.timestamp
        switch time {
        case .fillDate(let day) where day.count != 10 || !PhotoClock.valid(day),
             .set(let day) where !PhotoClock.valid(day):
            throw PhotoEditError(message: "请填写有效日期，如 2026-01-31，可带时刻 14:30:00 和时区 +08:00。")
        case .shiftMinutes(let minutes) where !(-52_596_000...52_596_000).contains(minutes):
            throw PhotoEditError(message: "时间偏移不能超过 100 年。")
        default: break
        }
        guard location?.isValid != false else { throw PhotoEditError(message: "纬度应在 ±90 内，经度应在 ±180 内，请同时填写。") }
        if let source, !source.isEmpty, !PhotoFields.validSource(source) {
            throw PhotoEditError(message: "请填写完整的 HTTP 或 HTTPS 来源网址。")
        }
        if let page, photos.count != 1 || page.url != source {
            throw PhotoEditError(message: "网页信息只能用于已确认该网址的单张照片。")
        }
        return try photos.map { photo in
            var next = photo.overrides
            let current = photo.fields
            switch time {
            case .keep: break
            case .fillDate(let day):
                if current.taken.isEmpty { next.taken = day }
            case .set(let value): next.taken = value
            case .shiftMinutes(let minutes):
                if current.taken.count >= 19, let date = clock.date(from: String(current.taken.prefix(19))) {
                    let moved = date.addingTimeInterval(Double(minutes) * 60)
                    let value = clock.string(from: moved) + current.taken.dropFirst(19)
                    guard PhotoClock.valid(value), clock.date(from: String(value.prefix(19))) == moved else {
                        throw PhotoEditError(message: "偏移超出有效日期范围。")
                    }
                    next.taken = value
                }
            }
            if let location, !fillEmptyOnly || current.location.isEmpty { next.location = location }
            if let source {
                if source != current.source || page != nil { next.page = page }
                next.source = source
            }
            switch tags {
            case .keep: break
            case .add(let values):
                next.removed.subtract(values)
                next.added.formUnion(Set(values).subtracting(current.tags))
            case .remove(let values):
                next.added.subtract(values)
                if !next.replaceTags { next.removed.formUnion(Set(values).intersection(photo.original.tags)) }
            case .replace(let values):
                next.replaceTags = true
                next.added = Set(values)
                next.removed = []
            }
            if reset { next = PhotoOverrides() }
            else if next.applying(to: photo.original) == current && !next.replaceTags { next = photo.overrides }
            return PhotoChange(before: photo, overrides: next)
        }
    }
}

public struct PhotoChange: Identifiable, Sendable {
    public let before: ClassifiedPhoto
    let overrides: PhotoOverrides
    public var id: Int64 { before.id }
    public var after: ClassifiedPhoto { applying(to: before) }
    public func applying(to photo: ClassifiedPhoto) -> ClassifiedPhoto {
        var result = photo
        result.overrides = overrides
        return result
    }
    public var changed: Bool { before.overrides != overrides }
    public func refreshed(using photo: ClassifiedPhoto) -> Self {
        var base = photo
        base.overrides = before.overrides
        return Self(before: base, overrides: overrides)
    }
    public var inverse: Self { Self(before: after, overrides: before.overrides) }
}
