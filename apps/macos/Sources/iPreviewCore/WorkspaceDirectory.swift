import CryptoKit
import Darwin
import Foundation

public enum WorkspaceDirectoryError: LocalizedError {
    case unsafe(URL)
    case occupied(URL)
    case unavailable(URL)
    case overlap(URL)
    case unknown(URL)
    case pendingRename
    case copyMismatch(URL)

    public var errorDescription: String? {
        switch self {
        case .unsafe(let url): "请选择本机的普通目录：\(url.path)"
        case .occupied(let url): "此工作区已在另一个 iPreview 进程中打开：\(url.path)"
        case .unavailable(let url): "工作区目录或数据库不可用：\(url.path)"
        case .overlap(let url): "工作区、应用安装位置和媒体源必须位于互不包含的目录：\(url.path)"
        case .unknown(let url): "请选择已有 iPreview 工作区或空目录：\(url.path)"
        case .pendingRename: "请先处理工作区中待恢复的源文件重命名，再迁移工作区。"
        case .copyMismatch(let url): "迁移副本校验失败：\(url.path)"
        }
    }
}

public final class WorkspaceLock: Sendable {
    static let name = ".ipreview-workspace.lock"
    private let descriptor: Int32

    public init(directory: URL, wait: Bool = false) throws {
        let lock = directory.appending(path: Self.name)
        let fd = open(lock.path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        do {
            guard Self.isLeaseFile(fd) else { throw WorkspaceDirectoryError.unsafe(lock) }
            if flock(fd, wait ? LOCK_EX : LOCK_EX | LOCK_NB) != 0 {
                if errno == EWOULDBLOCK { throw WorkspaceDirectoryError.occupied(directory) }
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        } catch {
            close(fd)
            throw error
        }
        descriptor = fd
    }

    public static func isHeld(in directory: URL) throws -> Bool {
        let lock = directory.appending(path: name)
        let fd = open(lock.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else {
            let failure = errno
            if [ENOENT, ENOTDIR, EACCES, EPERM, ELOOP].contains(failure) { return false }
            throw POSIXError(POSIXErrorCode(rawValue: failure) ?? .EIO)
        }
        defer { close(fd) }
        guard isLeaseFile(fd), flock(fd, LOCK_EX | LOCK_NB) != 0 else { return false }
        let failure = errno
        if failure == EWOULDBLOCK { return true }
        throw POSIXError(POSIXErrorCode(rawValue: failure) ?? .EIO)
    }

    private static func isLeaseFile(_ descriptor: Int32) -> Bool {
        var attributes = stat()
        return fstat(descriptor, &attributes) == 0 && attributes.st_mode & S_IFMT == S_IFREG
            && attributes.st_nlink == 1
    }

    deinit { close(descriptor) }
}

public enum WorkspaceDirectory {
    public static let backupSettingsName = "library-backup-settings.json"
    public static let mediaOriginalsName = "Media Originals"
    static let photoOriginalsName = "Photo Originals"

    public enum Opening: Sendable {
        case existing
        case selected
        case defaultLocation
        case isolated
    }

    public static func open(_ selected: URL, mode: Opening, workspaceRoots: [URL], sourceRoots: [URL],
                            installation: URL, appBundle: Bundle = .main) throws -> Catalog {
        let otherWorkspaces = workspaceRoots.filter { path($0) != path(selected) }
        try requireSeparate(selected, from: otherWorkspaces + sourceRoots + [installation])
        let directory = try prepare(selected, mode: mode)
        try validateContents(of: directory, mode: mode)
        if try itemType(Catalog.catalogFile(in: directory)) == .typeRegular {
            _ = try sourceFolders(in: directory, appBundle: appBundle)
        }
        let lease = try WorkspaceLock(directory: directory)
        try validateContents(of: directory, mode: mode)
        if try itemType(Catalog.catalogFile(in: directory)) == .typeRegular {
            let storedSources = try sourceFolders(in: directory, appBundle: appBundle)
            for source in storedSources {
                try requireSeparate(source, from: [directory, installation] + otherWorkspaces)
            }
        }
        return try Catalog(directory: directory, appBundle: appBundle, workspaceLock: lease)
    }

    public static func sourceFolders(in directory: URL, appBundle: Bundle = .main) throws -> [URL] {
        let file = Catalog.catalogFile(in: directory)
        guard try itemType(file) != nil else { return [] }
        try validateDatabaseFiles(in: directory)
        let schemaURL = try Catalog.migrationURL(named: "verify-catalog", in: appBundle)
        let schema = try String(contentsOf: schemaURL, encoding: .utf8)
        do {
            let database = try Database(url: file, readOnly: true)
            return try database.transaction(write: false) {
                let version = try Catalog.catalogVersion(in: database, file: file, schema: schema)
                guard version > 0 else {
                    throw CatalogCompatibilityError(file: file, reason: "未识别到 iPreview 工作区的资料库结构。")
                }
                return try database.select("SELECT path FROM sources") {
                    URL(fileURLWithPath: textColumn($0, 0), isDirectory: true)
                }
            }
        } catch let error as SQLiteError where error.isIncompatible {
            throw CatalogCompatibilityError(file: file, reason: error.localizedDescription)
        }
    }

    public static func requireSeparate(_ folder: URL, from protected: [URL]) throws {
        let normalized = folder.standardizedFileURL.resolvingSymlinksInPath()
        let volume = try? normalized.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
        let compareCase = volume?.volumeSupportsCaseSensitiveNames ?? true
        func components(_ url: URL) -> [String] {
            url.standardizedFileURL.resolvingSymlinksInPath().pathComponents.map {
                let name = $0.precomposedStringWithCanonicalMapping
                return compareCase ? name : name.lowercased()
            }
        }
        let candidate = components(normalized)
        for root in protected {
            let parent = components(root)
            if candidate.starts(with: parent) || parent.starts(with: candidate) {
                throw WorkspaceDirectoryError.overlap(root)
            }
        }
    }

    public static func path(_ directory: URL) -> String {
        directory.standardizedFileURL.resolvingSymlinksInPath().path
    }

    static func prepare(_ selected: URL, mode: Opening) throws -> URL {
        guard selected.isFileURL else { throw WorkspaceDirectoryError.unsafe(selected) }
        let normalized = selected.standardizedFileURL
        let directory = normalized.resolvingSymlinksInPath()
        let systemResolvedPath = ["/private/tmp", "/private/var"].contains {
            normalized.path == $0 || normalized.path.hasPrefix($0 + "/")
        } ? String(normalized.path.dropFirst("/private".count)) : normalized.path
        guard mode == .isolated || systemResolvedPath == directory.path else {
            throw WorkspaceDirectoryError.unsafe(selected)
        }
        if mode == .defaultLocation || mode == .isolated {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        guard try itemType(directory) != nil else { throw WorkspaceDirectoryError.unavailable(directory) }
        let values = try directory.resourceValues(forKeys: [.isDirectoryKey, .volumeIsLocalKey])
        guard values.isDirectory == true, values.volumeIsLocal == true else {
            throw WorkspaceDirectoryError.unsafe(selected)
        }
        return directory
    }

    static func contents(of directory: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { $0 != WorkspaceLock.name }
    }

    private static func validateContents(of directory: URL, mode: Opening) throws {
        try validateDatabaseFiles(in: directory)
        guard try itemType(Catalog.catalogFile(in: directory)) == nil else { return }
        if mode == .existing { throw WorkspaceDirectoryError.unavailable(directory) }
        if try !contents(of: directory).isEmpty { throw WorkspaceDirectoryError.unknown(directory) }
    }

    private static func validateDatabaseFiles(in directory: URL) throws {
        let file = Catalog.catalogFile(in: directory)
        for candidate in [file] + ["-wal", "-shm", "-journal"].map({ URL(fileURLWithPath: file.path + $0) }) {
            do {
                let attributes = try FileManager.default.attributesOfItem(atPath: candidate.path)
                guard attributes[.type] as? FileAttributeType == .typeRegular,
                      attributes[.referenceCount] as? Int == 1 else {
                    throw WorkspaceDirectoryError.unsafe(candidate)
                }
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
                continue
            }
        }
    }

    fileprivate static func itemType(_ file: URL) throws -> FileAttributeType? {
        do {
            return try FileManager.default.attributesOfItem(atPath: file.path)[.type] as? FileAttributeType
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return nil
        }
    }
}

extension Catalog {
    public func migrateWorkspace(to selected: URL, workspaceRoots: [URL], sourceRoots: [URL],
                                 installation: URL, appBundle: Bundle = .main) throws -> Catalog {
        try Task.checkCancellation()
        let target = try WorkspaceDirectory.prepare(selected, mode: .selected)
        let sources = try backupSourceFolders()
        try WorkspaceDirectory.requireSeparate(target, from: [directory, installation] + workspaceRoots + sources + sourceRoots)
        guard try database.select("SELECT 1 FROM pending_rename", row: { _ in true }).isEmpty else {
            throw WorkspaceDirectoryError.pendingRename
        }
        guard try WorkspaceDirectory.contents(of: target).isEmpty else { throw WorkspaceDirectoryError.unknown(target) }
        let lease = try WorkspaceLock(directory: target)
        guard try WorkspaceDirectory.contents(of: target).isEmpty else { throw WorkspaceDirectoryError.unknown(target) }

        let files = FileManager.default
        let stage = target.appending(path: ".ipreview-migration-\(UUID())", directoryHint: .isDirectory)
        try files.createDirectory(at: stage, withIntermediateDirectories: false)
        let stagedDatabase = Self.catalogFile(in: stage)
        var published: [URL] = []
        do {
            try writeWorkspaceDatabase(to: stagedDatabase)
            let settings = [WorkspaceDirectory.backupSettingsName, Self.districtFileName, Self.disabledDistrictFileName]
            let histories = [Mp3MetadataHistory.directoryName, WorkspaceDirectory.mediaOriginalsName,
                             WorkspaceDirectory.photoOriginalsName]
            let managed = settings + histories
            for name in managed {
                let original = directory.appending(path: name)
                guard let kind = try WorkspaceDirectory.itemType(original) else { continue }
                let expected: FileAttributeType = settings.contains(name) ? .typeRegular : .typeDirectory
                guard kind == expected else { throw WorkspaceDirectoryError.unsafe(original) }
                try Self.copyWorkspaceItem(from: original, to: stage.appending(path: name))
            }
            guard try WorkspaceDirectory.contents(of: target) == [stage.lastPathComponent] else {
                throw WorkspaceDirectoryError.unknown(target)
            }
            try Task.checkCancellation()
            // Commit the catalog last. Until it is published, a partial destination cannot be opened.
            for name in managed + [stagedDatabase.lastPathComponent] {
                let candidate = stage.appending(path: name)
                guard files.fileExists(atPath: candidate.path) else { continue }
                let destination = target.appending(path: name)
                try files.moveItem(at: candidate, to: destination)
                published.append(destination)
            }
            try files.removeItem(at: stage)
            return try Catalog(directory: target, appBundle: appBundle, workspaceLock: lease)
        } catch {
            for item in published.reversed() where files.fileExists(atPath: item.path) { try files.removeItem(at: item) }
            if files.fileExists(atPath: stage.path) { try files.removeItem(at: stage) }
            throw error
        }
    }

    private func writeWorkspaceDatabase(to url: URL) throws {
        let snapshot = try Database(url: url)
        try database.backup(to: snapshot)
        try snapshot.script("PRAGMA journal_mode = DELETE")
        guard try snapshot.select("PRAGMA quick_check", row: { textColumn($0, 0) }) == ["ok"],
              try snapshot.select("PRAGMA foreign_key_check", row: { _ in true }).isEmpty else {
            throw WorkspaceDirectoryError.copyMismatch(url)
        }
    }

    private static func copyWorkspaceItem(from source: URL, to destination: URL) throws {
        try Task.checkCancellation()
        let files = FileManager.default
        switch try WorkspaceDirectory.itemType(source) {
        case .typeDirectory:
            try files.createDirectory(at: destination, withIntermediateDirectories: false)
            for name in try files.contentsOfDirectory(atPath: source.path) {
                try copyWorkspaceItem(from: source.appending(path: name), to: destination.appending(path: name))
            }
        case .typeRegular:
            let original = try digest(source)
            try files.copyItem(at: source, to: destination)
            guard try digest(destination) == original, try digest(source) == original else {
                throw WorkspaceDirectoryError.copyMismatch(source)
            }
        default: throw WorkspaceDirectoryError.unsafe(source)
        }
    }

    private static func digest(_ file: URL) throws -> SHA256.Digest {
        let stream = try FileHandle(forReadingFrom: file)
        defer { try? stream.close() }
        var hash = SHA256()
        while let data = try stream.read(upToCount: 1024 * 1024), !data.isEmpty {
            try Task.checkCancellation()
            hash.update(data: data)
        }
        return hash.finalize()
    }
}
