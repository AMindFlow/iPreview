import Foundation
import Observation
import iPreviewCore

@MainActor
@Observable
final class LibraryModel {
    private var catalog: Catalog?
    private(set) var isWorking = false
    private(set) var snapshot = LibrarySnapshot.empty
    private(set) var sourceAlbumKeys: Set<SourceAlbumKey> = []
    private(set) var sourceAlbumIndex = SourceAlbumIndex.empty
    private(set) var searchIndex = SearchIndex(media: [])
    private(set) var revision = 0
    var error: String?
    var inspection: SourceInspection?
    var compatibilityNotice: CatalogCompatibilityError?
    private(set) var automaticBackupDirectory: URL?
    @ObservationIgnored private var lastAutomaticBackupDay: String?

    var canManageBackups: Bool { catalog != nil && !isWorking }

    @ObservationIgnored private var cachedScope: (page: LibraryPage, value: ContentScope)?
    @ObservationIgnored private var inspectionVersion: Int64?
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
                automaticBackupDirectory = try LibraryBackupSettings.read(in: directory).folder
                await updateAutomaticBackup(opened)
            } catch {
                self.error = error.localizedDescription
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

    func register(_ inspection: SourceInspection, candidate: ImportCandidate) async {
        self.inspection = nil
        guard let version = inspectionVersion else { return }
        inspectionVersion = nil
        await change { catalog in
            try await catalog.importSource(root: inspection.root, candidate: candidate, expectedVersion: version)
        }
    }

    func rescan(_ source: Source) async {
        await change { catalog in
            do {
                let version = try await catalog.scanVersion(for: source.id)
                guard version == snapshot.dataVersion else { throw SourceRenameError.staleScan }
                do {
                    let entries = try await Task.detached(priority: .userInitiated) {
                        try SourceScanner.rescan(source)
                    }.value
                    try await catalog.update(source: source, entries: entries, expectedVersion: version)
                } catch ScanError.inaccessibleRoot {
                    try await catalog.markUnavailable(source: source, expectedVersion: version)
                }
            } catch SourceRenameError.staleScan {
                try await refresh(catalog, rebuildSearch: true)
                throw SourceRenameError.staleScan
            }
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
        await updateAutomaticBackup(catalog)
        return path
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
        await updateAutomaticBackup(catalog)
    }

    @discardableResult
    private func change(rebuildSearch: Bool = true, _ action: (Catalog) async throws -> Void) async -> Bool {
        guard let catalog, !isWorking else { return false }
        beginProtectedWork()
        defer { endProtectedWork() }
        do {
            try await action(catalog)
            try await refresh(catalog, rebuildSearch: rebuildSearch)
            await updateAutomaticBackup(catalog)
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    private func refresh(_ catalog: Catalog, rebuildSearch: Bool) async throws {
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
        beginProtectedWork()
        defer { endProtectedWork() }
        let path = dataDirectory
        let date = Date()
        if let folder {
            try await writeAutomaticBackup(catalog, in: folder, date: date, updateLatest: true)
        }
        try await Task.detached(priority: .utility) {
            try LibraryBackupSettings(folder: folder).save(in: path)
        }.value
        automaticBackupDirectory = folder
        lastAutomaticBackupDay = folder.map { _ in LibraryBackupFiles.dayLabel(date) }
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
        await updateAutomaticBackup(catalog)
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

    func monitorAutomaticBackupDays() async {
        while !Task.isCancelled {
            do {
                try await Task.sleep(for: .seconds(60))
            } catch { return }
            let date = Date()
            guard let catalog, !isWorking, automaticBackupDirectory != nil,
                  lastAutomaticBackupDay != LibraryBackupFiles.dayLabel(date) else { continue }
            beginProtectedWork()
            await updateAutomaticBackup(catalog, date: date, updateLatest: false)
            endProtectedWork()
        }
    }

    private func updateAutomaticBackup(_ catalog: Catalog, date: Date = Date(), updateLatest: Bool = true) async {
        guard let folder = automaticBackupDirectory else { return }
        lastAutomaticBackupDay = LibraryBackupFiles.dayLabel(date)
        do {
            try await writeAutomaticBackup(catalog, in: folder, date: date, updateLatest: updateLatest)
        } catch {
            self.error = "自动备份失败。\(error.localizedDescription)"
        }
    }

    private func writeAutomaticBackup(_ catalog: Catalog, in folder: URL, date: Date, updateLatest: Bool) async throws {
        let backup = try await catalog.portableBackup()
        let protected = try await protectedBackupFolders(catalog)
        try await Task.detached(priority: .utility) {
            try LibraryBackupFiles.writeAutomatic(backup.encoded(), in: folder, outside: protected, date: date,
                                                  updateLatest: updateLatest)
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
