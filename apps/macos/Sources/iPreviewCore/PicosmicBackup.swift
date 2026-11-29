import CoreFoundation
import Foundation

public enum PicosmicBackup {
    public static func defaultDatabase(in applicationSupport: URL = .applicationSupportDirectory) -> URL? {
        let file = applicationSupport.appending(path: "picosmic/picosmic.sqlite")
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey]
        guard file.isFileURL, let attributes = try? file.resourceValues(forKeys: keys),
              attributes.isRegularFile == true, attributes.isSymbolicLink != true, hasUnredirectedPath(file)
        else { return nil }
        return file
    }

    public static func normalizeV1(_ data: Data) throws -> Data {
        let parsed: Any
        do {
            parsed = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw Failure.invalid("JSON 无法解析")
        }
        let document = try object(parsed, keys: ["schemaVersion", "exportedAt", "artists", "collections"])
        guard try number(document["schemaVersion"]).doubleValue == 1 else {
            throw Failure.invalid("仅支持 picosmic 备份 V1")
        }
        let exported = try date(document["exportedAt"])
        var tables: [String: [[Any]]] = [
            "sources": [], "media": [], "albums": [], "album_media": [], "source_album_organization": [],
            "tags": [], "source_album_tags": [], "source_album_cover_media": [],
            "video_works": [], "video_work_images": []
        ]
        var sourceIDs: Set<String> = []
        var tagIDs: [String: Int] = [:]
        var mediaIDs: [Reference: Int] = [:]

        for artistValue in try list(document["artists"]) {
            let artist = try object(artistValue, keys: ["sourceId", "displayName", "rootBasename", "albums"])
            let legacySource = try identifier(artist["sourceId"])
            guard sourceIDs.insert(legacySource).inserted else { throw Failure.invalid("来源 ID 重复") }
            let base = try relativePath(artist["rootBasename"])
            guard !base.contains("/") else { throw Failure.invalid("来源应仅含根目录名称") }
            let sourceID = tables["sources", default: []].count + 1
            tables["sources", default: []].append([sourceID, base, "creator", 1, try text(artist["displayName"])])
            var albums: Set<String> = []
            var sourcePaths: Set<String> = []

            for albumValue in try list(artist["albums"]) {
                let album = try object(albumValue, keys: ["relativePath", "name", "rating", "favorite",
                                                          "imageRelativePaths", "tags", "cover"])
                let albumPath = try relativePath(album["relativePath"])
                guard albums.insert(albumPath).inserted else { throw Failure.invalid("来源专辑路径重复") }
                guard let favorite = album["favorite"] as? NSNumber, CFGetTypeID(favorite) == CFBooleanGetTypeID()
                else { throw Failure.invalid("收藏状态无效") }
                let ratingHalf = try rating(album["rating"])
                let albumID = tables["source_album_organization", default: []].count + 1
                tables["source_album_organization", default: []].append([
                    albumID, sourceID, albumPath, favorite.boolValue ? 1 : 0, ratingHalf, try text(album["name"])
                ])
                let reference = Reference(source: legacySource, album: albumPath, image: "")
                for path in try paths(album["imageRelativePaths"], maximum: 100_000) {
                    guard path.hasPrefix(albumPath + "/"), sourcePaths.insert(path).inserted
                    else { throw Failure.invalid("图片路径与专辑归属不符或重复") }
                    let mediaID = tables["media", default: []].count + 1
                    tables["media", default: []].append([mediaID, sourceID, path, "image", 1])
                    mediaIDs[reference.image(path)] = mediaID
                }
                for (index, path) in try coverPaths(album["cover"]).enumerated() {
                    guard let mediaID = mediaIDs[reference.image(path)] else { throw Failure.invalid("封面引用未知图片") }
                    tables["source_album_cover_media", default: []].append([albumID, mediaID, index])
                }

                var seenTags: Set<Int> = []
                for value in try list(album["tags"]) {
                    let name = SourceAlbumTag.names(from: try text(value))
                    guard !name.normalized.isEmpty else { throw Failure.invalid("标签名称无效") }
                    let id: Int
                    if let existing = tagIDs[name.normalized] {
                        id = existing
                    } else {
                        id = tagIDs.count + 1
                        tagIDs[name.normalized] = id
                        tables["tags", default: []].append([id, name.display, name.normalized])
                    }
                    guard seenTags.insert(id).inserted else { throw Failure.invalid("专辑标签重复") }
                    tables["source_album_tags", default: []].append([albumID, id])
                }
            }
        }

        var collections: Set<String> = []
        for value in try list(document["collections"]) {
            let collection = try object(value, keys: ["id", "name", "items"])
            guard collections.insert(try identifier(collection["id"])).inserted else { throw Failure.invalid("合集 ID 重复") }
            let collectionID = collections.count
            tables["albums", default: []].append([collectionID, try text(collection["name"])])
            var seen: Set<Int> = []
            for (position, value) in try list(collection["items"]).enumerated() {
                let item = try object(value, keys: ["sourceId", "albumRelativePath", "imageRelativePath", "position"])
                let reference = Reference(source: try identifier(item["sourceId"]),
                                          album: try relativePath(item["albumRelativePath"]),
                                          image: try relativePath(item["imageRelativePath"]))
                guard try number(item["position"]).doubleValue == Double(position),
                      let mediaID = mediaIDs[reference], seen.insert(mediaID).inserted
                else { throw Failure.invalid("合集条目顺序或图片引用无效") }
                tables["album_media", default: []].append([collectionID, mediaID, position])
            }
        }
        tables["catalog_identity_sequence"] = [["source", sourceIDs.count], ["media", mediaIDs.count]]
        return try JSONSerialization.data(withJSONObject: [
            "format": "ipreview-library", "schemaVersion": 1, "exportedAt": exported, "tables": tables
        ], options: [.sortedKeys])
    }

    private struct Reference: Hashable {
        let source: String
        let album: String
        let imagePath: String

        init(source: String, album: String, image: String) {
            self.source = source
            self.album = album
            imagePath = image
        }

        func image(_ path: String) -> Self { Self(source: source, album: album, image: path) }
    }

    private enum Failure: LocalizedError {
        case invalid(String)

        var errorDescription: String? {
            switch self {
            case .invalid(let reason): "picosmic 备份无效：\(reason)。"
            }
        }
    }

    private static func object(_ value: Any?, keys: Set<String>) throws -> [String: Any] {
        guard let fields = value as? [String: Any], Set(fields.keys) == keys
        else { throw Failure.invalid("字段缺失或包含未知字段") }
        return fields
    }

    private static func list(_ value: Any?) throws -> [Any] {
        guard let entries = value as? [Any] else { throw Failure.invalid("条目列表无效") }
        return entries
    }

    private static func text(_ value: Any?) throws -> String {
        guard let result = value as? String, !result.contains("\0"),
              !result.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { throw Failure.invalid("文本字段无效") }
        return result
    }

    private static func identifier(_ value: Any?) throws -> String {
        let result = try text(value)
        guard result.utf16.count <= 200 else { throw Failure.invalid("标识过长") }
        return result
    }

    private static func number(_ value: Any?) throws -> NSNumber {
        guard let result = value as? NSNumber, CFGetTypeID(result) != CFBooleanGetTypeID(),
              result.doubleValue.isFinite else { throw Failure.invalid("数字字段无效") }
        return result
    }

    private static func rating(_ value: Any?) throws -> Any {
        if value is NSNull { return NSNull() }
        let stars = try number(value).doubleValue
        let half = stars * 2
        guard (0...5).contains(stars), half.rounded() == half else { throw Failure.invalid("评分须为 0 至 5 星、以半星递增") }
        return Int(half)
    }

    private static func date(_ value: Any?) throws -> String {
        let input = try text(value)
        let format = ISO8601DateFormatter()
        format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = format.date(from: input) { return format.string(from: date) }
        format.formatOptions = [.withInternetDateTime]
        guard let date = format.date(from: input) else { throw Failure.invalid("导出日期无效") }
        format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return format.string(from: date)
    }

    private static func relativePath(_ value: Any?) throws -> String {
        let result = try text(value)
        let drive = result.utf8.prefix(2)
        let drivePrefix = drive.count == 2 && drive.last == 58 &&
            drive.first.map { (65...90).contains($0) || (97...122).contains($0) } == true
        guard !result.contains("\\"), !drivePrefix,
              !result.split(separator: "/", omittingEmptySubsequences: false).contains(where: {
                  $0.isEmpty || $0 == "." || $0 == ".."
              }) else { throw Failure.invalid("路径必须为安全的相对路径") }
        return result
    }

    private static func paths(_ value: Any?, maximum: Int) throws -> [String] {
        let entries = try list(value)
        guard entries.count <= maximum else { throw Failure.invalid("图片数量超过限制") }
        let paths = try entries.map(relativePath)
        guard Set(paths).count == paths.count else { throw Failure.invalid("图片路径重复") }
        return paths
    }

    private static func coverPaths(_ value: Any?) throws -> [String] {
        let cover = try object(value, keys: ["mode", "imageRelativePaths"])
        let coverPaths = try paths(cover["imageRelativePaths"], maximum: 4)
        switch (try text(cover["mode"]), coverPaths.count) {
        case ("natural", 0), ("single", 1), ("collage", 2...4): return coverPaths
        default: throw Failure.invalid("封面模式与图片数量不符")
        }
    }
}
