import CryptoKit
import Darwin
import Foundation
import ImageIO

public struct PhotoWritePlan: Sendable, Identifiable {
    public var id: Int64 { photo.id }
    public let photo: ClassifiedPhoto
    public let summary: String
    public var writable: Bool { action != nil }
    fileprivate let action: PhotoWriteAction?
    fileprivate let expected: String
}

private enum PhotoWriteAction: Sendable {
    case write(PhotoJPEG)
    case restore(UUID, String)
}

public struct PhotoWriteResult: Identifiable, Sendable {
    public let id: Int64
    public let message: String
    public let backup: URL?
    public let updated: ClassifiedPhoto?
}

private func hash(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

private func photoData(_ file: FileHandle) throws -> Data {
    let identity = try MetadataFileIdentity(file)
    guard identity.size > 0, identity.size <= 64 * 1024 * 1024 else {
        throw PhotoEditError(message: "仅支持 64 MB 以内的 JPEG。")
    }
    try file.seek(toOffset: 0)
    guard let data = try file.read(upToCount: Int(identity.size)), data.count == identity.size,
          try MetadataFileIdentity(file) == identity else { throw Mp3EditError.changed }
    return data
}

extension Catalog {
    public func previewPhotoWrites(_ changes: [PhotoChange]) -> [PhotoWritePlan] {
        changes.map { change in
            let photo = change.after
            do {
                let original = photo.original
                let edited = photo.fields
                let time = edited.taken != change.before.taken && edited.taken != original.taken && edited.taken.count >= 19 ? edited.taken : nil
                var coordinates: (Double, Double)?
                var details: [String] = []
                if let time {
                    details.append("拍摄时间 \(original.taken.isEmpty ? "无" : original.taken) → \(time)")
                }
                if let lat = edited.location.latitude, let lon = edited.location.longitude,
                   lat != change.before.fields.location.latitude || lon != change.before.fields.location.longitude,
                   lat != original.location.latitude || lon != original.location.longitude {
                    coordinates = (lat, lon)
                    details.append("GPS \(original.location.display) → \(lat), \(lon)")
                }
                guard !details.isEmpty else {
                    throw PhotoEditError(message: "没有可写的完整拍摄时刻或 GPS 变化。")
                }
                let action = PhotoWriteAction.write(PhotoJPEG(taken: time, coordinates: coordinates))
                let bytes = try checkedSource(photo)
                _ = try replacement(action, for: bytes)
                return PhotoWritePlan(photo: photo, summary: details.joined(separator: " · "), action: action, expected: hash(bytes))
            } catch {
                return PhotoWritePlan(photo: photo, summary: "跳过 · \(error.localizedDescription)", action: nil, expected: "")
            }
        }
    }

    public func previewPhotoRestore(_ photo: ClassifiedPhoto) throws -> PhotoWritePlan {
        let bytes = try checkedSource(photo)
        let current = hash(bytes)
        let latest = try database.select("""
            SELECT version, before_hash, after_hash FROM photo_originals WHERE media_id = ? ORDER BY id DESC LIMIT 1
            """, [.integer(photo.id)]) { (textColumn($0, 0), textColumn($0, 1), textColumn($0, 2)) }.first
        guard let latest, let version = UUID(uuidString: latest.0) else {
            throw PhotoEditError(message: "没有可恢复的原件备份。")
        }
        guard latest.2 == current else { throw Mp3EditError.changed }
        let action = PhotoWriteAction.restore(version, latest.1)
        _ = try replacement(action, for: bytes)
        return PhotoWritePlan(photo: photo, summary: "恢复上次替换前的完整 JPEG，另行备份当前文件。库内修正不变。\n备份 \(version.uuidString)",
                              action: action, expected: current)
    }

    public func applyPhotoWrites(_ plans: [PhotoWritePlan]) -> [PhotoWriteResult] {
        plans.map { plan in
            guard let action = plan.action else {
                return PhotoWriteResult(id: plan.id, message: plan.summary, backup: nil, updated: nil)
            }
            do {
                let (backup, updated) = try replacePhoto(plan, action: action)
                return PhotoWriteResult(id: plan.id, message: "原件已更新并备份", backup: backup, updated: updated)
            } catch {
                return PhotoWriteResult(id: plan.id, message: "失败 · \(error.localizedDescription)", backup: nil, updated: nil)
            }
        }
    }

    private func checkedSource(_ photo: ClassifiedPhoto) throws -> Data {
        guard photo.readable, photo.media.kind == .image,
              ["jpg", "jpeg"].contains((photo.media.name as NSString).pathExtension.lowercased()) else {
            throw PhotoEditError(message: "只支持可读取的 JPEG。")
        }
        try requireWritableMedia(photo.media)
        let parent = try MetadataSourceDirectory(photo.media)
        guard PhotoStamp(parent.original) == photo.stamp else { throw Mp3EditError.changed }
        guard FileManager.default.isWritableFile(atPath: parent.parent.path),
              FileManager.default.isWritableFile(atPath: parent.original.path) else {
            throw PhotoEditError(message: "原件或所在目录只读。")
        }
        let file = try parent.openOriginal()
        defer { try? file.close() }
        return try photoData(file)
    }

    // Foundation shortens these two system aliases when preparing a migrated workspace.
    // Use the physical prefix for O_NOFOLLOW_ANY without following user-created symlinks.
    private var photoWorkspace: URL {
        let path = directory.path
        if path.hasPrefix("/var/") || path.hasPrefix("/tmp/") {
            return URL(fileURLWithPath: "/private" + path, isDirectory: true)
        }
        return directory
    }

    private var photoOriginals: URL {
        photoWorkspace.appendingPathComponent(WorkspaceDirectory.photoOriginalsName, isDirectory: true)
    }

    private func replacement(_ action: PhotoWriteAction, for bytes: Data) throws -> Data {
        switch action {
        case .write(let jpeg):
            let result = try jpeg.updating(bytes)
            guard result.count <= 64 * 1024 * 1024 else { throw Mp3EditError.unsupportedContainer }
            return result
        case .restore(let version, let digest):
            let url = photoOriginals.appendingPathComponent(version.uuidString).appendingPathComponent("original.jpg")
            let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW_ANY | O_NONBLOCK)
            guard fd >= 0 else { throw Mp3EditError.verification }
            let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { try? file.close() }
            let result = try photoData(file)
            guard hash(result) == digest else { throw Mp3EditError.verification }
            return result
        }
    }

    private func backUpPhoto(_ bytes: Data, version: UUID, path: String) throws -> MetadataOriginalBackup {
        guard hasUnredirectedPath(photoOriginals) else { throw Mp3EditError.unavailable }
        try FileManager.default.createDirectory(at: photoOriginals, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let backup = try MetadataOriginalBackup(photoOriginals.appendingPathComponent(version.uuidString), original: "original.jpg")
        do {
            let copy = try backup.createFile("original.jpg")
            defer { try? copy.close() }
            try copy.write(contentsOf: bytes)
            try copy.synchronize()
            let read = try backup.openOriginal()
            defer { try? read.close() }
            guard try photoData(read) == bytes else { throw Mp3EditError.verification }
            let note = try backup.createFile("恢复说明.txt")
            defer { try? note.close() }
            try note.write(contentsOf: Data("原路径 \(path)\noriginal.jpg SHA-256 \(hash(bytes))\n关闭应用，另存当前位置文件，核对摘要后将备份副本放回原路径。\n".utf8))
            try note.synchronize()
            try backup.sync()
            try Mp3MetadataEdit.syncDirectory(at: photoOriginals)
            try Mp3MetadataEdit.syncDirectory(at: photoWorkspace)
            return backup
        } catch {
            backup.discard()
            throw error
        }
    }

    private func replacePhoto(_ plan: PhotoWritePlan, action: PhotoWriteAction) throws -> (URL, ClassifiedPhoto) {
        let photo = plan.photo
        let bytes = try checkedSource(photo)
        guard hash(bytes) == plan.expected else { throw Mp3EditError.changed }
        let parent = try MetadataSourceDirectory(photo.media)
        let source = try parent.openOriginal()
        defer { try? source.close() }
        let original = try MetadataFileIdentity(source)
        let replacement = try replacement(action, for: bytes)
        let version = UUID()
        let backup = try backUpPhoto(bytes, version: version, path: parent.original.path)
        var retainBackup = false
        defer { if !retainBackup { backup.discard() } }
        let name = ".ipreview-\(version.uuidString).tmp"
        let staged = try parent.createStaging(name)
        defer { try? staged.close() }
        var owner = try MetadataFileIdentity(staged)
        var swapped = false
        defer { if !swapped { parent.discardStaging(name, ownedBy: owner) } }
        try staged.write(contentsOf: replacement)
        guard fcopyfile(source.fileDescriptor, staged.fileDescriptor, nil, copyfile_flags_t(COPYFILE_METADATA)) == 0 else {
            throw Mp3EditError.unavailable
        }
        try staged.synchronize()
        let prepared = try MetadataFileIdentity(staged)
        guard try photoData(staged) == replacement else { throw Mp3EditError.verification }
        do {
            let updated = try database.transaction {
                try requireWritableMedia(photo.media)
                try parent.verifyLocation(for: photo.media)
                let (cache, edits) = try cachedPhoto(plan.id)
                let verified = try backup.openOriginal()
                defer { try? verified.close() }
                guard try photoData(verified) == bytes else { throw Mp3EditError.verification }
                guard cache?.stamp == photo.stamp, edits == photo.overrides,
                      PhotoStamp(parent.original) == photo.stamp,
                      try parent.identity(of: name) == prepared,
                      try parent.identity(of: photo.media.name) == original,
                      try photoData(source) == bytes else { throw Mp3EditError.changed }
                try parent.swapOriginal(with: name)
                swapped = true
                let displaced = try parent.openFile(name, writable: false)
                defer { try? displaced.close() }
                guard try MetadataFileIdentity(displaced) == original, try photoData(displaced) == bytes,
                      try parent.identity(of: photo.media.name) == prepared, try photoData(staged) == replacement,
                      let stamp = PhotoStamp(parent.original), var info = PhotoMetadata.read(parent.original, stamp: stamp)
                else { throw Mp3EditError.changed }
                try parent.sync()
                try parent.verifyLocation(for: photo.media)
                guard try parent.identity(of: photo.media.name) == prepared else { throw Mp3EditError.changed }
                info.fields.tags = cache?.fields.tags ?? []
                info.analyzed = cache?.analyzed ?? false
                try database.execute("UPDATE photo_index SET metadata = ? WHERE media_id = ?", [try photoJSON(info), .integer(plan.id)])
                if let raw = try database.select("SELECT stamp FROM photo_face_scans WHERE media_id = ?", [.integer(plan.id)],
                                                 row: { textColumn($0, 0) }).first,
                   try JSONDecoder().decode(PhotoStamp.self, from: Data(raw.utf8)) == photo.stamp {
                    try database.execute("UPDATE photo_face_scans SET stamp = ? WHERE media_id = ?", [try photoJSON(stamp), .integer(plan.id)])
                }
                try database.execute("INSERT INTO photo_originals(media_id, version, before_hash, after_hash) VALUES (?, ?, ?, ?)",
                                     [.integer(plan.id), .text(version.uuidString), .text(plan.expected), .text(hash(replacement))])
                return ClassifiedPhoto(media: photo.media, stamp: stamp, liveStamp: stamp, original: info.fields,
                                       analyzed: info.analyzed, overrides: edits)
            }
            retainBackup = true
            owner = original
            swapped = false
            return (backup.url, updated)
        } catch {
            if swapped {
                do {
                    guard try parent.identity(of: photo.media.name) == prepared,
                          try parent.identity(of: name) == original else { throw Mp3EditError.changed }
                    try parent.swapOriginal(with: name)
                    try parent.sync()
                    swapped = false
                } catch {
                    retainBackup = true
                    throw Mp3EditError.recovery(backup: backup.url, staging: parent.parent.appendingPathComponent(name))
                }
            }
            throw error
        }
    }
}
