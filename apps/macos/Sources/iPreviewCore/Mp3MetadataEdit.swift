import CryptoKit
import Darwin
import Foundation

enum Mp3EditError: LocalizedError {
    case unsupported, unavailable, invalidText, changed, verification, overlappingSources, differentAudio, changedHistory
    case recovery(backup: URL, staging: URL)

    var errorDescription: String? {
        switch self {
        case .unsupported: "无法编辑此 MP3 的标签布局或音频格式。"
        case .unavailable: "只能编辑可安全写入的 APFS 本地文件。"
        case .invalidText: "请输入有效的标题和艺人，且写入后的 MP3 标签不能过大。"
        case .changed: "源文件在编辑期间已变化。请重新打开元信息。"
        case .verification: "无法校验待保存的文件或备份，原文件未替换。"
        case .overlappingSources: "此项与另一个已导入的媒体源重叠。"
        case .differentAudio: "当前文件的音频内容与这条历史记录不一致。"
        case .changedHistory: "编辑历史已变化。请重新选择要恢复的版本。"
        case .recovery(let backup, let staging):
            "无法确认写入结果。请先核对原位置的文件，再查阅恢复说明「\(backup.path)」与暂存文件「\(staging.path)」。"
        }
    }
}

public struct Mp3MetadataEdit: Sendable {
    public let title: String
    public let artist: String

    let media: Media
    let audioPayloadSHA256: String
    private let expected: Mp3FileFingerprint
    var sourceVersion: Mp3SourceVersion { Mp3SourceVersion(node: expected.identity.node, sha256: Self.hex(expected.digest)) }

    init(media: Media) throws {
        let directory = try Mp3SourceDirectory(media)
        let source = try directory.openOriginal()
        defer { try? source.close() }
        let expected = try Mp3FileFingerprint(reading: source)
        let tags = try Mp3Tags(reading: source)
        try source.seek(toOffset: tags.payloadOffset)
        audioPayloadSHA256 = try Self.hex(Self.digest(source))
        guard try Mp3FileIdentity(source) == expected.identity else { throw Mp3EditError.changed }
        title = tags.title
        artist = tags.artist
        self.media = media
        self.expected = expected
    }

    static func historyPayload(for media: Media) throws -> String {
        let source = try Mp3SourceDirectory(media).openFile(media.name, writable: false)
        defer { try? source.close() }
        let before = try Mp3FileIdentity(source)
        let tags = try Mp3Tags(reading: source)
        try source.seek(toOffset: tags.payloadOffset)
        let hash = try hex(digest(source))
        guard try Mp3FileIdentity(source) == before else { throw Mp3EditError.changed }
        return hash
    }

    func validateOriginal(for version: Mp3MetadataVersion, in dataDirectory: URL) throws {
        _ = try Self.validatedHistoryBackup(for: version, media: media, payload: audioPayloadSHA256, in: dataDirectory)
    }

    static func validatedHistoryBackup(for version: Mp3MetadataVersion, media: Media, payload: String,
                                       in dataDirectory: URL) throws -> URL {
        guard payload == version.audioPayloadSHA256 else { throw Mp3EditError.differentAudio }
        let bundle = Mp3MetadataHistory.bundle(in: dataDirectory, media: media, version: version)
        let file = bundle.appendingPathComponent("original.mp3")
        let fd = open(file.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW_ANY | O_NONBLOCK)
        guard fd >= 0 else { throw Mp3EditError.verification }
        let source = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? source.close() }
        let before = try Mp3FileIdentity(source)
        guard try Self.hex(Self.digest(source)) == version.beforeSHA256 else { throw Mp3EditError.verification }
        let tags = try Mp3Tags(reading: source)
        try source.seek(toOffset: tags.payloadOffset)
        guard tags.title.utf8.elementsEqual(version.beforeTitle.utf8),
              tags.artist.utf8.elementsEqual(version.beforeArtist.utf8),
              try Self.hex(Self.digest(source)) == payload,
              try Mp3FileIdentity(source) == before else { throw Mp3EditError.verification }
        return bundle
    }

    func save(title: String, artist: String, restores: UUID? = nil, in dataDirectory: URL,
              commit: (() throws -> Void) throws -> Void) throws -> Mp3SourceWrite? {
        let title = restores == nil ? normalized(title) : title
        let artist = restores == nil ? normalized(artist) : artist
        let directory = try Mp3SourceDirectory(media)
        let source = try directory.openOriginal()
        defer { try? source.close() }
        guard try Mp3FileFingerprint(reading: source) == expected else { throw Mp3EditError.changed }
        let tags = try Mp3Tags(reading: source)
        guard let replacement = try tags.replacement(title: title, artist: artist) else { return nil }

        let id = UUID()
        let backup = try makeBackup(in: dataDirectory, id: id, source: source, original: directory.original)
        var keepBackup = false
        defer {
            if !keepBackup { backup.discard() }
        }

        let staging = ".ipreview-\(UUID().uuidString).tmp"
        let staged = try directory.createStaging(staging)
        var stageOwner = try Mp3FileIdentity(staged)
        var stageMayContainOriginal = false
        defer {
            if !stageMayContainOriginal {
                directory.discardStaging(staging, ownedBy: stageOwner)
            }
        }
        defer { try? staged.close() }

        try staged.write(contentsOf: replacement)
        let verified = try backup.openOriginal()
        guard try Self.digest(verified) == expected.digest else { throw Mp3EditError.verification }
        defer { try? verified.close() }
        try verified.seek(toOffset: tags.payloadOffset)
        let payload = try Self.digest(verified, copyingTo: staged)
        guard fcopyfile(source.fileDescriptor, staged.fileDescriptor, nil, copyfile_flags_t(COPYFILE_METADATA)) == 0 else {
            throw mp3FileError()
        }
        try staged.synchronize()
        let stagedTags = try Mp3Tags(reading: staged)
        try staged.seek(toOffset: 0)
        let stagedPrefix = try staged.read(upToCount: replacement.count) ?? Data()
        guard stagedPrefix == replacement else { throw Mp3EditError.verification }
        try staged.seek(toOffset: stagedTags.payloadOffset)
        guard stagedTags.title.utf8.elementsEqual(title.utf8), stagedTags.artist.utf8.elementsEqual(artist.utf8),
              try Self.digest(staged) == payload else { throw Mp3EditError.verification }
        let stageIdentity = try Mp3FileIdentity(staged)
        try staged.seek(toOffset: 0)
        let version = Mp3MetadataVersion(
            id: id, timestamp: Int64(Date().timeIntervalSince1970 * 1_000),
            beforeTitle: self.title, beforeArtist: self.artist, afterTitle: title, afterArtist: artist,
            restores: restores, audioPayloadSHA256: Self.hex(payload),
            beforeSHA256: Self.hex(expected.digest), afterSHA256: try Self.hex(Self.digest(staged)),
            sourceID: media.source.id, mediaID: media.id
        )
        try backup.prepare(version)

        try verifyCurrent(in: directory)
        do {
            try commit {
                try directory.verifyLocation(for: media)
                guard try directory.identity(of: staging) == stageIdentity else { throw Mp3EditError.changed }

                try directory.swapOriginal(with: staging)
                keepBackup = true
                stageMayContainOriginal = true
                let displaced = try directory.openFile(staging, writable: false)
                defer { try? displaced.close() }
                guard try Mp3FileFingerprint(reading: displaced) == expected,
                      try directory.identity(of: directory.original.lastPathComponent) == stageIdentity else {
                    throw Mp3EditError.changed
                }
                try staged.seek(toOffset: 0)
                guard try Self.hex(Self.digest(staged)) == version.afterSHA256 else { throw Mp3EditError.changed }
                try directory.sync()
                try backup.publish()
            }
            stageOwner = expected.identity
            stageMayContainOriginal = false
        } catch {
            guard stageMayContainOriginal else { throw error }
            do {
                guard try directory.identity(of: directory.original.lastPathComponent) == stageIdentity else {
                    throw Mp3EditError.changed
                }
                try directory.swapOriginal(with: staging)
                try directory.sync()
                stageMayContainOriginal = false
                keepBackup = false
            } catch {
                throw Mp3EditError.recovery(backup: backup.url, staging: directory.parent.appendingPathComponent(staging))
            }
            throw error
        }
        let current = Mp3SourceVersion(node: stageIdentity.node, sha256: version.afterSHA256)
        return Mp3SourceWrite(backup: backup.url, undo: Mp3SourceUndo(media: media, version: version,
                                                                    previous: sourceVersion, current: current))
    }

    private func verifyCurrent(in directory: Mp3SourceDirectory) throws {
        let current = try directory.openOriginal()
        defer { try? current.close() }
        guard try Mp3FileFingerprint(reading: current) == expected else {
            throw Mp3EditError.changed
        }
    }

    private func makeBackup(in dataDirectory: URL, id: UUID, source: FileHandle, original: URL) throws -> Mp3OriginalBackup {
        let manager = FileManager.default
        let track = Mp3MetadataHistory.track(in: dataDirectory, media: media)
        guard hasUnredirectedPath(track) else { throw Mp3EditError.unavailable }
        try manager.createDirectory(at: track, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard hasUnredirectedPath(track) else { throw Mp3EditError.unavailable }
        let bundle = try Mp3OriginalBackup(track.appendingPathComponent(id.uuidString.lowercased(), isDirectory: true))
        do {
            let copy = try bundle.createFile("original.mp3")
            defer { try? copy.close() }
            try source.seek(toOffset: 0)
            guard fcopyfile(source.fileDescriptor, copy.fileDescriptor, nil, copyfile_flags_t(COPYFILE_ALL)) == 0 else {
                throw mp3FileError()
            }
            try copy.synchronize()
            try copy.seek(toOffset: 0)
            guard try Self.digest(copy) == expected.digest else { throw Mp3EditError.verification }
            let instructions = """
            原文件路径：\(original.path)
            备份文件：original.mp3
            SHA-256：\(expected.digest.map { String(format: "%02x", $0) }.joined())

            恢复时先关闭正在使用该文件的应用。保留当前位置的文件副本，再把 original.mp3 的副本放回原路径并改回原文件名。备份文件可继续保留。
            """
            let note = try bundle.createFile("恢复说明.txt")
            defer { try? note.close() }
            try note.write(contentsOf: Data(instructions.utf8))
            try note.synchronize()
            try bundle.sync()
            try Self.syncDirectory(at: track)
            try Self.syncDirectory(at: Mp3MetadataHistory.root(in: dataDirectory))
            try Self.syncDirectory(at: dataDirectory)
        } catch {
            bundle.discard()
            throw error
        }
        return bundle
    }

    private static func hex(_ digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }

    private func normalized(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : text
    }

    fileprivate static func digest(_ source: FileHandle, copyingTo output: FileHandle? = nil) throws -> SHA256.Digest {
        var hash = SHA256()
        while let bytes = try source.read(upToCount: 1024 * 1024), !bytes.isEmpty {
            hash.update(data: bytes)
            try output?.write(contentsOf: bytes)
        }
        return hash.finalize()
    }

    private static func syncDirectory(at url: URL) throws {
        let fd = open(url.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW_ANY)
        guard fd >= 0 else { throw mp3FileError() }
        defer { close(fd) }
        guard fsync(fd) == 0 else { throw mp3FileError() }
    }
}

private final class Mp3OriginalBackup {
    let url: URL
    private let descriptor: Int32
    private var owners: [String: Mp3FileIdentity] = [:]

    init(_ url: URL) throws {
        guard mkdir(url.path, 0o700) == 0 else { throw mp3FileError() }
        let fd = open(url.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW_ANY)
        guard fd >= 0 else { throw mp3FileError() }
        self.url = url
        descriptor = fd
    }

    deinit { close(descriptor) }

    func createFile(_ name: String) throws -> FileHandle {
        let fd = openat(descriptor, name, O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw mp3FileError() }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        owners[name] = try Mp3FileIdentity(file)
        return file
    }

    func openOriginal() throws -> FileHandle {
        let name = "original.mp3"
        let fd = openat(descriptor, name, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw mp3FileError() }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        let current = try Mp3FileIdentity(file)
        guard let saved = owners[name], current.node.device == saved.node.device, current.node.inode == saved.node.inode else {
            throw Mp3EditError.verification
        }
        return file
    }

    func sync() throws {
        guard fsync(descriptor) == 0 else { throw mp3FileError() }
    }

    func prepare(_ version: Mp3MetadataVersion) throws {
        let file = try createFile(Mp3MetadataHistory.pending)
        defer { try? file.close() }
        try file.write(contentsOf: JSONEncoder().encode(version))
        try file.synchronize()
        try sync()
    }

    func publish() throws {
        let pending = Mp3MetadataHistory.pending
        let committed = Mp3MetadataHistory.committed
        guard renameatx_np(descriptor, pending, descriptor, committed,
                           UInt32(RENAME_EXCL | RENAME_NOFOLLOW_ANY)) == 0 else { throw mp3FileError() }
        owners[committed] = owners.removeValue(forKey: pending)
        try sync()
    }

    func discard() {
        for (name, owner) in owners {
            discardOwnedMp3File(in: descriptor, name: name, owner: owner)
        }
        var entry = stat()
        var opened = stat()
        if lstat(url.path, &entry) == 0, fstat(descriptor, &opened) == 0,
           entry.st_dev == opened.st_dev, entry.st_ino == opened.st_ino {
            _ = rmdir(url.path)
        }
    }
}

private struct Mp3FileIdentity: Equatable {
    let node: SourceFileNode
    let size: off_t
    let seconds: Int
    let nanoseconds: Int

    init(_ file: FileHandle) throws {
        var info = stat()
        guard fstat(file.fileDescriptor, &info) == 0,
              info.st_mode & UInt16(S_IFMT) == UInt16(S_IFREG), info.st_nlink == 1 else {
            throw Mp3EditError.unavailable
        }
        node = SourceFileNode(info)
        size = info.st_size
        seconds = info.st_mtimespec.tv_sec
        nanoseconds = info.st_mtimespec.tv_nsec
    }
}

private struct Mp3FileFingerprint: Equatable {
    let identity: Mp3FileIdentity
    let digest: SHA256.Digest

    init(reading file: FileHandle) throws {
        identity = try Mp3FileIdentity(file)
        try file.seek(toOffset: 0)
        digest = try Mp3MetadataEdit.digest(file)
        guard try Mp3FileIdentity(file) == identity else { throw Mp3EditError.changed }
    }
}

private final class Mp3SourceDirectory {
    let original: URL
    let parent: URL
    private let descriptor: Int32

    init(_ media: Media) throws {
        guard media.kind == .audio, let url = try? media.readableURL(),
              url.pathExtension.caseInsensitiveCompare("mp3") == .orderedSame else { throw Mp3EditError.unavailable }
        original = url
        parent = url.deletingLastPathComponent()
        let fd = open(parent.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW_ANY)
        guard fd >= 0 else { throw Mp3EditError.unavailable }
        var filesystem = statfs()
        guard fstatfs(fd, &filesystem) == 0,
              withUnsafeBytes(of: &filesystem.f_fstypename, { $0.starts(with: [0x61, 0x70, 0x66, 0x73, 0]) }) else {
            close(fd)
            throw Mp3EditError.unavailable
        }
        descriptor = fd
    }

    deinit { close(descriptor) }

    func openOriginal() throws -> FileHandle {
        try openFile(original.lastPathComponent, writable: true)
    }

    func openFile(_ name: String, writable: Bool) throws -> FileHandle {
        let flags = (writable ? O_RDWR : O_RDONLY) | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK
        let fd = openat(descriptor, name, flags)
        guard fd >= 0 else { throw Mp3EditError.unavailable }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & UInt16(S_IFMT) == UInt16(S_IFREG),
              info.st_nlink == 1, !writable || info.st_mode & 0o222 != 0 else {
            close(fd)
            throw Mp3EditError.unavailable
        }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    func createStaging(_ name: String) throws -> FileHandle {
        let fd = openat(descriptor, name, O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw mp3FileError() }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    func discardStaging(_ name: String, ownedBy owner: Mp3FileIdentity) {
        discardOwnedMp3File(in: descriptor, name: name, owner: owner)
    }

    func identity(of name: String) throws -> Mp3FileIdentity {
        let file = try openFile(name, writable: false)
        defer { try? file.close() }
        return try Mp3FileIdentity(file)
    }

    func verifyLocation(for media: Media) throws {
        let latest = try Mp3SourceDirectory(media)
        var original = stat()
        var current = stat()
        guard fstat(descriptor, &original) == 0, fstat(latest.descriptor, &current) == 0,
              original.st_dev == current.st_dev, original.st_ino == current.st_ino else {
            throw Mp3EditError.changed
        }
    }

    func swapOriginal(with staging: String) throws {
        guard renameatx_np(descriptor, original.lastPathComponent, descriptor, staging,
                           UInt32(RENAME_SWAP | RENAME_NOFOLLOW_ANY)) == 0 else { throw mp3FileError() }
    }

    func sync() throws {
        guard fsync(descriptor) == 0 else { throw mp3FileError() }
    }
}

private func mp3FileError() -> CocoaError {
    CocoaError(.fileWriteUnknown, userInfo: [NSUnderlyingErrorKey: POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)])
}

private func discardOwnedMp3File(in descriptor: Int32, name: String, owner: Mp3FileIdentity) {
    var entry = stat()
    if fstatat(descriptor, name, &entry, AT_SYMLINK_NOFOLLOW) == 0,
       entry.st_dev == owner.node.device, entry.st_ino == owner.node.inode {
        _ = unlinkat(descriptor, name, 0)
    }
}
