import AppKit
import Foundation
import iPreviewCore

@MainActor
final class LibraryBackupQuitGuard: NSObject, NSApplicationDelegate {
    private static var pending = 0
    private static var waitingApplication: NSApplication?

    static func begin() { pending += 1 }

    static func end() {
        precondition(pending > 0)
        pending -= 1
        if pending == 0, let application = waitingApplication {
            waitingApplication = nil
            application.reply(toApplicationShouldTerminate: true)
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard Self.pending > 0 else { return .terminateNow }
        Self.waitingApplication = sender
        return .terminateLater
    }
}

struct LibraryBackupSettings: Codable {
    var folder: URL?
    var interval: LibraryBackupInterval = .day
    var lastBackupAt: Date?
    var monthlyAnchorDay: Int?

    init() {}

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        folder = try values.decodeIfPresent(URL.self, forKey: .folder)
        interval = try values.decodeIfPresent(LibraryBackupInterval.self, forKey: .interval) ?? .day
        lastBackupAt = try values.decodeIfPresent(Date.self, forKey: .lastBackupAt)
        monthlyAnchorDay = try values.decodeIfPresent(Int.self, forKey: .monthlyAnchorDay)
        if let monthlyAnchorDay, !(1...31).contains(monthlyAnchorDay) {
            throw DecodingError.dataCorruptedError(forKey: .monthlyAnchorDay, in: values,
                                                   debugDescription: "备份日必须在 1–31 之间。")
        }
    }

    static func read(in directory: URL) throws -> Self {
        do {
            return try JSONDecoder().decode(Self.self, from: Data(contentsOf: file(in: directory)))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return Self()
        }
    }

    func save(in directory: URL) throws {
        try JSONEncoder().encode(self).write(to: Self.file(in: directory), options: .atomic)
    }

    private static func file(in directory: URL) -> URL {
        directory.appending(path: WorkspaceDirectory.backupSettingsName)
    }

    func isDue(at date: Date) -> Bool {
        guard folder != nil else { return false }
        guard let lastBackupAt else { return true }
        return date >= interval.next(after: lastBackupAt, monthlyAnchorDay: monthlyAnchorDay)
    }

    mutating func recordBackup(at date: Date) {
        lastBackupAt = date
        if interval == .month, monthlyAnchorDay == nil {
            monthlyAnchorDay = Calendar.backupCalendar.component(.day, from: date)
        }
    }
}

enum LibraryBackupFiles {
    static func write(_ data: Data, to url: URL, outside protected: [URL]) throws {
        let folder = try destinationFolder(url.deletingLastPathComponent(), outside: protected)
        let file = folder.appending(path: url.lastPathComponent)
        _ = try isExistingRegularFile(file)
        try data.write(to: file, options: .atomic)
    }

    static func mostRecentArchiveDate(in selected: URL, outside protected: [URL]) throws -> Date? {
        let directory = try destinationFolder(selected, outside: protected)
        guard let archive = try archives(in: directory).max(by: { $0.date < $1.date }) else { return nil }
        return try archive.file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }

    static func writeAutomatic(_ data: Data, in selected: URL, outside protected: [URL], date: Date) throws -> String? {
        let manager = FileManager.default
        let directory = try destinationFolder(selected, outside: protected)
        let latest = directory.appending(path: "ipreview-latest.json")
        _ = try isExistingRegularFile(latest)
        let existing = try archives(in: directory)

        let name = "ipreview-" + archiveFormatter().string(from: date) + ".json"
        let archive = directory.appending(path: name)
        let temporary = directory.appending(path: ".ipreview-\(UUID()).tmp")
        defer {
            if manager.fileExists(atPath: temporary.path) { try? manager.removeItem(at: temporary) }
        }
        try data.write(to: temporary, options: .withoutOverwriting)
        try manager.moveItem(at: temporary, to: archive)
        do {
            try data.write(to: latest, options: .atomic)
        } catch {
            try? manager.removeItem(at: archive)
            throw error
        }

        let ordered = (existing + [(archive, date)]).sorted { $0.date > $1.date }
        do {
            for old in ordered.dropFirst(7) { try manager.removeItem(at: old.file) }
            return nil
        } catch {
            return "备份已保存，但清理历史快照失败。\(error.localizedDescription)"
        }
    }

    private static func archives(in directory: URL) throws -> [(file: URL, date: Date)] {
        let timestamp = archiveFormatter()
        let oldDay = formatter("yyyy-MM-dd", in: .current)
        return try FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles]
        ).compactMap { url in
            let name = url.lastPathComponent
            guard name.hasPrefix("ipreview-"), name.hasSuffix(".json") else { return nil }
            let stamp = String(name.dropFirst("ipreview-".count).dropLast(".json".count))
            let format = stamp.count == 10 ? oldDay : timestamp
            guard let date = format.date(from: stamp), format.string(from: date) == stamp else { return nil }
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true else { return nil }
            return (url, date)
        }
    }

    private static func destinationFolder(_ folder: URL, outside protected: [URL]) throws -> URL {
        guard folder.isFileURL else { throw LibraryBackupError.unsafeFolder }
        let physical = folder.standardizedFileURL.resolvingSymlinksInPath()
        let values = try physical.resourceValues(forKeys: [.isDirectoryKey, .volumeIsLocalKey,
                                                           .volumeSupportsCaseSensitiveNamesKey])
        guard values.isDirectory == true, values.volumeIsLocal == true else { throw LibraryBackupError.unsafeFolder }
        let caseSensitive = values.volumeSupportsCaseSensitiveNames ?? true
        let path = caseSensitive ? physical.path : physical.path.lowercased()
        for url in protected {
            let resolved = url.standardizedFileURL.resolvingSymlinksInPath().path
            let parent = caseSensitive ? resolved : resolved.lowercased()
            if path == parent || path.hasPrefix(parent == "/" ? "/" : parent + "/") {
                throw LibraryBackupError.protectedDestination
            }
        }
        return physical
    }

    private static func isExistingRegularFile(_ url: URL) throws -> Bool {
        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular else {
                throw LibraryBackupError.unsafeFolder
            }
            return true
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return false
        }
    }

    private static func archiveFormatter() -> DateFormatter {
        formatter("yyyy-MM-dd'T'HHmmssSSS'Z'", in: TimeZone(secondsFromGMT: 0)!)
    }

    private static func formatter(_ format: String, in timeZone: TimeZone) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.dateFormat = format
        return formatter
    }
}
