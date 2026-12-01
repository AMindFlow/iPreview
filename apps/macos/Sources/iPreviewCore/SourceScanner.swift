import Foundation

public struct ScanEntry: Sendable {
    public let relativePath: String
    public let kind: MediaKind
    var videoWork: VideoWorkMembership?
}

public struct ImportCandidate: Identifiable, Sendable {
    public var id: Layout { layout }

    public let layout: Layout
    public let entries: [ScanEntry]

    public var videoWorkCount: Int { entries.count { if case .video = $0.videoWork { true } else { false } } }

    public var albumCount: Int {
        Set(entries.map { entry in
            entry.relativePath.split(separator: "/").prefix(layout.albumDepth).joined(separator: "/")
        }).count
    }
}

public struct SourceScanIssue: Sendable, Identifiable, Equatable {
    public var id: String { path }
    public let path: String
    public let reason: String
}

public struct SourceScanSummary: Sendable, Equatable {
    public let ignoredCount: Int
    public let issues: [SourceScanIssue]
}

public struct SourceScan: Sendable {
    public let entries: [ScanEntry]
    public let summary: SourceScanSummary

    public func matches(_ snapshot: LibrarySnapshot, for source: Source) -> Bool {
        guard source.isAvailable, summary.issues.isEmpty else { return false }
        let indexed = snapshot.media.filter { $0.source.id == source.id && $0.existsInSource }
        guard indexed.count == entries.count else { return false }
        let indexedKinds = Dictionary(uniqueKeysWithValues: indexed.map { (Data($0.relativePath.utf8), $0.kind) })
        guard entries.allSatisfy({ indexedKinds[Data($0.relativePath.utf8)] == $0.kind }) else { return false }
        return VideoWorkIndex.matches(snapshot.videoWorks.filter { $0.video.source.id == source.id }, entries: entries)
    }
}

public struct SourceInspection: Identifiable, Sendable {
    public var id: String { root.path }

    public let root: URL
    public let candidates: [ImportCandidate]
    private let diagnostics: Diagnostics

    fileprivate init(root: URL, candidates: [ImportCandidate], diagnostics: Diagnostics) {
        self.root = root
        self.candidates = candidates
        self.diagnostics = diagnostics
    }

    public func summary(for candidate: ImportCandidate) -> SourceScanSummary {
        diagnostics.summary(including: candidate.entries)
    }
}

private struct Diagnostics: Sendable {
    var ignored: Set<String> = []
    var observedMedia: Set<String> = []
    var failures: [String: String] = [:]

    func summary(including entries: [ScanEntry]) -> SourceScanSummary {
        let excludedMedia = observedMedia.subtracting(entries.lazy.map(\.relativePath))
        let issues = failures.keys.sorted().map { SourceScanIssue(path: $0, reason: failures[$0]!) }
        return SourceScanSummary(ignoredCount: ignored.union(excludedMedia).count, issues: issues)
    }
}

public enum ScanError: LocalizedError {
    case inaccessibleRoot(String)
    case noSupportedMedia
    case overlappingCatalog
    case duplicateSource
    case incomplete(path: String, reason: String)

    public var errorDescription: String? {
        switch self {
        case .inaccessibleRoot(let name): "无法读取媒体源「\(name)」。请确认磁盘已连接并允许访问。"
        case .noSupportedMedia: "此目录未发现支持的媒体或专辑结构。"
        case .overlappingCatalog: "请选择应用数据目录之外的媒体目录。"
        case .duplicateSource: "这个目录已登记为另一个媒体源。"
        case .incomplete(let path, let reason): "未能完成扫描：\(path)。\(reason)"
        }
    }
}

public enum SourceScanner {
    private static let keys: Set<URLResourceKey> = [
        .isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .isHiddenKey,
    ]

    public static func inspect(_ selected: URL, dataDirectory: URL) throws -> SourceInspection {
        let root = try validatedRoot(selected, dataDirectory: dataDirectory)
        let (levels, diagnostics) = try scanLevels(root, through: Layout.multiCreator.albumDepth)
        let candidates = [Layout.creator, .multiCreator].compactMap { layout in
            let files = levels[layout.albumDepth]
            return files.isEmpty ? nil : ImportCandidate(layout: layout, entries: files)
        }
        if !candidates.isEmpty { return SourceInspection(root: root, candidates: candidates, diagnostics: diagnostics) }
        guard !levels[0].isEmpty else { throw ScanError.noSupportedMedia }
        return SourceInspection(root: root, candidates: [ImportCandidate(layout: .flat, entries: levels[0])],
                                diagnostics: diagnostics)
    }

    public static func inspectVideoWork(_ selected: URL, dataDirectory: URL) throws -> VideoWorkRecognition {
        let root = try validatedRoot(selected, dataDirectory: dataDirectory)
        return try probeVideoWork(root, children: readRoot(root))
    }

    public static func rescan(_ source: Source) throws -> [ScanEntry] {
        try scan(source).entries
    }

    public static func scan(_ source: Source) throws -> SourceScan {
        let depth = source.layout.albumDepth
        let (levels, diagnostics) = try scanLevels(source.url, through: depth, retainingLayoutDepth: true)
        let workEntries = levels.flatMap { level in level.filter { $0.videoWork != nil } }
        let workPaths = Set(workEntries.map(\.relativePath))
        let entries = levels[depth].filter { !workPaths.contains($0.relativePath) } + workEntries
        return SourceScan(entries: entries, summary: diagnostics.summary(including: entries))
    }

    public static func isRootAvailable(_ source: Source) -> Bool {
        isReadableRoot(source.url)
    }

    public static func monitoringIdentity(_ source: Source) -> String? {
        try? rootIdentity(source.url)
    }

    static func rootIdentity(_ url: URL) throws -> String {
        guard isReadableRoot(url) else { throw ScanError.inaccessibleRoot(url.lastPathComponent) }
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard let volume = attributes[.systemNumber] as? NSNumber,
              let inode = attributes[.systemFileNumber] as? NSNumber else {
            throw ScanError.inaccessibleRoot(url.lastPathComponent)
        }
        return "\(volume):\(inode)"
    }

    static func confirmedMissing(_ path: String, in source: Source) throws -> Bool {
        var url = source.url
        for component in path.split(separator: "/", omittingEmptySubsequences: false) {
            guard !component.isEmpty, component != ".", component != ".." else { throw FileError.unavailable }
            url.appendPathComponent(String(component))
            do {
                let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
                guard attributes[.type] as? FileAttributeType != .typeSymbolicLink else { return false }
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
                return true
            }
        }
        return false
    }

    private static func isReadableRoot(_ url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: keys) else { return false }
        return values.isDirectory == true && values.isSymbolicLink != true
            && hasUnredirectedPath(url)
            && FileManager.default.isReadableFile(atPath: url.path)
    }

    private static func readRoot(
        _ url: URL, read: (URL) throws -> [(URL, URLResourceValues)] = { try children(of: $0) }
    ) throws -> [(URL, URLResourceValues)] {
        guard isReadableRoot(url) else { throw ScanError.inaccessibleRoot(url.lastPathComponent) }
        do {
            return try read(url)
        } catch {
            throw ScanError.inaccessibleRoot(url.lastPathComponent)
        }
    }

    static func validatedRoot(_ selected: URL, dataDirectory: URL) throws -> URL {
        let root = selected.standardizedFileURL.resolvingSymlinksInPath()
        let dataPath = dataDirectory.standardizedFileURL.resolvingSymlinksInPath().path
        if dataPath == root.path || dataPath.hasPrefix(root.path == "/" ? "/" : root.path + "/")
            || root.path.hasPrefix(dataPath + "/") {
            throw ScanError.overlappingCatalog
        }
        return root
    }

    private static func scanLevels(
        _ root: URL, through maximumDepth: Int, retainingLayoutDepth: Bool = false
    ) throws -> ([[ScanEntry]], Diagnostics) {
        var levels = Array(repeating: [ScanEntry](), count: maximumDepth + 1)
        var diagnostics = Diagnostics()
        var readings: [URL: Result<[(URL, URLResourceValues)], Error>] = [:]
        var relativeDirectories = [root: ""]

        func read(_ directory: URL) throws -> [(URL, URLResourceValues)] {
            if let reading = readings[directory] { return try reading.get() }
            let parent = relativeDirectories[directory]!
            func path(of url: URL) -> String {
                parent.isEmpty ? url.lastPathComponent : parent + "/" + url.lastPathComponent
            }
            let reading = Result {
                try children(of: directory, onEntry: { url, values in
                    let relativePath = path(of: url)
                    let skipped = isSkipped(url, values)
                    if values.isDirectory == true && !skipped {
                        relativeDirectories[url] = relativePath
                        return
                    }
                    if values.isRegularFile == true, !skipped, MediaKind(extension: url.pathExtension) != nil {
                        diagnostics.observedMedia.insert(relativePath)
                    } else {
                        diagnostics.ignored.insert(relativePath)
                    }
                }, onError: { url, error in
                    diagnostics.failures[path(of: url)] = error.localizedDescription
                })
            }
            readings[directory] = reading
            if case .failure(let error) = reading {
                diagnostics.failures[parent] = error.localizedDescription
            }
            return try reading.get()
        }

        func scan(_ directory: URL, children values: [(URL, URLResourceValues)], prefix: [String],
                  recognizeWorks: Bool) {
            var recognizeChildWorks = recognizeWorks
            if recognizeWorks, case .recognized(let work) = try? probeVideoWork(directory, children: values, read: read) {
                let indexed = work.indexEntries(prefix: prefix)
                let included = Set(indexed.map(\.relativePath))
                let extras = entries(in: values, prefix: prefix).filter { !included.contains($0.relativePath) }
                levels[prefix.count] += indexed + extras
                guard retainingLayoutDepth else { return }
                // A saved layout can contain ordinary media at an additional level inside a work.
                recognizeChildWorks = false
            } else {
                levels[prefix.count] += entries(in: values, prefix: prefix)
            }
            guard prefix.count < maximumDepth else { return }
            for (child, resource) in values where resource.isDirectory == true {
                guard let children = try? read(child) else { continue }
                scan(child, children: children, prefix: prefix + [child.lastPathComponent],
                     recognizeWorks: recognizeChildWorks)
            }
        }
        scan(root, children: try readRoot(root, read: read), prefix: [], recognizeWorks: true)
        return (levels, diagnostics)
    }

    private static func probeVideoWork(
        _ root: URL, children values: [(URL, URLResourceValues)],
        read: (URL) throws -> [(URL, URLResourceValues)] = { try children(of: $0) }
    ) throws -> VideoWorkRecognition {
        do {
            var files = entries(in: values, prefix: [])
            let folders = try values.filter { $0.1.isDirectory == true }.map { folder, _ in
                (name: folder.lastPathComponent, children: try read(folder))
            }
            for folder in folders {
                files += entries(in: folder.children, prefix: [folder.name])
            }
            guard files.contains(where: { $0.kind == .video }) else { return .unrecognized }
            for folder in folders {
                for (book, attributes) in folder.children where attributes.isDirectory == true {
                    files += entries(in: try read(book), prefix: [folder.name, book.lastPathComponent])
                }
            }
            return VideoWork.recognize(root: root, entries: files)
        } catch let error as CocoaError where error.code == .fileReadNoPermission {
            // The normal scan still reports errors in directories within its layout.
            return .unrecognized
        }
    }

    private static func children(
        of directory: URL, onEntry: ((URL, URLResourceValues) -> Void)? = nil,
        onError: ((URL, Error) -> Void)? = nil
    ) throws -> [(URL, URLResourceValues)] {
        guard hasUnredirectedPath(directory) else { throw FileError.unavailable }
        let urls = try FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsPackageDescendants]
        )
        return try urls.compactMap { url in
            do {
                let values = try url.resourceValues(forKeys: keys)
                onEntry?(url, values)
                return isSkipped(url, values) ? nil : (url, values)
            } catch {
                guard let onError else { throw error }
                onError(url, error)
                return nil
            }
        }
    }

    private static func isSkipped(_ url: URL, _ values: URLResourceValues) -> Bool {
        values.isSymbolicLink == true || values.isHidden == true || url.lastPathComponent.hasPrefix(".")
    }

    private static func entries(in children: [(URL, URLResourceValues)], prefix: [String]) -> [ScanEntry] {
        children.compactMap { url, values in
            guard values.isRegularFile == true, let kind = MediaKind(extension: url.pathExtension) else { return nil }
            return ScanEntry(relativePath: (prefix + [url.lastPathComponent]).joined(separator: "/"), kind: kind)
        }
    }
}
