import AppKit
import Foundation
import Observation
import iPreviewCore

private struct WorkspaceRegistry: Codable, Sendable {
    var current: String?
    var directories: [String] = []

    static func read(in directory: URL) throws -> Self {
        do {
            return try JSONDecoder().decode(Self.self, from: Data(contentsOf: file(in: directory)))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return Self()
        }
    }

    static func select(_ url: URL, in directory: URL) throws -> Self {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let lock = try WorkspaceLock(directory: directory, wait: true)
        return try withExtendedLifetime(lock) {
            var registry = try read(in: directory)
            let path = url.path
            registry.directories.removeAll { $0 == path }
            try WorkspaceDirectory.requireSeparate(url, from: registry.directories.map {
                URL(fileURLWithPath: $0, isDirectory: true)
            })
            registry.directories.insert(path, at: 0)
            registry.current = path
            try JSONEncoder().encode(registry).write(to: file(in: directory), options: .atomic)
            return registry
        }
    }

    private static func file(in directory: URL) -> URL { directory.appending(path: "registry.json") }
}

@MainActor
@Observable
final class WorkspaceSession {
    enum Operation {
        case opening, migrating

        var message: String {
            switch self {
            case .opening: "正在打开工作区…"
            case .migrating: "正在复制并校验工作区…"
            }
        }
    }

    let defaultDirectory = URL.applicationSupportDirectory.appending(path: "iPreview", directoryHint: .isDirectory)
    let isolatedDirectory = ProcessInfo.processInfo.environment["IPREVIEW_DATA_DIR"].flatMap { path in
        path.isEmpty ? nil : URL(fileURLWithPath: path, isDirectory: true)
    }
    private let registryDirectory = URL.applicationSupportDirectory.appending(path: "iPreview.Workspaces", directoryHint: .isDirectory)
    private let installation = Bundle.main.bundleURL
    private var registry = WorkspaceRegistry()
    private var started = false
    @ObservationIgnored private var migration: Task<Void, Never>?
    @ObservationIgnored private var suspendedHistory: [URL: SuspendedWorkspaceHistory] = [:]
    private(set) var model: LibraryModel?
    private(set) var operation: Operation?
    private(set) var error: String?
    private(set) var notice: String?
    private(set) var compatibility: CatalogCompatibilityError?

    var recent: [URL] { registry.directories.map { URL(fileURLWithPath: $0, isDirectory: true) } }
    var currentDirectory: URL? { model?.dataDirectory }
    var isIsolated: Bool { isolatedDirectory != nil }

    private func workspaceRoots() throws -> [URL] {
        guard !isIsolated else { return [] }
        let sharedRegistry = try WorkspaceRegistry.read(in: registryDirectory)
        let defaultPath = WorkspaceDirectory.path(defaultDirectory)
        let paths = [defaultPath] + sharedRegistry.directories.filter { $0 != defaultPath }
        return paths.map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    func start() async {
        guard !started else { return }
        started = true
        if let isolatedDirectory {
            await open(isolatedDirectory, mode: .isolated)
            return
        }
        do {
            registry = try WorkspaceRegistry.read(in: registryDirectory)
            if let path = registry.current {
                await open(URL(fileURLWithPath: path, isDirectory: true), mode: .existing)
            } else if FileManager.default.fileExists(atPath: Catalog.catalogFile(in: defaultDirectory).path) {
                await open(defaultDirectory, mode: .existing)
            }
        } catch {
            self.error = error.localizedDescription
        }
    }

    func openDefault() async { await open(defaultDirectory, mode: .defaultLocation) }

    func choose(_ url: URL) async { await open(url, mode: .selected) }

    func switchTo(_ url: URL) async { await open(url, mode: .existing) }

    func isAvailable(_ url: URL) -> Bool {
        FileManager.default.isReadableFile(atPath: Catalog.catalogFile(in: url).path)
            && FileManager.default.isWritableFile(atPath: url.path)
    }

    private func open(_ url: URL, mode: WorkspaceDirectory.Opening) async {
        guard operation == nil, migration == nil else { return }
        if currentDirectory.map(WorkspaceDirectory.path) == WorkspaceDirectory.path(url) {
            error = nil
            compatibility = nil
            notice = "此目录已是当前工作区。"
            return
        }
        let existing = FileManager.default.fileExists(atPath: Catalog.catalogFile(in: url).path)
        await run(.opening) {
            try WorkspaceDirectory.requireSeparate(url, from: [registryDirectory])
            let outgoing = model
            let roots = try workspaceRoots()
            let currentSources = outgoing?.snapshot.sources.map(\.url) ?? []
            let installation = installation
            let openDestination = {
                let catalog = try await Task.detached(priority: .userInitiated) {
                    let otherSources = currentSources + Self.sourceRoots(of: roots, except: url)
                    return try WorkspaceDirectory.open(url, mode: mode, workspaceRoots: roots, sourceRoots: otherSources,
                                                       installation: installation)
                }.value
                _ = try await catalog.snapshot()
                return catalog
            }
            let catalog = if let outgoing {
                try await outgoing.performWorkspaceOperation { _ in try await openDestination() }
            } else {
                try await openDestination()
            }
            try await activate(catalog, at: url, existing: existing)
        }
    }

    func migrate(to destination: URL) {
        guard let model, !model.isWorking, migration == nil, operation == nil else { return }
        migration = Task {
            await run(.migrating) {
                try WorkspaceDirectory.requireSeparate(destination, from: [registryDirectory])
                let roots = try workspaceRoots()
                let installation = installation
                let directory = model.dataDirectory
                let otherSources = await Task.detached(priority: .utility) {
                    Self.sourceRoots(of: roots, except: directory)
                }.value
                let migrated = try await model.performWorkspaceOperation { catalog in
                    try await catalog.migrateWorkspace(to: destination, workspaceRoots: roots,
                                                       sourceRoots: otherSources, installation: installation)
                }
                try await activate(migrated, at: destination, existing: true)
                notice = "已迁移到新工作区，原目录仍可打开。"
            }
            migration = nil
        }
    }

    func cancelMigration() { migration?.cancel() }

    func saveCompatibilitySnapshot(to destination: URL) async {
        guard operation == nil, let compatibility else { return }
        await run(.opening) {
            try await Task.detached(priority: .userInitiated) {
                try Catalog.saveCompatibilityBackup(from: compatibility.file, to: destination)
            }.value
            notice = "旧库快照已保存。"
        }
    }

    private func activate(_ catalog: Catalog, at selected: URL, existing: Bool) async throws {
        let directory = URL(fileURLWithPath: WorkspaceDirectory.path(selected), isDirectory: true)
        if !isIsolated { registry = try WorkspaceRegistry.select(directory, in: registryDirectory) }
        if let previous = model {
            suspendedHistory[previous.dataDirectory] = await previous.finishWorkspaceSwitch()
        }
        if let history = suspendedHistory.removeValue(forKey: directory) {
            await catalog.resumeHistory(history)
        }
        model = LibraryModel(directory: directory, catalog: catalog, existing: existing, isolated: isIsolated) { [weak self] in
            guard let self else { return [] }
            return try self.workspaceRoots() + [self.registryDirectory, self.installation]
        }
    }

    private func run(_ kind: Operation, work: () async throws -> Void) async {
        operation = kind
        error = nil
        notice = nil
        compatibility = nil
        LibraryBackupQuitGuard.begin()
        defer {
            operation = nil
            LibraryBackupQuitGuard.end()
        }
        do {
            try await work()
        } catch is CancellationError {
            notice = "已取消迁移。"
        } catch let compatibility as CatalogCompatibilityError {
            self.compatibility = compatibility
            error = compatibility.localizedDescription
        } catch {
            self.error = error.localizedDescription
        }
    }

    private nonisolated static func sourceRoots(of workspaces: [URL], except selected: URL) -> [URL] {
        let selectedPath = WorkspaceDirectory.path(selected)
        return workspaces.filter { WorkspaceDirectory.path($0) != selectedPath }.flatMap { directory in
            // Unavailable workspaces retain their protected directory but cannot supply a local source list.
            (try? WorkspaceDirectory.sourceFolders(in: directory)) ?? []
        }
    }
}
