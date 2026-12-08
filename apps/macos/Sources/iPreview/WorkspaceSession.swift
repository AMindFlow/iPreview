import AppKit
import Foundation
import Observation
import iPreviewCore

private struct WorkspaceRegistry: Codable, Equatable, Sendable {
    enum Removal: Sendable {
        case directory(URL), unavailable
    }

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
        try update(in: directory) { registry in
            let path = url.path
            registry.directories.removeAll { $0 == path }
            try WorkspaceDirectory.requireSeparate(url, from: registry.directories.map {
                URL(fileURLWithPath: $0, isDirectory: true)
            })
            registry.directories.insert(path, at: 0)
            registry.current = path
        }
    }

    static func remove(_ selection: Removal, protecting current: URL, in directory: URL) throws -> (Self, Int) {
        var count = 0
        let registry = try update(in: directory) { registry in
            let sameAsCurrent = match(current)
            let shouldRemove: (URL) -> Bool
            switch selection {
            case .directory(let url): shouldRemove = match(url)
            case .unavailable: shouldRemove = { !isAvailable($0) }
            }
            let removed = Set(registry.directories.filter { path in
                let url = URL(fileURLWithPath: path, isDirectory: true)
                return !sameAsCurrent(url) && shouldRemove(url)
            })
            count = registry.directories.count
            registry.directories.removeAll { removed.contains($0) }
            count -= registry.directories.count
            if let last = registry.current, removed.contains(last) {
                registry.current = registry.directories.first {
                    sameAsCurrent(URL(fileURLWithPath: $0, isDirectory: true))
                } ?? registry.directories.first
            }
        }
        return (registry, count)
    }

    static func isAvailable(_ url: URL) -> Bool {
        FileManager.default.isReadableFile(atPath: Catalog.catalogFile(in: url).path)
            && FileManager.default.isWritableFile(atPath: url.path)
    }

    static func match(_ url: URL) -> (URL) -> Bool {
        let path = WorkspaceDirectory.path(url)
        let normalized = URL(fileURLWithPath: path, isDirectory: true)
        let volume = try? normalized.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
        let ignoreCase = volume?.volumeSupportsCaseSensitiveNames == false
        return { candidate in
            let candidate = WorkspaceDirectory.path(candidate)
            return ignoreCase ? path.lowercased() == candidate.lowercased() : path == candidate
        }
    }

    private static func update(in directory: URL, _ edit: (inout Self) throws -> Void) throws -> Self {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let lock = try WorkspaceLock(directory: directory, wait: true)
        return try withExtendedLifetime(lock) {
            let previous = try read(in: directory)
            var registry = previous
            try edit(&registry)
            if registry != previous {
                try JSONEncoder().encode(registry).write(to: file(in: directory), options: .atomic)
            }
            return registry
        }
    }

    private static func file(in directory: URL) -> URL { directory.appending(path: "registry.json") }
}

@MainActor
@Observable
final class WorkspaceSession {
    enum Operation {
        case opening, migrating, updatingRegistrations

        var message: String {
            switch self {
            case .opening: "正在打开工作区…"
            case .migrating: "正在复制并校验工作区…"
            case .updatingRegistrations: "正在更新工作区登记…"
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

    var inactiveRegistrations: [URL] {
        guard let currentDirectory else { return recent }
        let isCurrent = WorkspaceRegistry.match(currentDirectory)
        return recent.filter { !isCurrent($0) }
    }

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

    func isAvailable(_ url: URL) -> Bool { WorkspaceRegistry.isAvailable(url) }

    func removeRegistration(_ url: URL) async { await removeRegistrations(.directory(url)) }

    func cleanUnavailableRegistrations() async { await removeRegistrations(.unavailable) }

    private func removeRegistrations(_ selection: WorkspaceRegistry.Removal) async {
        guard !isIsolated, operation == nil, migration == nil, let model, !model.isWorking else { return }
        let current = model.dataDirectory
        let directory = registryDirectory
        await run(.updatingRegistrations) {
            let (updated, count) = try await Task.detached(priority: .userInitiated) {
                try WorkspaceRegistry.remove(selection, protecting: current, in: directory)
            }.value
            registry = updated
            switch selection {
            case .directory(let url):
                notice = count > 0 ? "已移除「\(url.lastPathComponent)」的工作区登记。" : "没有可移除的登记。"
            case .unavailable:
                notice = count > 0 ? "已清理 \(count) 条当前不可访问的工作区登记。" : "没有需要清理的登记。"
            }
        }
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
