import Foundation
import ImageIO
import SQLite3
import Vision

struct PhotoStamp: Codable, Equatable, Sendable {
    let device: dev_t
    let inode: ino_t
    let size: off_t
    let seconds: Int
    let nanoseconds: Int
    var modified: Date { Date(timeIntervalSince1970: Double(seconds) + Double(nanoseconds) / 1_000_000_000) }

    init?(_ url: URL) {
        guard case let .file(device, inode, size, seconds, nanoseconds, _, _) = SourceFileStamp(at: url.path) else { return nil }
        self.device = device
        self.inode = inode
        self.size = size
        self.seconds = seconds
        self.nanoseconds = nanoseconds
    }
}

private struct PhotoMetadata: Codable, Equatable, Sendable {
    var stamp: PhotoStamp
    var fields: PhotoFields
    var analyzed = false

    static func read(_ url: URL, stamp: PhotoStamp) -> Self? {
        guard let image = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any] else { return nil }
        var fields = PhotoFields()
        if let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any],
           let raw = exif[kCGImagePropertyExifDateTimeOriginal] as? String {
            let value = raw.prefix(10).replacingOccurrences(of: ":", with: "-") + raw.dropFirst(10)
            if PhotoClock.valid(value), !value.isEmpty {
                fields.taken = value
                if let offset = exif[kCGImagePropertyExifOffsetTimeOriginal] as? String,
                   value.count == 19, PhotoClock.validOffset(offset) {
                    fields.taken += " " + offset
                }
            }
        }
        if let gps = properties[kCGImagePropertyGPSDictionary] as? [CFString: Any],
           let lat = gps[kCGImagePropertyGPSLatitude] as? Double,
           let lon = gps[kCGImagePropertyGPSLongitude] as? Double,
           let ns = gps[kCGImagePropertyGPSLatitudeRef] as? String, ["N", "S"].contains(ns),
           let ew = gps[kCGImagePropertyGPSLongitudeRef] as? String, ["E", "W"].contains(ew),
           (0...90).contains(lat), (0...180).contains(lon) {
            fields.location.latitude = ns == "S" ? -lat : lat
            fields.location.longitude = ew == "W" ? -lon : lon
        }
        let iptc = properties[kCGImagePropertyIPTCDictionary] as? [CFString: Any]
        var links = [iptc?[kCGImagePropertyIPTCSource] as? String]
        if let metadata = CGImageSourceCopyMetadataAtIndex(image, 0, nil) {
            for path in ["dc:source", "photoshop:Source"] {
                links.append(CGImageMetadataCopyStringValueWithPath(metadata, nil, path as CFString) as String?)
            }
        }
        fields.source = links.compactMap { $0 }.first(where: PhotoFields.validSource) ?? ""
        return Self(stamp: stamp, fields: fields)
    }
}

private enum PhotoReader {
    static func read(_ media: Media, cached: PhotoMetadata?) async -> (PhotoMetadata?, PhotoStamp?) {
        guard let url = try? media.readableURL(), let stamp = PhotoStamp(url) else { return (cached, nil) }
        if let cached, cached.stamp == stamp { return (cached, stamp) }
        let info = autoreleasepool { PhotoMetadata.read(url, stamp: stamp) }
        // An unreadable replacement must not inherit the old image's location or automatic tags.
        return (info, stamp)
    }

    static func classify(_ photo: ClassifiedPhoto) async throws -> [String] {
        let url = try photo.media.readableURL()
        guard PhotoStamp(url) == photo.stamp, let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 512,
            ] as CFDictionary) else { throw FileError.unavailable }
        let request = VNClassifyImageRequest()
        request.preferBackgroundProcessing = true
        try VNImageRequestHandler(cgImage: thumbnail).perform([request])
        let names = ["cat": "猫", "dog": "狗", "beach": "海滩", "sky": "天空", "mountain": "山",
                     "food": "食物", "flower": "花", "tree": "树", "screenshot": "截图", "ocean": "海洋",
                     "outdoor": "户外", "indoor": "室内", "art": "艺术", "decoration": "装饰",
                     "moon": "月亮", "celestial_body": "天体", "polka_dots": "波点", "landscape": "风景",
                     "building": "建筑", "city": "城市", "plant": "植物", "nature": "自然", "car": "汽车",
                     "bird": "鸟", "sunset": "日落", "person": "人物", "water": "水", "animal": "动物"]
        return Array(Set((request.results ?? []).filter { $0.confidence >= 0.4 }.prefix(5).map {
            names[$0.identifier] ?? $0.identifier.replacingOccurrences(of: "_", with: " ")
        })).sorted()
    }
}

private func photoJSON(_ value: some Encodable) throws -> SQLiteValue {
    .text(String(decoding: try JSONEncoder().encode(value), as: UTF8.self))
}

extension Database {
    func photoCorrections() throws -> [String: PhotoOverrides]? {
        let rows = try select("SELECT media_id, corrections FROM photo_index WHERE corrections IS NOT NULL") {
            (textColumn($0, 0), textColumn($0, 1))
        }
        if rows.isEmpty { return nil }
        return try Dictionary(uniqueKeysWithValues: rows).mapValues {
            try JSONDecoder().decode(PhotoOverrides.self, from: Data($0.utf8))
        }
    }

    func setPhotoCorrections(_ values: [Int64: PhotoOverrides]) throws {
        try repeated("""
            INSERT INTO photo_index(media_id, corrections) VALUES (?, ?)
            ON CONFLICT(media_id) DO UPDATE SET corrections = excluded.corrections
            """, bindings: try values.map { key, value in
                [.integer(key), value == PhotoOverrides() ? .null : try photoJSON(value)]
            })
    }
}

extension Catalog {
    private func cachedPhoto(_ id: Int64) throws -> (PhotoMetadata?, PhotoOverrides) {
        let row = try database.select("SELECT metadata, corrections FROM photo_index WHERE media_id = ?", [.integer(id)]) {
            (textColumn($0, 0), textColumn($0, 1))
        }.first
        guard let row else { return (nil, PhotoOverrides()) }
        let decoder = JSONDecoder()
        let edits = row.1.isEmpty ? PhotoOverrides() : try decoder.decode(PhotoOverrides.self, from: Data(row.1.utf8))
        guard !row.0.isEmpty else { return (nil, edits) }
        do {
            return (try decoder.decode(PhotoMetadata.self, from: Data(row.0.utf8)), edits)
        } catch is DecodingError {
            // An obsolete cache stamp can be rebuilt. User corrections must always decode independently.
            return (nil, edits)
        }
    }

    private func cachePhotos(_ rows: [[SQLiteValue]]) throws {
        guard !rows.isEmpty else { return }
        try database.transaction {
            try database.repeated("""
                INSERT INTO photo_index(media_id, metadata) VALUES (?, ?)
                ON CONFLICT(media_id) DO UPDATE SET metadata = excluded.metadata
                """, bindings: rows)
        }
    }

    public func indexPhotos(_ media: [Media]) async throws -> [ClassifiedPhoto] {
        var photos: [ClassifiedPhoto] = []
        var updates: [[SQLiteValue]] = []
        for item in media where item.kind == .image {
            try Task.checkCancellation()
            let (cached, overrides) = try cachedPhoto(item.id)
            let (info, live) = await PhotoReader.read(item, cached: cached)
            if info != cached { updates.append([.integer(item.id), try info.map(photoJSON) ?? .null]) }
            photos.append(ClassifiedPhoto(media: item, stamp: info?.stamp, liveStamp: live,
                                          original: info?.fields ?? PhotoFields(), analyzed: info?.analyzed ?? false,
                                          overrides: overrides))
        }
        try cachePhotos(updates)
        return photos
    }

    public func classifyPhotos(_ photos: [ClassifiedPhoto]) async throws -> (updates: [ClassifiedPhoto], failures: [String]) {
        var rows: [[SQLiteValue]] = []
        var updates: [ClassifiedPhoto] = []
        var failures: [String] = []
        for var photo in photos where !photo.analyzed && photo.readable {
            try Task.checkCancellation()
            guard let stamp = photo.stamp else { continue }
            do {
                photo.original.tags = try await PhotoReader.classify(photo)
            } catch {
                failures.append("\(photo.media.name) · \(error.localizedDescription)")
                continue
            }
            photo.analyzed = true
            let info = PhotoMetadata(stamp: stamp, fields: photo.original, analyzed: true)
            rows.append([.integer(photo.id), try photoJSON(info)])
            updates.append(photo)
        }
        try Task.checkCancellation()
        try cachePhotos(rows)
        return (updates, failures)
    }

    public func savePhotoChanges(_ changes: [PhotoChange]) throws {
        try database.transaction {
            var values: [Int64: PhotoOverrides] = [:]
            for change in changes where change.changed {
                let (cached, current) = try cachedPhoto(change.id)
                let before = change.before
                let live = (try? before.media.readableURL()).flatMap(PhotoStamp.init)
                guard current == before.overrides, cached?.stamp == before.stamp,
                      live == before.liveStamp else {
                    throw PhotoEditError(message: "照片信息已变化，请重新打开照片分类后再试。")
                }
                values[change.id] = change.overrides
            }
            try database.setPhotoCorrections(values)
        }
    }
}
