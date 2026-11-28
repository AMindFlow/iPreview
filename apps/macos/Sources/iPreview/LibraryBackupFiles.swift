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

    static func read(in directory: URL) throws -> Self {
        do {
            return try JSONDecoder().decode(Self.self, from: Data(contentsOf: file(in: directory)))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return Self(folder: nil)
        }
    }

    func save(in directory: URL) throws {
        try JSONEncoder().encode(self).write(to: Self.file(in: directory), options: .atomic)
    }

    private static func file(in directory: URL) -> URL {
        directory.appending(path: "library-backup-settings.json")
    }
}

enum LibraryBackupFiles {
    static func write(_ data: Data, to url: URL, outside protected: [URL]) throws {
        let folder = try destinationFolder(url.deletingLastPathComponent(), outside: protected)
        let file = folder.appending(path: url.lastPathComponent)
        _ = try isExistingRegularFile(file)
        try data.write(to: file, options: .atomic)
    }

    static func dayLabel(_ date: Date) -> String {
        dayFormatter().string(from: date)
    }

    static func writeAutomatic(_ data: Data, in selected: URL, outside protected: [URL], date: Date,
                               updateLatest: Bool = true) throws {
        let directory = try destinationFolder(selected, outside: protected)
        let day = dayFormatter()
        let prefix = "ipreview-"
        let suffix = ".json"
        let daily = directory.appending(path: prefix + day.string(from: date) + suffix)
        if try !isExistingRegularFile(daily) {
            let temporary = directory.appending(path: ".ipreview-\(UUID()).tmp")
            defer {
                if FileManager.default.fileExists(atPath: temporary.path) {
                    try? FileManager.default.removeItem(at: temporary)
                }
            }
            try write(data, to: temporary, outside: protected)
            do {
                try FileManager.default.moveItem(at: temporary, to: daily)
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                guard try isExistingRegularFile(daily) else { throw error }
            }
        }
        if updateLatest {
            try write(data, to: directory.appending(path: "ipreview-latest.json"), outside: protected)
        }

        let dated = try FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles]
        ).filter { url in
            let name = url.lastPathComponent
            guard name.count == prefix.count + 10 + suffix.count,
                  name.hasPrefix(prefix), name.hasSuffix(suffix) else { return false }
            let stamp = String(name.dropFirst(prefix.count).dropLast(suffix.count))
            guard let parsed = day.date(from: stamp), day.string(from: parsed) == stamp,
                  let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else { return false }
            return values.isRegularFile == true && values.isSymbolicLink != true
        }.sorted { $0.lastPathComponent > $1.lastPathComponent }
        for old in dated.dropFirst(7) {
            try FileManager.default.removeItem(at: old)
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

    private static func dayFormatter() -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }
}
