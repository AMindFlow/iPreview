import Foundation
import SQLite3

public struct SourceReconnectPlan: Identifiable, Sendable {
    public var id: Int64 { source.id }
    public let source: Source
    public let directory: URL
    public let matchingCount: Int
    public let missingPaths: [String]
    let scannedPaths: Set<String>
    let rootIdentity: String
    let version: Int64
}

public struct SourceCleanupPlan: Identifiable, Sendable, Equatable {
    public var id: Int64 { source.id }
    public let source: Source
    public let paths: [String]
    public let collectionReferences: Int
    public let coverReferences: Int
    public let photoCorrections: Int
    public let personReferences: Int
    let mediaIDs: [Int64]
    let rootIdentity: String
    let version: Int64
}

extension Catalog {
    public func previewReconnect(_ source: Source, to selected: URL) throws -> SourceReconnectPlan {
        let version = try scanVersion(for: source.id)
        let root = try SourceScanner.validatedRoot(selected, dataDirectory: directory)
        try checkReconnectRoot(root, source: source)
        let identity = try SourceScanner.rootIdentity(root)
        let scan = try scanComplete(source, at: root)
        guard try SourceScanner.rootIdentity(root) == identity else { throw SourceRenameError.staleScan }
        let paths = Set(scan.entries.map(\.relativePath))
        let indexed = try indexedPaths(source.id).map(\.path)
        let missing = indexed.filter { !paths.contains($0) }
        return SourceReconnectPlan(source: source, directory: root, matchingCount: indexed.count - missing.count,
                                   missingPaths: missing, scannedPaths: paths, rootIdentity: identity, version: version)
    }

    public func reconnect(_ plan: SourceReconnectPlan) throws -> SourceScanSummary {
        let identity = try SourceScanner.rootIdentity(plan.directory)
        guard identity == plan.rootIdentity else { throw SourceRenameError.staleScan }
        let scan = try scanComplete(plan.source, at: plan.directory)
        guard Set(scan.entries.map(\.relativePath)) == plan.scannedPaths else { throw SourceRenameError.staleScan }
        try database.transaction {
            guard try scanVersion(for: plan.source.id) == plan.version,
                  try SourceScanner.rootIdentity(plan.directory) == identity else { throw SourceRenameError.staleScan }
            try checkReconnectRoot(plan.directory, source: plan.source)
            try database.execute("UPDATE sources SET path = ?, available = 1 WHERE id = ?",
                                 [.text(plan.directory.path), .integer(plan.source.id)])
            try replaceMedia(sourceID: plan.source.id, entries: scan.entries)
        }
        return scan.summary
    }

    public func previewCleanup(_ source: Source) throws -> SourceCleanupPlan {
        try inspectCleanup(source).plan
    }

    private func inspectCleanup(_ source: Source) throws -> (plan: SourceCleanupPlan, scan: SourceScan) {
        let version = try scanVersion(for: source.id)
        guard source.isAvailable else { throw ScanError.inaccessibleRoot(source.name) }
        try checkRegisteredSource(source)
        let identity = try SourceScanner.rootIdentity(source.url)
        let scan = try scanComplete(source, at: source.url)
        let indexedPaths = try indexedPaths(source.id)
        let scannedPaths = Set(scan.entries.map(\.relativePath))
        let missing = try indexedPaths.filter { item in
            guard !scannedPaths.contains(item.path) else { return false }
            return try SourceScanner.confirmedMissing(item.path, in: source)
        }
        guard try SourceScanner.rootIdentity(source.url) == identity else { throw SourceRenameError.staleScan }
        let ids = Set(missing.map(\.id))
        let collectionReferences = try referenceCount(
            "SELECT album_media.media_id FROM album_media JOIN media ON media.id = album_media.media_id WHERE media.source_id = ?",
            in: source, to: ids)
        let coverReferences = try referenceCount(
            "SELECT cover.media_id FROM source_album_cover_media AS cover JOIN media ON media.id = cover.media_id WHERE media.source_id = ?",
            in: source, to: ids)
        let corrections = try referenceCount(
            "SELECT p.media_id FROM photo_index p JOIN media m ON m.id = p.media_id WHERE m.source_id = ? AND p.corrections IS NOT NULL",
            in: source, to: ids)
        let people = try referenceCount(
            "SELECT f.media_id FROM photo_faces f JOIN media m ON m.id = f.media_id WHERE m.source_id = ?",
            in: source, to: ids)
        let plan = SourceCleanupPlan(source: source, paths: missing.map(\.path), collectionReferences: collectionReferences,
                                     coverReferences: coverReferences, photoCorrections: corrections,
                                     personReferences: people, mediaIDs: missing.map(\.id),
                                     rootIdentity: identity, version: version)
        return (plan, scan)
    }

    public func cleanMissing(_ plan: SourceCleanupPlan) throws {
        let (latest, scan) = try inspectCleanup(plan.source)
        guard latest == plan else { throw SourceRenameError.staleScan }
        try database.transaction {
            guard try scanVersion(for: plan.source.id) == plan.version,
                  try SourceScanner.rootIdentity(plan.source.url) == plan.rootIdentity else {
                throw SourceRenameError.staleScan
            }
            var bindings: [[SQLiteValue]] = []
            for (id, path) in zip(plan.mediaIDs, plan.paths) {
                guard try SourceScanner.confirmedMissing(path, in: plan.source) else { throw SourceRenameError.staleScan }
                bindings.append([.integer(id)])
            }
            try replaceMedia(sourceID: plan.source.id, entries: scan.entries)
            try database.repeated("DELETE FROM album_media WHERE media_id = ?", bindings: bindings)
            try database.repeated("DELETE FROM source_album_cover_media WHERE media_id = ?", bindings: bindings)
            try database.repeated("DELETE FROM media WHERE id = ?", bindings: bindings)
        }
    }

    private func indexedPaths(_ source: Int64) throws -> [(id: Int64, path: String)] {
        try database.select("SELECT id, relative_path FROM media WHERE source_id = ? ORDER BY relative_path",
                            [.integer(source)]) { (sqlite3_column_int64($0, 0), textColumn($0, 1)) }
    }

    private func referenceCount(_ query: String, in source: Source, to ids: Set<Int64>) throws -> Int {
        try database.select(query, [.integer(source.id)]) { sqlite3_column_int64($0, 0) }.filter(ids.contains).count
    }

    private func checkRegisteredSource(_ source: Source) throws {
        let row = try database.select("SELECT path, layout FROM sources WHERE id = ?", [.integer(source.id)]) {
            (path: textColumn($0, 0), layout: textColumn($0, 1))
        }.first
        guard row?.path == source.path, row?.layout == source.layout.rawValue else { throw SourceRenameError.staleScan }
    }

    private func checkReconnectRoot(_ root: URL, source: Source) throws {
        try checkRegisteredSource(source)
        try SourceRename(database: database).blockImport(path: root.path)
        let otherPaths = try database.select("SELECT path FROM sources WHERE id != ?", [.integer(source.id)]) { textColumn($0, 0) }
        try rejectDuplicateRoot(root, registeredPaths: otherPaths)
    }

    func rejectDuplicateRoot(_ root: URL, registeredPaths: [String]) throws {
        let identity = try SourceScanner.rootIdentity(root)
        for path in registeredPaths {
            let other = URL(fileURLWithPath: path, isDirectory: true)
            if root.path == other.path || (try? SourceScanner.rootIdentity(other)) == identity {
                throw ScanError.duplicateSource
            }
        }
    }

    private func scanComplete(_ source: Source, at root: URL) throws -> SourceScan {
        let target = Source(id: source.id, path: root.path, layout: source.layout, isAvailable: true,
                            displayName: source.displayName)
        let scan = try SourceScanner.scan(target)
        if let firstIssue = scan.summary.issues.first {
            throw ScanError.incomplete(path: firstIssue.path, reason: firstIssue.reason)
        }
        return scan
    }
}
