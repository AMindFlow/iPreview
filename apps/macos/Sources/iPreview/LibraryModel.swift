import Foundation
import Observation
import iPreviewCore

@MainActor
@Observable
final class LibraryModel {
    private var catalog: Catalog?
    private(set) var isWorking = false
    private(set) var canUndoSourceOperation = false
    private(set) var snapshot = LibrarySnapshot.empty
    private(set) var sourceAlbumKeys: Set<SourceAlbumKey> = []
    private(set) var sourceAlbumIndex = SourceAlbumIndex.empty
    private(set) var searchIndex = SearchIndex(media: [])
    private(set) var revision = 0
    private(set) var scanSummaries: [Int64: SourceScanSummary] = [:]
    var error: String?
    var inspection: SourceInspection?
    var compatibilityNotice: CatalogCompatibilityError?
    private(set) var backupSettings = LibraryBackupSettings()
    private(set) var automaticBackupNotice: String?

    var canManageBackups: Bool { catalog != nil && !isWorking }

    @ObservationIgnored private var cachedScope: (page: LibraryPage, value: ContentScope)?
    @ObservationIgnored private var inspectionVersion: Int64?
    @ObservationIgnored private var pendingSourceScans: [Int64: ContinuousClock.Instant] = [:]
    private let dataDirectory: URL
    private let isolatedCatalog: Bool

    init() {
        if let testPath = ProcessInfo.processInfo.environment["IPREVIEW_DATA_DIR"], !testPath.isEmpty {
            dataDirectory = URL(fileURLWithPath: testPath, isDirectory: true)
            isolatedCatalog = true
        } else {
            isolatedCatalog = false
            dataDirectory = URL.applicationSupportDirectory.appendingPathComponent("iPreview", isDirectory: true)
        }
    }

    func contentScope(for page: LibraryPage) -> ContentScope {
        let currentSnapshot = snapshot
        if let cachedScope, cachedScope.page == page {
            return cachedScope.value
        }
        let scope = ContentScope(page: page, snapshot: currentSnapshot, albumNames: sourceAlbumIndex.displayNames)
        cachedScope = (page, scope)
        return scope
    }

    func start() async {
        guard catalog == nil, !isWorking else { return }
        beginProtectedWork()
        defer { endProtectedWork() }
        do {
            let directory = dataDirectory
            let existing = FileManager.default.fileExists(atPath: Catalog.catalogFile(in: directory).path)
            let opened = try await Task.detached(priority: .userInitiated) {
                try Catalog(directory: directory)
            }.value
            catalog = opened
            for source in try await opened.snapshot().sources where source.isAvailable {
                let available = await Task.detached { SourceScanner.isRootAvailable(source) }.value
                if !available {
                    try await opened.markUnavailable(source: source)
                }
            }
            try await refresh(opened, rebuildSearch: true)
            if let notice = opened.renameRecoveryNotice {
                error = notice
            }
            if !isolatedCatalog, !existing, snapshot.sources.isEmpty, snapshot.albums.isEmpty,
               let legacy = PicosmicBackup.defaultDatabase(in: .applicationSupportDirectory) {
                compatibilityNotice = CatalogCompatibilityError(file: legacy, reason: "发现旧版 picosmic 媒体库。")
            }
            do {
                backupSettings = try LibraryBackupSettings.read(in: directory)
                try await adoptPreviousBackupDate(opened)
                await updateAutomaticBackup(opened)
            } catch {
                reportAutomaticBackupFailure(error)
            }
        } catch let compatibility as CatalogCompatibilityError {
            catalog = nil
            compatibilityNotice = compatibility
        } catch {
            catalog = nil
            self.error = error.localizedDescription
        }
    }

    func inspect(_ directory: URL) async {
        guard let catalog, !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        do {
            let dataDirectory = dataDirectory
            let version = try await catalog.scanVersion()
            let inspected = try await Task.detached(priority: .userInitiated) {
                try SourceScanner.inspect(directory, dataDirectory: dataDirectory)
            }.value
            inspectionVersion = version
            inspection = inspected
        } catch {
            self.error = error.localizedDescription
        }
    }

    func register(_ inspection: SourceInspection, candidate: ImportCandidate, displayName: String) async {
        self.inspection = nil
        guard let version = inspectionVersion else { return }
        inspectionVersion = nil
        let summary = inspection.summary(for: candidate)
        let registered = await change { catalog in
            try await catalog.importSource(root: inspection.root, candidate: candidate,
                                           expectedVersion: version, displayName: displayName, issues: summary.issues)
        }
        if registered, let source = snapshot.sources.first(where: { $0.path == inspection.root.path }) {
            scanSummaries[source.id] = summary
        }
    }

    func rescan(_ source: Source) async {
        await change { catalog in
            do {
                let version = try await catalog.scanVersion(for: source.id)
                guard version == snapshot.dataVersion else { throw SourceRenameError.staleScan }
                do {
                    let scan = try await Task.detached(priority: .userInitiated) {
                        try SourceScanner.scan(source)
                    }.value
                    try await catalog.update(source: source, entries: scan.entries, expectedVersion: version,
                                             issues: scan.summary.issues)
                    scanSummaries[source.id] = scan.summary
                } catch ScanError.inaccessibleRoot {
                    try await catalog.markUnavailable(source: source, expectedVersion: version)
                    scanSummaries.removeValue(forKey: source.id)
                }
            } catch SourceRenameError.staleScan {
                try await refresh(catalog, rebuildSearch: true)
                throw SourceRenameError.staleScan
            }
        }
    }

    func monitorSources(whenAllowed: () -> Bool) async {
        var streams: [Int64: SourceDirectoryEvents] = [:]
        var watchedRoots: [Int64: WatchedRoot] = [:]
        let clock = ContinuousClock()
        var nextRootCheck = clock.now
        defer { streams.values.forEach { $0.close() } }
        while !Task.isCancelled {
            let sources = snapshot.sources
            let knownIDs = Set(sources.map(\.id))
            for id in streams.keys.filter({ !knownIDs.contains($0) }) {
                streams.removeValue(forKey: id)?.close()
            }
            watchedRoots = watchedRoots.filter { knownIDs.contains($0.key) }
            pendingSourceScans = pendingSourceScans.filter { knownIDs.contains($0.key) }
            if clock.now >= nextRootCheck || sources.contains(where: { watchedRoots[$0.id]?.path != $0.path }) {
                let statuses = await Task.detached(priority: .utility) {
                    sources.map { ($0, SourceScanner.monitoringIdentity($0)) }
                }.value
                let latest = Dictionary(uniqueKeysWithValues: snapshot.sources.map { ($0.id, $0) })
                for (source, identity) in statuses where latest[source.id] == source {
                    let root = WatchedRoot(path: source.path, identity: identity)
                    let previous = watchedRoots.updateValue(root, forKey: source.id)
                    if previous != root {
                        streams.removeValue(forKey: source.id)?.close()
                        if identity != nil || source.isAvailable { pendingSourceScans[source.id] = clock.now }
                    }
                    if identity != nil && streams[source.id] == nil {
                        streams[source.id] = SourceDirectoryEvents(path: source.path) { [weak self] in
                            self?.pendingSourceScans[source.id] = clock.now + .milliseconds(350)
                        }
                        if streams[source.id] == nil {
                            pendingSourceScans[source.id] = pendingSourceScans[source.id] ?? clock.now
                        }
                    }
                }
                nextRootCheck = clock.now + .seconds(2)
            }
            if whenAllowed(), !isWorking {
                for source in snapshot.sources {
                    guard let deadline = pendingSourceScans[source.id], clock.now >= deadline else { continue }
                    pendingSourceScans.removeValue(forKey: source.id)
                    await rescan(source)
                    if !whenAllowed() { break }
                }
            }
            do {
                try await Task.sleep(for: .milliseconds(200))
            } catch is CancellationError {
                break
            } catch {
                preconditionFailure("Unexpected source monitor wait error: \(error)")
            }
        }
    }

    private struct WatchedRoot: Equatable {
        let path: String
        let identity: String?
    }

    func prepareReconnect(_ source: Source, to directory: URL) async -> SourceReconnectPlan? {
        guard let catalog, !isWorking else { return nil }
        beginProtectedWork()
        defer { endProtectedWork() }
        do {
            return try await catalog.previewReconnect(source, to: directory)
        } catch {
            self.error = error.localizedDescription
            return nil
        }
    }

    func reconnect(_ plan: SourceReconnectPlan) async {
        await change { catalog in
            scanSummaries[plan.id] = try await catalog.reconnect(plan)
        }
    }

    func prepareCleanup(_ source: Source) async -> SourceCleanupPlan? {
        guard let catalog, !isWorking else { return nil }
        beginProtectedWork()
        defer { endProtectedWork() }
        do {
            return try await catalog.previewCleanup(source)
        } catch {
            self.error = error.localizedDescription
            return nil
        }
    }

    func cleanMissing(_ plan: SourceCleanupPlan) async {
        await change { catalog in
            try await catalog.cleanMissing(plan)
        }
    }

    func deleteSource(_ source: Source, expectedDataVersion: Int64) async -> Bool {
        await change { catalog in
            do {
                try await catalog.deleteSource(source.id, expectedDataVersion: expectedDataVersion)
            } catch let error as SourceDeletionChangedError {
                try await refresh(catalog, rebuildSearch: true)
                throw error
            }
        }
    }

    func createAlbum(named name: String) async -> Int64? {
        var created: Int64?
        await change(rebuildSearch: false) { catalog in
            let id = try await catalog.createAlbum(named: name)
            created = id
        }
        return created
    }

    func rename(albumID: Int64, to name: String) async {
        await change(rebuildSearch: false) { catalog in
            try await catalog.rename(albumID: albumID, to: name)
        }
    }

    func delete(albumID: Int64, expectedDataVersion: Int64) async -> Bool {
        await change(rebuildSearch: false) { catalog in
            do {
                try await catalog.delete(albumID: albumID, expectedDataVersion: expectedDataVersion)
            } catch AlbumDeletionError.changed {
                try await refresh(catalog, rebuildSearch: true)
                throw AlbumDeletionError.changed
            }
        }
    }

    func renameSourceItem(_ edit: SourceNameEdit, to name: String) async throws -> String {
        guard let catalog, !isWorking else { throw SourceRenameError.unavailable }
        beginProtectedWork()
        defer { endProtectedWork() }
        let path = try await catalog.renameSourceItem(sourceID: edit.source.id, path: edit.path,
                                                      mediaID: edit.mediaID, to: name,
                                                      expectedFolderMemberID: edit.expectedFolderMemberID)
        try await refresh(catalog, rebuildSearch: true)
        return path
    }

    func prepareMediaTrash(_ media: Media) async -> SourceMediaTrashTarget? {
        guard let catalog, !isWorking else { return nil }
        do {
            return try await catalog.prepareMediaTrash(media)
        } catch {
            self.error = error.localizedDescription
            return nil
        }
    }

    func trashMedia(_ target: SourceMediaTrashTarget) async {
        await change { catalog in
            _ = try await catalog.trashMedia(target)
        }
    }

    func trashMediaImmediately(_ media: Media) async {
        await change { catalog in
            let target = try await catalog.prepareMediaTrash(media)
            _ = try await catalog.trashMedia(target)
        }
    }

    func undoSourceOperation() async -> SourceUndoResult? {
        var undone: SourceUndoResult?
        await change { catalog in
            undone = try await catalog.undoSourceOperation()
        }
        return undone
    }

    @discardableResult
    func add(mediaIDs: [Int64], to albumID: Int64) async -> Bool {
        await change(rebuildSearch: false) { catalog in
            try await catalog.append(mediaIDs: mediaIDs, to: albumID)
        }
    }

    func remove(mediaID: Int64, from albumID: Int64) async {
        await remove(mediaIDs: [mediaID], from: albumID)
    }

    @discardableResult
    func remove(mediaIDs: [Int64], from albumID: Int64) async -> Bool {
        await change(rebuildSearch: false) { catalog in
            try await catalog.remove(mediaIDs: mediaIDs, from: albumID)
        }
    }

    func move(mediaID: Int64, in albumID: Int64, by delta: Int) async {
        await change(rebuildSearch: false) { catalog in
            try await catalog.move(mediaID: mediaID, in: albumID, by: delta)
        }
    }

    func move(mediaID: Int64, in album: VirtualAlbum, to index: Int) async {
        await change(rebuildSearch: false) { catalog in
            do {
                try await catalog.move(mediaID: mediaID, in: album.id, to: index, expectedOrder: album.mediaIDs)
            } catch AlbumOrderError.changed {
                try await refresh(catalog, rebuildSearch: false)
                throw AlbumOrderError.changed
            }
        }
    }

    func organization(for album: SourceAlbumKey) async throws -> SourceAlbumOrganization {
        guard let catalog else { throw AlbumOrganizationError.unknownAlbum }
        return try await catalog.sourceAlbumOrganization(for: album)
    }

    func organize(_ action: (Catalog) async throws -> Void) async throws {
        guard let catalog, !isWorking else { throw AlbumOrganizationError.unknownAlbum }
        beginProtectedWork()
        defer { endProtectedWork() }
        try await action(catalog)
        sourceAlbumIndex = try await catalog.sourceAlbumIndex()
        cachedScope = nil
    }

    @discardableResult
    private func change(rebuildSearch: Bool = true, _ action: (Catalog) async throws -> Void) async -> Bool {
        guard let catalog, !isWorking else { return false }
        beginProtectedWork()
        defer { endProtectedWork() }
        do {
            try await action(catalog)
            try await refresh(catalog, rebuildSearch: rebuildSearch)
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    func editMp3Metadata(_ media: Media) async throws -> Mp3MetadataEdit {
        guard let catalog, !isWorking else { throw FileError.unavailable }
        return try await catalog.editMp3Metadata(media)
    }

    func saveMp3Metadata(_ edit: Mp3MetadataEdit, title: String, artist: String) async throws -> URL? {
        guard let catalog, !isWorking else { throw FileError.unavailable }
        beginProtectedWork()
        defer { endProtectedWork() }
        let path = try await catalog.saveMp3Metadata(edit, title: title, artist: artist)
        canUndoSourceOperation = await catalog.canUndoSourceOperation
        return path
    }

    func mp3MetadataHistory(_ media: Media) async throws -> [Mp3MetadataVersion] {
        guard let catalog, !isWorking else { throw FileError.unavailable }
        return try await catalog.mp3MetadataHistory(media)
    }

    func latestUsableMp3HistoryVersion(_ media: Media) async throws -> Mp3MetadataVersion? {
        guard let catalog else { throw FileError.unavailable }
        return try await catalog.latestUsableMp3HistoryVersion(media)
    }

    func mp3HistoryBackup(_ media: Media, version: Mp3MetadataVersion) async throws -> URL {
        guard let catalog else { throw FileError.unavailable }
        return try await catalog.mp3HistoryBackup(media, version: version)
    }

    func previewMp3MetadataRollback(_ media: Media, to version: Mp3MetadataVersion) async throws -> Mp3MetadataRollback {
        guard let catalog, !isWorking else { throw FileError.unavailable }
        return try await catalog.previewMp3MetadataRollback(media, to: version)
    }

    func rollbackMp3Metadata(_ plan: Mp3MetadataRollback) async throws -> URL? {
        guard let catalog, !isWorking else { throw FileError.unavailable }
        beginProtectedWork()
        defer { endProtectedWork() }
        let path = try await catalog.rollbackMp3Metadata(plan)
        canUndoSourceOperation = await catalog.canUndoSourceOperation
        return path
    }

    private func refresh(_ catalog: Catalog, rebuildSearch: Bool) async throws {
        canUndoSourceOperation = await catalog.canUndoSourceOperation
        let loaded = try await catalog.snapshot()
        let albumIndex = try await catalog.sourceAlbumIndex()
        if rebuildSearch {
            let media = loaded.media.filter(\.existsInSource)
            searchIndex = await Task.detached(priority: .userInitiated) { SearchIndex(media: media, sources: loaded.sources) }.value
            revision += 1
        }
        cachedScope = nil
        snapshot = loaded
        sourceAlbumKeys = Set(loaded.media.lazy.filter(\.existsInSource).map(SourceAlbumKey.init(media:)))
        sourceAlbumIndex = albumIndex
    }
}

extension LibraryModel {
    func exportBackup(to url: URL) async throws {
        let catalog = try backupCatalog()
        beginProtectedWork()
        defer { endProtectedWork() }
        let backup = try await catalog.portableBackup()
        let protected = try await protectedBackupFolders(catalog)
        try await Task.detached(priority: .utility) {
            try LibraryBackupFiles.write(backup.encoded(), to: url, outside: protected)
        }.value
    }

    func setAutomaticBackupDirectory(_ folder: URL?) async throws {
        let catalog = try backupCatalog()
        guard folder?.standardizedFileURL != backupSettings.folder?.standardizedFileURL else { return }
        beginProtectedWork()
        defer { endProtectedWork() }
        var updated = backupSettings
        updated.folder = folder
        updated.lastBackupAt = nil
        updated.monthlyAnchorDay = nil
        let notice: String?
        if let folder {
            let date = Date()
            notice = try await writeAutomaticBackup(catalog, in: folder, date: date)
            updated.recordBackup(at: date)
        } else {
            notice = nil
        }
        try await saveBackupSettings(updated)
        updateAutomaticBackupNotice(notice)
    }

    func setAutomaticBackupInterval(_ interval: LibraryBackupInterval) async throws {
        let catalog = try backupCatalog()
        guard backupSettings.interval != interval else { return }
        beginProtectedWork()
        defer { endProtectedWork() }
        var updated = backupSettings
        updated.interval = interval
        updated.monthlyAnchorDay = interval == .month ? updated.lastBackupAt.map {
            Calendar.backupCalendar.component(.day, from: $0)
        } : nil
        try await saveBackupSettings(updated)
        await updateAutomaticBackup(catalog)
    }

    func openBackupForRestore(_ url: URL) async throws -> PortableLibraryBackup {
        let catalog = try backupCatalog()
        guard try await catalog.canRestorePortableBackup() else { throw LibraryBackupError.nonempty }
        return try await Task.detached(priority: .userInitiated) { try PortableLibraryBackup.load(url) }.value
    }

    func previewRestore(_ backup: PortableLibraryBackup, mappings: [Int64: URL]) async throws -> LibraryRestorePreview {
        let directory = dataDirectory
        let task = Task.detached(priority: .userInitiated) {
            try backup.preview(mappings: mappings, dataDirectory: directory)
        }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    func restoreBackup(_ backup: PortableLibraryBackup, preview: LibraryRestorePreview) async throws {
        let catalog = try backupCatalog()
        beginProtectedWork()
        defer { endProtectedWork() }
        try await catalog.restorePortableBackup(backup, preview: preview, dataDirectory: dataDirectory)
        try await refresh(catalog, rebuildSearch: true)
    }

    func saveCompatibilityBackup(from file: URL, to destination: URL) async throws {
        beginProtectedWork()
        defer { endProtectedWork() }
        try await Task.detached(priority: .userInitiated) {
            try Catalog.saveCompatibilityBackup(from: file, to: destination)
        }.value
    }

    private func backupCatalog() throws -> Catalog {
        guard let catalog, !isWorking else {
            throw LibraryBackupError.invalid("资料库尚未就绪。")
        }
        return catalog
    }

    func monitorAutomaticBackups() async {
        while !Task.isCancelled {
            do {
                try await Task.sleep(for: .seconds(60))
            } catch { return }
            let date = Date()
            guard let catalog, !isWorking, backupSettings.isDue(at: date) else { continue }
            beginProtectedWork()
            await updateAutomaticBackup(catalog, date: date)
            endProtectedWork()
        }
    }

    private func adoptPreviousBackupDate(_ catalog: Catalog) async throws {
        guard let folder = backupSettings.folder, backupSettings.lastBackupAt == nil else { return }
        let protected = try await protectedBackupFolders(catalog)
        let date = try await Task.detached(priority: .utility) {
            try LibraryBackupFiles.mostRecentArchiveDate(in: folder, outside: protected)
        }.value
        guard let date else { return }
        var updated = backupSettings
        updated.recordBackup(at: date)
        try await saveBackupSettings(updated)
    }

    private func saveBackupSettings(_ updated: LibraryBackupSettings) async throws {
        let path = dataDirectory
        try await Task.detached(priority: .utility) { try updated.save(in: path) }.value
        backupSettings = updated
    }

    private func updateAutomaticBackup(_ catalog: Catalog, date: Date = Date()) async {
        guard let folder = backupSettings.folder, backupSettings.isDue(at: date) else { return }
        do {
            let notice = try await writeAutomaticBackup(catalog, in: folder, date: date)
            var updated = backupSettings
            updated.recordBackup(at: date)
            try await saveBackupSettings(updated)
            updateAutomaticBackupNotice(notice)
        } catch {
            reportAutomaticBackupFailure(error)
        }
    }

    private func reportAutomaticBackupFailure(_ error: Error) {
        updateAutomaticBackupNotice("自动备份失败。\(error.localizedDescription)")
    }

    private func updateAutomaticBackupNotice(_ notice: String?) {
        if let notice, automaticBackupNotice != notice { error = notice }
        automaticBackupNotice = notice
    }

    private func writeAutomaticBackup(_ catalog: Catalog, in folder: URL, date: Date) async throws -> String? {
        let backup = try await catalog.portableBackup()
        let protected = try await protectedBackupFolders(catalog)
        return try await Task.detached(priority: .utility) {
            try LibraryBackupFiles.writeAutomatic(backup.encoded(), in: folder, outside: protected, date: date)
        }.value
    }

    private func protectedBackupFolders(_ catalog: Catalog) async throws -> [URL] {
        [dataDirectory] + (try await catalog.backupSourceFolders())
    }

    private func beginProtectedWork() {
        precondition(!isWorking)
        isWorking = true
        LibraryBackupQuitGuard.begin()
    }

    private func endProtectedWork() {
        isWorking = false
        LibraryBackupQuitGuard.end()
    }
}
