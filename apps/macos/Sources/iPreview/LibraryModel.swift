import Foundation
import Observation
import iPreviewCore

@MainActor
@Observable
final class LibraryModel {
    private(set) var catalog: Catalog?
    private(set) var isWorking = false
    private(set) var isChangingSourceMedia = false
    private(set) var canUndoSourceOperation = false
    private(set) var canRedoSourceOperation = false
    private(set) var snapshot = LibrarySnapshot.empty
    private(set) var sourceAlbumKeys: Set<SourceAlbumKey> = []
    private(set) var sourceAlbumIndex = SourceAlbumIndex.empty
    private(set) var searchIndex = SearchIndex(media: [])
    private(set) var searchRevision = 0
    private(set) var revision = 0
    private(set) var recommendationRevision = 0
    private(set) var scanSummaries: [Int64: SourceScanSummary] = [:]
    var error: String?
    var inspection: SourceInspection?
    var compatibilityNotice: CatalogCompatibilityError?
    private(set) var backupSettings = LibraryBackupSettings()
    private(set) var automaticBackupNotice: String?

    var canManageBackups: Bool { catalog != nil && !isWorking }

    @ObservationIgnored private var cachedScope: (page: LibraryPage, value: ContentScope)?
    @ObservationIgnored private var inspectionVersion: Int64?
    @ObservationIgnored private var pendingSourceScans: [Int64: PendingSourceScan] = [:]
    @ObservationIgnored private var sourceEchoes: [Int64: [Data: SourceEcho]] = [:]
    @ObservationIgnored private var sourceScanCommit: Task<Void, Never>?
    @ObservationIgnored private var foregroundGeneration = 0
    @ObservationIgnored private var pendingSearchSnapshot: LibrarySnapshot?
    @ObservationIgnored private var searchBuild: Task<Void, Never>?
    private let monitorClock = ContinuousClock()

    private var isForegroundWorking: Bool { isWorking || isChangingSourceMedia }
    let dataDirectory: URL
    private let isolatedCatalog: Bool
    private let existingCatalog: Bool
    private let protectedWorkspaceRoots: @MainActor () throws -> [URL]
    private var pendingCatalog: Catalog?

    init(directory: URL, catalog: Catalog, existing: Bool, isolated: Bool,
         protectedWorkspaceRoots: @escaping @MainActor () throws -> [URL]) {
        dataDirectory = directory
        pendingCatalog = catalog
        existingCatalog = existing
        isolatedCatalog = isolated
        self.protectedWorkspaceRoots = protectedWorkspaceRoots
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
        guard let opened = pendingCatalog, catalog == nil, !isForegroundWorking else { return }
        pendingCatalog = nil
        beginProtectedWork()
        defer { endProtectedWork() }
        if let sourceScanCommit { await sourceScanCommit.value }
        do {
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
            if !isolatedCatalog, !existingCatalog, snapshot.sources.isEmpty, snapshot.albums.isEmpty,
               let legacy = PicosmicBackup.defaultDatabase(in: .applicationSupportDirectory) {
                compatibilityNotice = CatalogCompatibilityError(file: legacy, reason: "发现旧版 picosmic 媒体库。")
            }
            do {
                backupSettings = try LibraryBackupSettings.read(in: dataDirectory)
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
        guard let catalog, !isForegroundWorking else { return }
        isWorking = true
        defer { isWorking = false }
        if let sourceScanCommit { await sourceScanCommit.value }
        do {
            let dataDirectory = dataDirectory
            try WorkspaceDirectory.requireSeparate(directory, from: protectedWorkspaceRoots())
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
            try WorkspaceDirectory.requireSeparate(inspection.root, from: self.protectedWorkspaceRoots())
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
        var nextRootCheck = monitorClock.now
        defer { streams.values.forEach { $0.close() } }
        while !Task.isCancelled {
            let sources = snapshot.sources
            let knownIDs = Set(sources.map(\.id))
            for id in streams.keys.filter({ !knownIDs.contains($0) }) {
                streams.removeValue(forKey: id)?.close()
            }
            watchedRoots = watchedRoots.filter { knownIDs.contains($0.key) }
            pendingSourceScans = pendingSourceScans.filter { knownIDs.contains($0.key) }
            if monitorClock.now >= nextRootCheck || sources.contains(where: { watchedRoots[$0.id]?.path != $0.path }) {
                let statuses = await Task.detached(priority: .utility) {
                    sources.map { ($0, SourceScanner.monitoringIdentity($0)) }
                }.value
                let latest = Dictionary(uniqueKeysWithValues: snapshot.sources.map { ($0.id, $0) })
                for (source, identity) in statuses where latest[source.id] == source {
                    let root = WatchedRoot(path: source.path, identity: identity)
                    let previous = watchedRoots.updateValue(root, forKey: source.id)
                    if previous != root {
                        streams.removeValue(forKey: source.id)?.close()
                        if identity != nil || source.isAvailable {
                            scheduleScan(source.id, PendingSourceScan(deadline: monitorClock.now, fullRescan: true))
                        }
                    }
                    if identity != nil && streams[source.id] == nil {
                        streams[source.id] = SourceDirectoryEvents(path: source.path) { [weak self] paths, fullRescan in
                            guard let self else { return }
                            let now = monitorClock.now
                            let events = Dictionary(paths.map { (Data($0.utf8), ObservedPath(path: $0, time: now)) },
                                                    uniquingKeysWith: { _, new in new })
                            scheduleScan(source.id, PendingSourceScan(deadline: now + .milliseconds(350),
                                                                      paths: events, fullRescan: fullRescan))
                        }
                        if streams[source.id] == nil, pendingSourceScans[source.id] == nil {
                            scheduleScan(source.id, PendingSourceScan(deadline: monitorClock.now, fullRescan: true))
                        }
                    }
                }
                let now = monitorClock.now
                for id in Array(sourceEchoes.keys) {
                    let current = sourceEchoes[id]!.filter {
                        $0.value.expires >= now || pendingSourceScans[id]?.paths[$0.key] != nil
                    }
                    sourceEchoes[id] = knownIDs.contains(id) && !current.isEmpty ? current : nil
                }
                nextRootCheck = now + .seconds(2)
            }
            if whenAllowed(), !isForegroundWorking {
                for source in snapshot.sources {
                    guard let pending = pendingSourceScans[source.id], monitorClock.now >= pending.deadline else { continue }
                    pendingSourceScans.removeValue(forKey: source.id)
                    await rescanMonitored(source, pending: pending, whenAllowed: whenAllowed)
                    if !whenAllowed() || isForegroundWorking { break }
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

    private struct ObservedPath {
        let path: String
        let time: ContinuousClock.Instant
    }

    private struct PendingSourceScan {
        var deadline: ContinuousClock.Instant
        var paths: [Data: ObservedPath] = [:]
        var fullRescan = false
    }

    private struct SourceEcho {
        let file: SourceFileStamp
        let expires: ContinuousClock.Instant
    }

    private func scheduleScan(_ sourceID: Int64, _ scan: PendingSourceScan) {
        var pending = pendingSourceScans[sourceID] ?? PendingSourceScan(deadline: scan.deadline)
        pending.deadline = max(pending.deadline, scan.deadline)
        pending.fullRescan = pending.fullRescan || scan.fullRescan
        pending.paths.merge(scan.paths) { $0.time > $1.time ? $0 : $1 }
        pendingSourceScans[sourceID] = pending
    }

    private func recordSourceEcho(_ media: Media, at url: URL, file: SourceFileStamp) {
        sourceEchoes[media.source.id, default: [:]][Data(url.path.utf8)] =
            SourceEcho(file: file, expires: monitorClock.now + .seconds(5))
    }

    private enum MonitoredScan {
        case unchanged
        case offline
        case changed(SourceScan, invalidateArtwork: Bool)
    }

    private func rescanMonitored(_ source: Source, pending: PendingSourceScan, whenAllowed: () -> Bool) async {
        guard catalog != nil else { return }
        let generation = foregroundGeneration
        let echoes = sourceEchoes[source.id] ?? [:]
        let previousSnapshot = snapshot
        let previousSummary = scanSummaries[source.id]
        let scan = await Task.detached(priority: .utility) {
            // Check work recognition and external changes without reloading unrelated artwork
            // when every event matches an edit already published by this model.
            let invalidateArtwork = pending.fullRescan || pending.paths.isEmpty || pending.paths.contains { key, event in
                guard let echo = echoes[key], echo.expires >= event.time else { return true }
                return SourceFileStamp(at: event.path) != echo.file
            }
            return Result<MonitoredScan, Error> {
                do {
                    let scanned = try SourceScanner.scan(source)
                    if !invalidateArtwork, scanned.summary == previousSummary, scanned.matches(previousSnapshot, for: source) {
                        return .unchanged
                    }
                    return .changed(scanned, invalidateArtwork: invalidateArtwork)
                } catch ScanError.inaccessibleRoot {
                    return .offline
                }
            }
        }.value
        guard !Task.isCancelled else { return }
        guard let current = snapshot.sources.first(where: { $0.id == source.id }), current.path == source.path else { return }
        guard let catalog, whenAllowed(), !isForegroundWorking, current == source, foregroundGeneration == generation else {
            scheduleScan(source.id, pending)
            return
        }
        let version = snapshot.dataVersion
        let commit = Task {
            do {
                let invalidateArtwork: Bool
                switch try scan.get() {
                case .unchanged:
                    guard try await catalog.scanVersion(for: source.id) == version else {
                        throw SourceRenameError.staleScan
                    }
                    return
                case .changed(let scanned, let invalidate):
                    try await catalog.update(source: source, entries: scanned.entries, expectedVersion: version,
                                             issues: scanned.summary.issues)
                    if scanSummaries[source.id] != scanned.summary {
                        scanSummaries[source.id] = scanned.summary
                    }
                    invalidateArtwork = invalidate
                case .offline:
                    try await catalog.markUnavailable(source: source, expectedVersion: version)
                    scanSummaries.removeValue(forKey: source.id)
                    invalidateArtwork = true
                }
                try await publishIncrementalSnapshot(catalog, invalidateArtwork: invalidateArtwork)
            } catch SourceRenameError.staleScan {
                do { try await refresh(catalog, rebuildSearch: true) }
                catch { self.error = error.localizedDescription }
                scheduleScan(source.id, PendingSourceScan(deadline: monitorClock.now, fullRescan: true))
            } catch {
                self.error = error.localizedDescription
            }
        }
        sourceScanCommit = commit
        await commit.value
        sourceScanCommit = nil
    }

    func prepareReconnect(_ source: Source, to directory: URL) async -> SourceReconnectPlan? {
        guard let catalog, !isForegroundWorking else { return nil }
        beginProtectedWork()
        defer { endProtectedWork() }
        if let sourceScanCommit { await sourceScanCommit.value }
        do {
            try WorkspaceDirectory.requireSeparate(directory, from: protectedWorkspaceRoots())
            return try await catalog.previewReconnect(source, to: directory)
        } catch {
            self.error = error.localizedDescription
            return nil
        }
    }

    func reconnect(_ plan: SourceReconnectPlan) async {
        await change { catalog in
            try WorkspaceDirectory.requireSeparate(plan.directory, from: self.protectedWorkspaceRoots())
            scanSummaries[plan.id] = try await catalog.reconnect(plan)
        }
    }

    func prepareCleanup(_ source: Source) async -> SourceCleanupPlan? {
        guard let catalog, !isForegroundWorking else { return nil }
        beginProtectedWork()
        defer { endProtectedWork() }
        if let sourceScanCommit { await sourceScanCommit.value }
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

    func createAlbum(named name: String, mediaIDs: [Int64] = []) async -> Int64? {
        var created: Int64?
        await change(rebuildSearch: false) { catalog in
            let id = try await catalog.createAlbum(named: name, mediaIDs: mediaIDs)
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
        guard let catalog, !isForegroundWorking else { throw SourceRenameError.unavailable }
        beginProtectedWork()
        defer { endProtectedWork() }
        if let sourceScanCommit { await sourceScanCommit.value }
        let path = try await catalog.renameSourceItem(sourceID: edit.source.id, path: edit.path,
                                                      mediaID: edit.mediaID, to: name,
                                                      expectedFolderMemberID: edit.expectedFolderMemberID)
        try await refresh(catalog, rebuildSearch: true)
        return path
    }

    func prepareMediaTrash(_ media: Media) async -> SourceMediaTrashTarget? {
        guard let catalog, !isForegroundWorking else { return nil }
        if let sourceScanCommit { await sourceScanCommit.value }
        guard !isForegroundWorking else { return nil }
        do {
            return try await catalog.prepareMediaTrash(media)
        } catch {
            self.error = error.localizedDescription
            return nil
        }
    }

    func trashMedia(_ target: SourceMediaTrashTarget) async -> Bool {
        await performSourceMediaChange { catalog in
            try await commitTrash(target, catalog: catalog)
        } ?? false
    }

    func trashMediaImmediately(_ media: Media) async -> Bool {
        await performSourceMediaChange { catalog in
            let target = try await catalog.prepareMediaTrash(media)
            return try await commitTrash(target, catalog: catalog)
        } ?? false
    }

    private func commitTrash(_ target: SourceMediaTrashTarget, catalog: Catalog) async throws -> Bool {
        _ = try await catalog.trashMedia(target)
        recordSourceEcho(target.media, at: target.url, file: .missing)
        await updateHistoryAvailability(catalog)
        try await publishTrashSnapshot(target.media, at: target.url, catalog: catalog)
        return true
    }

    func replayHistory(_ direction: HistoryDirection) async -> SourceUndoResult? {
        await performSourceMediaChange(failure: direction == .undo ? "无法撤销" : "无法重做") { catalog -> SourceUndoResult? in
            let receipt = try await catalog.replayHistory(direction)
            await updateHistoryAvailability(catalog)
            guard let undone = receipt.result else { return nil }
            if let file = receipt.file {
                recordSourceEcho(file.media, at: file.url, file: file.stamp)
                try await publishTrashSnapshot(file.media, at: file.url, catalog: catalog)
            } else {
                switch undone {
                case .directory: try await refresh(catalog, rebuildSearch: true)
                case .album: try await publishIncrementalSnapshot(catalog)
                case .media: try await publishIncrementalSnapshot(catalog, invalidateArtwork: true)
                }
            }
            return undone
        } ?? nil
    }

    private func publishTrashSnapshot(_ media: Media, at url: URL, catalog: Catalog) async throws {
        let summary = await reconcileKnownVideoWork(media, at: url, catalog: catalog)
        try await publishIncrementalSnapshot(catalog)
        if let summary, scanSummaries[media.source.id] != summary {
            scanSummaries[media.source.id] = summary
        }
    }

    private func reconcileKnownVideoWork(_ media: Media, at url: URL, catalog: Catalog) async -> SourceScanSummary? {
        guard media.workAlbumPath != nil, media.kind != .audio,
              let source = snapshot.sources.first(where: { $0.id == media.source.id }),
              source.path == media.source.path else { return nil }
        let version = snapshot.dataVersion
        do {
            let scan = try await Task.detached(priority: .userInitiated) {
                try SourceScanner.scan(source)
            }.value
            try await catalog.update(source: source, entries: scan.entries, expectedVersion: version,
                                     issues: scan.summary.issues)
            return scan.summary
        } catch {
            // Trash or restore already committed. Reconcile the derived work with the next scan.
            let now = monitorClock.now
            let path = url.path
            scheduleScan(source.id, PendingSourceScan(deadline: now, paths: [
                Data(path.utf8): ObservedPath(path: path, time: now),
            ]))
            return nil
        }
    }

    private func performSourceMediaChange<Result>(failure: String? = nil,
                                                   _ action: (Catalog) async throws -> Result) async -> Result? {
        guard let catalog, !isForegroundWorking else { return nil }
        isChangingSourceMedia = true
        foregroundGeneration += 1
        LibraryBackupQuitGuard.begin()
        defer {
            LibraryBackupQuitGuard.end()
            isChangingSourceMedia = false
        }
        if let sourceScanCommit { await sourceScanCommit.value }
        do {
            return try await action(catalog)
        } catch {
            self.error = failure.map { "\($0)。\(error.localizedDescription)" } ?? error.localizedDescription
            return nil
        }
    }

    @discardableResult
    func add(mediaIDs: [Int64], to albumID: Int64) async -> Bool {
        await change(rebuildSearch: false) { catalog in
            try await catalog.append(mediaIDs: mediaIDs, to: albumID)
        }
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
        guard let catalog, !isForegroundWorking else { throw AlbumOrganizationError.unknownAlbum }
        beginProtectedWork()
        defer { endProtectedWork() }
        if let sourceScanCommit { await sourceScanCommit.value }
        try await action(catalog)
        sourceAlbumIndex = try await catalog.sourceAlbumIndex()
        cachedScope = nil
    }

    @discardableResult
    private func change(rebuildSearch: Bool = true, _ action: (Catalog) async throws -> Void) async -> Bool {
        guard let catalog, !isForegroundWorking else { return false }
        beginProtectedWork()
        defer { endProtectedWork() }
        if let sourceScanCommit { await sourceScanCommit.value }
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
        guard let catalog, !isForegroundWorking else { throw FileError.unavailable }
        return try await catalog.editMp3Metadata(media)
    }

    func saveMp3Metadata(_ edit: Mp3MetadataEdit, title: String, artist: String) async throws -> URL? {
        guard let catalog, !isForegroundWorking else { throw FileError.unavailable }
        beginProtectedWork()
        defer { endProtectedWork() }
        if let sourceScanCommit { await sourceScanCommit.value }
        let path = try await catalog.saveMp3Metadata(edit, title: title, artist: artist)
        await updateHistoryAvailability(catalog)
        return path
    }

    func mp3MetadataHistory(_ media: Media) async throws -> [Mp3MetadataVersion] {
        guard let catalog, !isForegroundWorking else { throw FileError.unavailable }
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
        guard let catalog, !isForegroundWorking else { throw FileError.unavailable }
        return try await catalog.previewMp3MetadataRollback(media, to: version)
    }

    func rollbackMp3Metadata(_ plan: Mp3MetadataRollback) async throws -> URL? {
        guard let catalog, !isForegroundWorking else { throw FileError.unavailable }
        beginProtectedWork()
        defer { endProtectedWork() }
        if let sourceScanCommit { await sourceScanCommit.value }
        let path = try await catalog.rollbackMp3Metadata(plan)
        await updateHistoryAvailability(catalog)
        return path
    }

    private func updateHistoryAvailability(_ catalog: Catalog) async {
        canUndoSourceOperation = await catalog.canUndoSourceOperation
        canRedoSourceOperation = await catalog.canRedoSourceOperation
    }

    private func refresh(_ catalog: Catalog, rebuildSearch: Bool) async throws {
        await updateHistoryAvailability(catalog)
        let loaded = try await catalog.snapshot()
        let albumIndex = try await catalog.sourceAlbumIndex()
        if rebuildSearch { revision += 1 }
        cachedScope = nil
        sourceAlbumIndex = albumIndex
        publishSnapshot(loaded, rebuildSearch: rebuildSearch, invalidateArtwork: rebuildSearch)
    }

    private func publishIncrementalSnapshot(_ catalog: Catalog, invalidateArtwork: Bool = false) async throws {
        let loaded = try await catalog.snapshot()
        if loaded.dataVersion != snapshot.dataVersion {
            try await refresh(catalog, rebuildSearch: true)
        } else {
            if invalidateArtwork { revision += 1 }
            publishSnapshot(loaded, rebuildSearch: true, invalidateArtwork: invalidateArtwork)
        }
    }

    private func publishSnapshot(_ loaded: LibrarySnapshot, rebuildSearch: Bool, invalidateArtwork: Bool) {
        let mediaChanged = loaded.media != snapshot.media || loaded.sources != snapshot.sources
        let changed = mediaChanged || loaded.albums != snapshot.albums || loaded.videoWorks != snapshot.videoWorks
            || loaded.dataVersion != snapshot.dataVersion
        // An in-place replacement changes the file stamp without changing its catalog row.
        if changed || invalidateArtwork { recommendationRevision += 1 }
        guard changed else { return }
        cachedScope = nil
        snapshot = loaded
        if mediaChanged {
            sourceAlbumKeys = Set(loaded.media.lazy.filter(\.existsInSource).map(SourceAlbumKey.init(media:)))
            if rebuildSearch { scheduleSearch(loaded) }
        }
    }

    private func scheduleSearch(_ loaded: LibrarySnapshot) {
        pendingSearchSnapshot = loaded
        guard searchBuild == nil else { return }
        searchBuild = Task {
            while let loaded = pendingSearchSnapshot {
                pendingSearchSnapshot = nil
                let index = await Task.detached(priority: .utility) {
                    SearchIndex(media: loaded.media.filter(\.existsInSource), sources: loaded.sources)
                }.value
                if pendingSearchSnapshot == nil {
                    searchIndex = index
                    searchRevision += 1
                }
            }
            searchBuild = nil
        }
    }
}

extension LibraryModel {
    func finishWorkspaceSwitch() async -> SuspendedWorkspaceHistory? {
        precondition(!isForegroundWorking)
        let closing = catalog ?? pendingCatalog
        catalog = nil
        pendingCatalog = nil
        if let sourceScanCommit { await sourceScanCommit.value }
        return await closing?.suspendHistory()
    }

    func performWorkspaceOperation<T: Sendable>(_ operation: (Catalog) async throws -> T) async throws -> T {
        let catalog = try backupCatalog()
        beginProtectedWork()
        defer { endProtectedWork() }
        if let sourceScanCommit { await sourceScanCommit.value }
        return try await operation(catalog)
    }

    func exportBackup(to url: URL) async throws {
        let catalog = try backupCatalog()
        beginProtectedWork()
        defer { endProtectedWork() }
        if let sourceScanCommit { await sourceScanCommit.value }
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
        if let sourceScanCommit { await sourceScanCommit.value }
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
        if let sourceScanCommit { await sourceScanCommit.value }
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
        let protected = try protectedWorkspaceRoots()
        let task = Task.detached(priority: .userInitiated) {
            for source in mappings.values { try WorkspaceDirectory.requireSeparate(source, from: protected) }
            return try backup.preview(mappings: mappings, dataDirectory: directory)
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
        if let sourceScanCommit { await sourceScanCommit.value }
        let protected = try protectedWorkspaceRoots()
        for source in preview.sources.compactMap(\.folder) {
            try WorkspaceDirectory.requireSeparate(source, from: protected)
        }
        try await catalog.restorePortableBackup(backup, preview: preview, dataDirectory: dataDirectory)
        try await refresh(catalog, rebuildSearch: true)
    }

    func saveCompatibilityBackup(from file: URL, to destination: URL) async throws {
        beginProtectedWork()
        defer { endProtectedWork() }
        if let sourceScanCommit { await sourceScanCommit.value }
        try await Task.detached(priority: .userInitiated) {
            try Catalog.saveCompatibilityBackup(from: file, to: destination)
        }.value
    }

    private func backupCatalog() throws -> Catalog {
        guard let catalog, !isForegroundWorking else {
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
            guard let catalog, !isForegroundWorking, backupSettings.isDue(at: date) else { continue }
            beginProtectedWork()
            if let sourceScanCommit { await sourceScanCommit.value }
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
        [dataDirectory] + (try protectedWorkspaceRoots()) + (try await catalog.backupSourceFolders())
    }

    private func beginProtectedWork() {
        precondition(!isForegroundWorking)
        isWorking = true
        foregroundGeneration += 1
        LibraryBackupQuitGuard.begin()
    }

    private func endProtectedWork() {
        isWorking = false
        LibraryBackupQuitGuard.end()
    }
}
