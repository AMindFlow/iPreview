import Foundation
import SQLite3

public enum LibraryBackupError: LocalizedError {
    case invalid(String)
    case nonempty
    case unsafeFolder
    case overlappingFolders
    case protectedDestination
    case unmapped
    case changed

    public var errorDescription: String? {
        switch self {
        case .invalid(let detail): "无法读取资料库备份。\(detail)"
        case .nonempty: "请在空资料库中恢复组织备份。"
        case .unsafeFolder: "请选择可读取的本地文件夹，且路径不能重定向或包含资料库目录。"
        case .overlappingFolders: "不同来源应映射到彼此独立的文件夹。"
        case .protectedDestination: "请将备份保存到媒体源和当前资料库目录之外。"
        case .unmapped: "请为每个来源选择文件夹。"
        case .changed: "文件匹配结果已变化，请刷新恢复预览后再确认。"
        }
    }
}

private enum BackupValue: Codable, Sendable, Equatable {
    case number(Int64)
    case text(String)
    case null

    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        if value.decodeNil() {
            self = .null
        } else if let number = try? value.decode(Int64.self) {
            self = .number(number)
        } else {
            self = .text(try value.decode(String.self))
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .number(let value): try container.encode(value)
        case .text(let value): try container.encode(value)
        case .null: try container.encodeNil()
        }
    }

    var number: Int64 {
        guard case .number(let value) = self else { preconditionFailure("Unvalidated backup integer") }
        return value
    }

    var text: String {
        guard case .text(let value) = self else { preconditionFailure("Unvalidated backup text") }
        return value
    }

    var nullableText: String? {
        self == .null ? nil : text
    }

    var sql: SQLiteValue {
        switch self {
        case .number(let value): .integer(value)
        case .text(let value): .text(value)
        case .null: .null
        }
    }

    init(row: OpaquePointer, column: Int32) {
        switch sqlite3_column_type(row, column) {
        case SQLITE_INTEGER: self = .number(sqlite3_column_int64(row, column))
        case SQLITE_TEXT: self = .text(textColumn(row, column))
        default: self = .null
        }
    }
}

private enum BackupTable: String, CaseIterable {
    case sources, media, albums, album_media, source_album_organization, tags
    case source_album_tags, source_album_cover_media, video_works, video_work_images, catalog_identity_sequence

    var columns: String {
        switch self {
        case .sources: "id,path,layout,available,display_name"
        case .media: "id,source_id,relative_path,kind,available"
        case .albums: "id,name"
        case .album_media: "album_id,media_id,position"
        case .source_album_organization: "id,source_id,album_path,favorite,rating_half,display_name"
        case .tags: "id,name,normalized_name"
        case .source_album_tags: "source_album_id,tag_id"
        case .source_album_cover_media: "source_album_id,media_id,position"
        case .video_works: "video_id,structure"
        case .video_work_images: "video_id,role,set_position,position,media_id"
        case .catalog_identity_sequence: "entity,last_id"
        }
    }

    var order: String {
        switch self {
        case .album_media: "album_id,position,media_id"
        case .source_album_tags: "source_album_id,tag_id"
        case .source_album_cover_media: "source_album_id,position"
        case .video_works: "video_id"
        case .video_work_images: "video_id,role,set_position,position"
        case .catalog_identity_sequence: "entity"
        default: "id"
        }
    }

    enum Field {
        case id, count, flag, rating, text, displayName, basename, relativePath, albumPath, layout, kind, work, role, sequence

        func accepts(_ value: BackupValue) -> Bool {
            switch (self, value) {
            case (.id, .number(let n)): n > 0
            case (.count, .number(let n)): n >= 0
            case (.flag, .number(let n)): n == 0 || n == 1
            case (.rating, .number(let n)): (0...10).contains(n)
            case (.rating, .null), (.displayName, .null): true
            case (.text, .text(let value)), (.displayName, .text(let value)):
                !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !value.contains("\0")
            case (.basename, .text(let value)): validComponent(value)
            case (.relativePath, .text(let value)): value.components(separatedBy: "/").allSatisfy(validComponent)
            case (.albumPath, .text(let value)): value.isEmpty || value.components(separatedBy: "/").allSatisfy(validComponent)
            case (.layout, .text(let value)): Layout(rawValue: value) != nil
            case (.kind, .text(let value)): MediaKind(rawValue: value) != nil
            case (.work, .text(let value)): value == "complete" || value == "compact"
            case (.role, .text(let value)): value == "cover" || value == "photo" || value == "sample"
            case (.sequence, .text(let value)): value == "source" || value == "media"
            default: false
            }
        }

        private func validComponent(_ value: String) -> Bool {
            !value.isEmpty && value != "." && value != ".." && !value.contains("/") && !value.contains("\0")
        }
    }

    var fields: [Field] {
        switch self {
        case .sources: [.id, .basename, .layout, .flag, .displayName]
        case .media: [.id, .id, .relativePath, .kind, .flag]
        case .albums: [.id, .text]
        case .album_media: [.id, .id, .count]
        case .source_album_organization: [.id, .id, .albumPath, .flag, .rating, .displayName]
        case .tags: [.id, .text, .text]
        case .source_album_tags: [.id, .id]
        case .source_album_cover_media: [.id, .id, .count]
        case .video_works: [.id, .work]
        case .video_work_images: [.id, .role, .count, .count, .id]
        case .catalog_identity_sequence: [.sequence, .count]
        }
    }
}

public struct PortableLibraryBackup: Sendable {
    private struct Payload: Codable, Sendable {
        let format: String
        let schemaVersion: Int
        let exportedAt: String
        let tables: [String: [[BackupValue]]]
        let photoCorrections: [String: PhotoOverrides]?
    }

    private let payload: Payload

    public struct SourceMapping: Sendable, Identifiable {
        public let id: Int64
        public let name: String
        public let displayName: String?
        public let mediaCount: Int
    }

    public var sources: [SourceMapping] {
        let counts = Dictionary(grouping: rows(.media), by: { $0[1].number }).mapValues(\.count)
        return rows(.sources).map { row in
            SourceMapping(id: row[0].number, name: row[1].text, displayName: row[4].nullableText,
                          mediaCount: counts[row[0].number, default: 0])
        }
    }

    fileprivate init(database: Database) throws {
        var tables: [String: [[BackupValue]]] = [:]
        for table in BackupTable.allCases {
            let values = try database.select("SELECT \(table.columns) FROM \(table.rawValue) ORDER BY \(table.order)") { row in
                table.fields.indices.map { BackupValue(row: row, column: Int32($0)) }
            }
            tables[table.rawValue] = table == .sources ? values.map { row in
                var portable = row
                portable[1] = .text(URL(fileURLWithPath: row[1].text, isDirectory: true).lastPathComponent)
                return portable
            } : values
        }
        payload = Payload(format: "ipreview-library", schemaVersion: 1,
                          exportedAt: ISO8601DateFormatter().string(from: Date()), tables: tables,
                          photoCorrections: try database.photoCorrections())
        try validate()
    }

    init(native data: Data) throws {
        payload = try JSONDecoder().decode(Payload.self, from: data)
        try validate()
    }

    public static func load(_ url: URL) throws -> Self {
        let bytes = try Data(contentsOf: url, options: .mappedIfSafe)
        let header = try JSONSerialization.jsonObject(with: bytes) as? [String: Any]
        if let header, !header.keys.contains("format"), header["schemaVersion"] as? Int == 1 {
            return try Self(native: PicosmicBackup.normalizeV1(bytes))
        }
        return try Self(native: bytes)
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(payload)
    }

    private func validate() throws {
        guard payload.format == "ipreview-library", payload.schemaVersion == 1 else {
            throw LibraryBackupError.invalid("此文件的格式或版本不受支持。")
        }
        let timestamp = ISO8601DateFormatter()
        if timestamp.date(from: payload.exportedAt) == nil {
            timestamp.formatOptions.insert(.withFractionalSeconds)
            guard timestamp.date(from: payload.exportedAt) != nil else {
                throw LibraryBackupError.invalid("导出时间无效。")
            }
        }
        guard Set(payload.tables.keys) == Set(BackupTable.allCases.map(\.rawValue)) else {
            throw LibraryBackupError.invalid("备份表缺失或格式无效。")
        }
        for table in BackupTable.allCases {
            guard rows(table).allSatisfy({ row in
                row.count == table.fields.count && zip(table.fields, row).allSatisfy { $0.accepts($1) }
            }) else { throw LibraryBackupError.invalid("表 \(table.rawValue) 包含无效数据。") }
        }
        for table in [BackupTable.sources, .media, .albums, .source_album_organization, .tags] {
            let ids = rows(table).map { $0[0].number }
            guard Set(ids).count == ids.count else { throw LibraryBackupError.invalid("表 \(table.rawValue) 包含重复标识。") }
        }
        let entities = rows(.catalog_identity_sequence).map { $0[0].text }
        guard entities.count == 2, Set(entities) == ["source", "media"] else {
            throw LibraryBackupError.invalid("媒体标识序列无效。")
        }
        if let corrections = payload.photoCorrections {
            let images = Set(rows(.media).filter { $0[3].text == "image" }.map { String($0[0].number) })
            guard corrections.allSatisfy({ images.contains($0.key) && $0.value.isValid }) else {
                throw LibraryBackupError.invalid("照片修正包含无效字段或媒体引用。")
            }
        }
        try validateVideoWorks()
    }

    fileprivate var corrections: [Int64: PhotoOverrides] {
        Dictionary(uniqueKeysWithValues: (payload.photoCorrections ?? [:]).map { (Int64($0.key)!, $0.value) })
    }

    private func validateVideoWorks() throws {
        let mediaByID = Dictionary(uniqueKeysWithValues: rows(.media).map { ($0[0].number, $0) })
        let works = rows(.video_works)
        let videoIDs = Set(works.map { $0[0].number })
        let images = Dictionary(grouping: rows(.video_work_images), by: { $0[0].number })
        guard works.count == videoIDs.count, Set(images.keys).isSubset(of: videoIDs) else {
            throw LibraryBackupError.invalid("视频作品引用无效。")
        }
        for work in works {
            let id = work[0].number
            guard let video = mediaByID[id], video[3].text == "video" else {
                throw LibraryBackupError.invalid("视频作品缺少有效视频。")
            }
            let compact = work[1].text == "compact"
            let root = (video[2].text as NSString).deletingLastPathComponent
            let related = images[id, default: []]
            let photos = related.filter { $0[1].text == "photo" }
            let photoSets = Set(photos.map { $0[2].number })
            func isRootImage(_ path: String) -> Bool {
                compact && (path as NSString).deletingLastPathComponent.utf8.elementsEqual(root.utf8)
            }
            let coverOnly = compact && related.count == 1 && related[0][1].text == "sample"
            guard coverOnly || !photoSets.isEmpty else {
                throw LibraryBackupError.invalid("视频作品的样张或图册无效。")
            }
            guard related.allSatisfy({ image in
                guard let media = mediaByID[image[4].number], media[3].text == "image", media[1] == video[1] else {
                    return false
                }
                let path = media[2].text
                if image[1].text == "sample" { return !coverOnly || isRootImage(path) }
                return (path.contains("/") || isRootImage(path)) && photoSets.contains(image[2].number)
            }) else { throw LibraryBackupError.invalid("视频作品的样张或图册无效。") }

            let rootPhotos = photos.filter { isRootImage(mediaByID[$0[4].number]![2].text) }
            if let first = rootPhotos.first {
                let sameSet = photos.filter { $0[2].number == first[2].number }
                guard rootPhotos.count > 1, rootPhotos == sameSet else {
                    throw LibraryBackupError.invalid("同层图片册必须含有至少两张同层图片。")
                }
            }
        }
    }

    fileprivate func rows(_ table: BackupTable) -> [[BackupValue]] {
        payload.tables[table.rawValue]!
    }
}

public struct LibraryRestorePreview: Equatable, Sendable {
    public struct Match: Identifiable, Equatable, Sendable {
        public let id: Int64
        public let folder: URL?
        public let matching: [String]
        public let missing: [String]
    }

    public struct Collection: Identifiable, Equatable, Sendable {
        public let id: Int64
        public let name: String
        public let matching: Int
        public let missing: Int
    }

    public let sources: [Match]
    public let collections: [Collection]
    fileprivate let presentMediaIDs: Set<Int64>
}

extension PortableLibraryBackup {
    public func preview(mappings: [Int64: URL], dataDirectory: URL) throws -> LibraryRestorePreview {
        let sourceRows = rows(.sources)
        let groups = Dictionary(grouping: rows(.media), by: { $0[1].number })
        let sourceIDs = Set(sourceRows.map { $0[0].number })
        guard Set(groups.keys).isSubset(of: sourceIDs), Set(mappings.keys).isSubset(of: sourceIDs) else {
            throw LibraryBackupError.invalid("来源引用无效。")
        }
        let dataPath = dataDirectory.standardizedFileURL.resolvingSymlinksInPath().path
        var roots: [(path: String, caseSensitive: Bool)] = []
        var present = Set<Int64>()
        let sources = try sourceRows.map { row in
            let id = row[0].number
            let entries = groups[id, default: []]
            guard let selected = mappings[id] else {
                return LibraryRestorePreview.Match(id: id, folder: nil, matching: [],
                                                   missing: entries.map { $0[2].text })
            }
            guard selected.isFileURL else { throw LibraryBackupError.unsafeFolder }
            let folder = selected.standardizedFileURL
            let path = folder.path
            let properties = try? folder.resourceValues(forKeys: [.volumeIsLocalKey, .volumeSupportsCaseSensitiveNamesKey])
            let caseSensitive = properties?.volumeSupportsCaseSensitiveNames ?? true
            let source = Source(id: id, path: path, layout: Layout(rawValue: row[2].text)!, isAvailable: true)
            guard properties?.volumeIsLocal == true, path != "/",
                  !Self.overlaps(dataPath, path, caseSensitive: caseSensitive),
                  SourceScanner.isRootAvailable(source) else { throw LibraryBackupError.unsafeFolder }
            guard !roots.contains(where: { Self.overlaps($0.path, path, caseSensitive: $0.caseSensitive && caseSensitive) }) else {
                throw LibraryBackupError.overlappingFolders
            }
            roots.append((path, caseSensitive))

            var matching: [String] = []
            var missing: [String] = []
            for item in entries {
                try Task.checkCancellation()
                let file = Media(id: item[0].number, source: source, relativePath: item[2].text,
                                 kind: MediaKind(rawValue: item[3].text)!, existsInSource: true)
                if let url = try? file.readableURL(), FileManager.default.isReadableFile(atPath: url.path) {
                    present.insert(file.id)
                    matching.append(file.relativePath)
                } else {
                    missing.append(file.relativePath)
                }
            }
            return LibraryRestorePreview.Match(id: id, folder: folder, matching: matching, missing: missing)
        }
        let albums = rows(.albums)
        let albumIDs = Set(albums.map { $0[0].number })
        let mediaIDs = Set(rows(.media).map { $0[0].number })
        let members = rows(.album_media)
        guard members.allSatisfy({ albumIDs.contains($0[0].number) && mediaIDs.contains($0[1].number) }) else {
            throw LibraryBackupError.invalid("合集包含无效的媒体引用。")
        }
        let grouped = Dictionary(grouping: members, by: { $0[0].number })
        let collections = albums.map { row in
            let references = grouped[row[0].number, default: []]
            let matching = references.count { present.contains($0[1].number) }
            return LibraryRestorePreview.Collection(id: row[0].number, name: row[1].text,
                                                     matching: matching, missing: references.count - matching)
        }
        return LibraryRestorePreview(sources: sources, collections: collections, presentMediaIDs: present)
    }

    private static func overlaps(_ lhs: String, _ rhs: String, caseSensitive: Bool) -> Bool {
        let lhs = caseSensitive ? lhs : lhs.lowercased()
        let rhs = caseSensitive ? rhs : rhs.lowercased()
        return lhs == rhs || lhs.hasPrefix(rhs + "/") || rhs.hasPrefix(lhs + "/")
    }
}

extension Catalog {
    public func portableBackup() throws -> PortableLibraryBackup {
        try database.transaction(write: false) { try PortableLibraryBackup(database: database) }
    }

    public func backupSourceFolders() throws -> [URL] {
        try database.select("SELECT path FROM sources") { row in
            URL(fileURLWithPath: textColumn(row, 0), isDirectory: true)
        }
    }

    public func canRestorePortableBackup() throws -> Bool {
        let tables = ["sources", "media", "albums", "source_album_organization", "tags", "pending_rename"]
        let query = tables.map { "SELECT 1 FROM \($0)" }.joined(separator: " UNION ALL ")
        return try database.select(query + " LIMIT 1") { _ in true }.isEmpty
    }

    public func restorePortableBackup(_ backup: PortableLibraryBackup, preview: LibraryRestorePreview,
                                      dataDirectory: URL) throws {
        let roots = Dictionary(uniqueKeysWithValues: preview.sources.compactMap { source in
            source.folder.map { (source.id, $0) }
        })
        guard roots.count == backup.sources.count else { throw LibraryBackupError.unmapped }
        guard try backup.preview(mappings: roots, dataDirectory: dataDirectory) == preview else {
            throw LibraryBackupError.changed
        }
        try database.transaction {
            guard try canRestorePortableBackup() else { throw LibraryBackupError.nonempty }
            for table in BackupTable.allCases {
                let bindings = backup.rows(table).map { row -> [SQLiteValue] in
                    var values = row.map(\.sql)
                    if table == .sources {
                        let root = roots[row[0].number]!
                        values[1] = .text(root.path)
                        values[3] = .integer(1)
                        if row[4] == .null, row[1].text != root.lastPathComponent {
                            values[4] = .text(row[1].text)
                        }
                    } else if table == .media {
                        values[4] = .integer(preview.presentMediaIDs.contains(row[0].number) ? 1 : 0)
                    }
                    return values
                }
                let placeholders = table.fields.map { _ in "?" }.joined(separator: ",")
                let update = table == .catalog_identity_sequence
                    ? " ON CONFLICT(entity) DO UPDATE SET last_id = MAX(last_id, excluded.last_id)" : ""
                try database.repeated("INSERT INTO \(table.rawValue) (\(table.columns)) VALUES (\(placeholders))\(update)",
                                      bindings: bindings)
            }
            try database.setPhotoCorrections(backup.corrections)
        }
        operationHistory = WorkspaceOperationHistory()
    }
}
