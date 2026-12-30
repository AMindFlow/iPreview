import Darwin
import Foundation
import SQLite3
import iPreviewCore

@main
struct CatalogChecks {
    static func main() async throws {
        let arguments = Array(CommandLine.arguments.dropFirst())
        if arguments.count == 2, arguments[0] == "--check-people" {
            try await checkPeople(portraits: URL(fileURLWithPath: arguments[1], isDirectory: true))
            print("iPreview macOS Vision people checks passed")
            return
        }
        if arguments == ["--check-portable-backup"] {
            try await checkPortableBackup()
            print("iPreview macOS portable backup checks passed")
            return
        }
        if !arguments.isEmpty {
            try verify(arguments.count == 2)
            let url = URL(fileURLWithPath: arguments[1], isDirectory: true)
            try verify(url.pathExtension == "app")
            let app = try required(Bundle(url: url))
            let fixtures = try Fixtures()
            switch arguments[0] {
            case "--check-packaged-migration":
                let catalog = try Catalog(directory: fixtures.databaseDirectory, appBundle: app)
                let id = try await catalog.createAlbum(named: "Package smoke")
                let snapshot = try await catalog.snapshot()
                try verify(snapshot.albums.first?.id == id)
                print("iPreview packaged migration check passed")
            case "--check-missing-migration":
                try expectError(CatalogResourceError.self) {
                    try Catalog(directory: fixtures.databaseDirectory, appBundle: app)
                }
                print("iPreview missing packaged migration error check passed")
            default:
                throw CheckFailure(location: "unknown check argument")
            }
            return
        }

        try await checkPhotos()
        try await checkPhotoWrites()
        try await checkPeople()
        try checkPhotoSpreads()
        try checkVideoSeek()
        try checkLayouts()
        try checkUnreadableWorkLookahead()
        try await checkMediaSort()
        try checkVideoWorks()
        try await checkVideoWorkIndex()
        try await checkFlexibleVideoWorks()
        try await checkCompactRootImages()
        try await checkLegacyVideoWorkRescan()
        try await checkLegacyWorkRolesWithExtraPictures()
        try await checkLegacyWorkAlbumOrganization()
        try await checkVideoFormats()
        try await checkAudioCatalogUpgrade()
        try await checkMetadataWriteBack()
        try checkBackupIntervals()
        try checkCatalogCompatibilityBackup()
        try await checkPortableBackup()
        try await checkPersistence()
        try await checkWorkspaceMigration()
        try await checkSourceAlbumOrganization()
        try await checkOrderingAndBatchReferenceRemoval()
        try await checkAlbumOperationHistory()
        try await checkAlbumHistoryAcrossWALClosure()
        try await checkAlbumDeletion()
        try await checkSourceDeletion()
        try await checkSourceMaintenance()
        try await checkPartialSourceScan()
        try await checkPartialVideoWorkScan()
        try await checkCleanupAfterLastWorkPhoto()
        try await checkSearch()
        try await checkSourceRename()
        try await checkSourceOperationUndo()
        try await checkReclaimingRenameDestination()
        try await checkReservedDirectoryName()
        try await checkStaleFolderAnchor()
        try await checkRenameRecovery()
        print("iPreview macOS catalog checks passed")
    }

    static func checkBackupIntervals() throws {
        let formatter = ISO8601DateFormatter()
        func time(_ value: String) -> Date { formatter.date(from: value)! }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!

        let hour = LibraryBackupInterval.hour
        let spring = hour.next(after: time("2026-03-08T01:30:00-05:00"), monthlyAnchorDay: nil, calendar: calendar)
        let autumn = hour.next(after: time("2026-11-01T01:30:00-04:00"), monthlyAnchorDay: nil, calendar: calendar)
        try verify(spring == time("2026-03-08T03:30:00-04:00"))
        try verify(autumn == time("2026-11-01T01:30:00-05:00"))

        for (last, elapsedHour, elapsedDay, localDay) in [
            ("2026-03-07T23:30:00-05:00", "2026-03-08T00:30:00-05:00",
             "2026-03-09T00:30:00-04:00", "2026-03-08T23:30:00-04:00"),
            ("2026-10-31T23:30:00-04:00", "2026-11-01T00:30:00-04:00",
             "2026-11-01T22:30:00-05:00", "2026-11-01T23:30:00-05:00"),
        ] {
            try verify(LibraryBackupInterval.hour.next(after: time(last), monthlyAnchorDay: nil, calendar: calendar) == time(elapsedHour))
            try verify(LibraryBackupInterval.twentyFourHours.next(after: time(last), monthlyAnchorDay: nil, calendar: calendar) == time(elapsedDay))
            try verify(LibraryBackupInterval.day.next(after: time(last), monthlyAnchorDay: nil, calendar: calendar) == time(localDay))
        }

        let month = LibraryBackupInterval.month
        for (january, february, march) in [
            ("2026-01-31T10:00:00-05:00", "2026-02-28T10:00:00-05:00", "2026-03-31T10:00:00-04:00"),
            ("2024-01-31T10:00:00-05:00", "2024-02-29T10:00:00-05:00", "2024-03-31T10:00:00-04:00"),
        ] {
            let winter = month.next(after: time(january), monthlyAnchorDay: 31, calendar: calendar)
            try verify(winter == time(february))
            try verify(month.next(after: winter, monthlyAnchorDay: 31, calendar: calendar) == time(march))
        }
    }

    static func checkMetadataWriteBack() async throws {
        // Mono PCM with four samples and an unrelated RIFF INFO comment.
        let initial = Data([
            82, 73, 70, 70, 70, 0, 0, 0, 87, 65, 86, 69,
            102, 109, 116, 32, 16, 0, 0, 0, 1, 0, 1, 0,
            64, 31, 0, 0, 128, 62, 0, 0, 2, 0, 16, 0,
            76, 73, 83, 84, 18, 0, 0, 0, 73, 78, 70, 79,
            73, 67, 77, 84, 5, 0, 0, 0, 75, 101, 101, 112, 0, 0,
            100, 97, 116, 97, 8, 0, 0, 0, 0, 0, 1, 0, 2, 0, 3, 0,
        ])
        let fixture = try Fixtures()
        try fixture.file("Music/Track.wav")
        let canonical = try required(realpath(fixture.directory("").path, nil))
        defer { free(canonical) }
        let root = URL(fileURLWithPath: String(cString: canonical), isDirectory: true)
        let source = root.appending(path: "Music", directoryHint: .isDirectory)
        let data = root.appending(path: "Data", directoryHint: .isDirectory)
        let path = source.appendingPathComponent("Track.wav")
        try initial.write(to: path)
        let catalog = try Catalog(directory: data)
        let inspection = try SourceScanner.inspect(source, dataDirectory: data)
        let candidate = try required(inspection.candidates.first { $0.layout == .flat })
        try await catalog.importSource(root: source, candidate: candidate)
        let snapshot = try await catalog.snapshot()
        let media = try required(snapshot.media.first)
        let edit = try await catalog.editMp3Metadata(media)
        let unchanged = try await catalog.saveMp3Metadata(edit, title: "", artist: "")
        try verify(unchanged == nil && (try? Data(contentsOf: path)) == initial)

        let archive = try await catalog.saveMp3Metadata(edit, title: "标题 Ω", artist: "艺人 🎵")
        let original = try required(archive).appendingPathComponent("original.wav")
        try verify((try? Data(contentsOf: original)) == initial)
        let after = try await catalog.editMp3Metadata(media)
        try verify(after.title == "标题 Ω" && after.artist == "艺人 🎵")
        let saved = try Data(contentsOf: path)
        try verify(saved.suffix(16) == initial.suffix(16))
        try verify(saved.range(of: Data("ICMT".utf8)) != nil && saved.range(of: Data("Keep".utf8)) != nil)

        do {
            _ = try await catalog.saveMp3Metadata(edit, title: "stale", artist: "")
            throw CheckFailure(location: "stale metadata edit was accepted")
        } catch where !(error is CheckFailure) {
            try verify((try? Data(contentsOf: path)) == saved)
        }

        let versions = try await catalog.mp3MetadataHistory(media)
        let version = try required(versions.first)
        let restore = try await catalog.previewMp3MetadataRollback(media, to: version)
        _ = try await catalog.rollbackMp3Metadata(restore)
        try verify((try? Data(contentsOf: path)) == initial)
        let history = try await catalog.mp3MetadataHistory(media)
        try verify(history.count == 2 && history.first?.restores == version.id)
    }

    private static func checkVideoSeek() throws {
        var seek = VideoSeek()
        let first = try required(seek.request(54, at: 1))
        try verify(seek.observe(6, at: 1.125, playing: true) == nil && seek.target == 54)
        try verify(seek.request(12, at: 1.17) == nil && seek.target == 12)
        try verify(seek.request(21, at: 1.2) == nil && seek.target == 21)
        let latest = try required(seek.observe(54.2, at: 1.3, playing: true))
        try verify(latest.seconds == 21 && seek.target == 21)
        try verify(seek.complete(first, at: 1.33) == nil && seek.target == 21)
        try verify(seek.observe(54.3, at: 1.4, playing: true) == nil && seek.target == 21)
        try verify(seek.observe(21, at: 1.5, playing: false) == nil && seek.target == nil)

        _ = seek.request(21.25, at: 2)
        try verify(seek.observe(21, at: 2.1, playing: false) == nil && seek.target == 21.25)
        try verify(seek.observe(21.25, at: 2.2, playing: false) == nil && seek.target == nil)

        let tail = try required(seek.request(60, at: 3))
        try verify(seek.observe(21, at: 3.2, playing: false) == nil && seek.target == 60)
        try verify(seek.observe(60, at: 3.3, playing: false) == nil && seek.target == nil)
        seek.reset()
        _ = seek.request(7, at: 4)
        try verify(seek.complete(tail, at: 4.1) == nil && seek.target == 7)
        try verify(seek.observe(60, at: 5.6, playing: false) == nil && seek.target == nil)

        _ = seek.request(40, at: 6)
        _ = seek.request(25, at: 6.05)
        try verify(seek.observe(50, at: 6.1, playing: true, rate: 10) == nil && seek.target == 25)
        try verify(seek.observe(40.9, at: 6.15, playing: true, rate: 10)?.seconds == 25)
    }

    static func checkCatalogCompatibilityBackup() throws {
        let manager = FileManager.default
        let fixtures = try Fixtures()
        try manager.createDirectory(at: fixtures.databaseDirectory, withIntermediateDirectories: true)
        let source = Catalog.catalogFile(in: fixtures.databaseDirectory)
        var connection: OpaquePointer?
        try verify(sqlite3_open(source.path, &connection) == SQLITE_OK)
        defer { sqlite3_close(connection) }
        for version in [0, 5, 7, 99] {
            try verify(sqlite3_exec(connection, """
                CREATE TABLE IF NOT EXISTS old_schema (name TEXT);
                PRAGMA user_version = \(version);
                """, nil, nil, nil) == SQLITE_OK)
            let original = try Data(contentsOf: source)
            let originalTime = try source.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            try expectError(CatalogCompatibilityError.self) { try Catalog(directory: fixtures.databaseDirectory) }
            let current = try Data(contentsOf: source)
            let currentTime = try source.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            try verify(current == original && currentTime == originalTime)
        }

        try verify(sqlite3_exec(connection, """
            PRAGMA journal_mode = WAL;
            PRAGMA wal_autocheckpoint = 0;
            INSERT INTO old_schema VALUES ('WAL-only record');
            """, nil, nil, nil) == SQLITE_OK)
        let original = try Data(contentsOf: source)
        let target = fixtures.directory("backup.sqlite3")
        try Catalog.saveCompatibilityBackup(from: source, to: target)

        var backup: OpaquePointer?
        try verify(sqlite3_open_v2(target.path, &backup, SQLITE_OPEN_READONLY, nil) == SQLITE_OK)
        defer { sqlite3_close(backup) }
        var statement: OpaquePointer?
        try verify(sqlite3_prepare_v2(backup, "SELECT count(*) FROM old_schema WHERE name = 'WAL-only record'",
                                      -1, &statement, nil) == SQLITE_OK)
        defer { sqlite3_finalize(statement) }
        try verify(sqlite3_step(statement) == SQLITE_ROW && sqlite3_column_int(statement, 0) == 1)
        let current = try Data(contentsOf: source)
        try verify(current == original)
        try expectError(CocoaError.self) { try Catalog.saveCompatibilityBackup(from: source, to: target) }

        let broken = fixtures.directory("broken.sqlite3")
        try Data("not SQLite".utf8).write(to: broken)
        let failedTarget = fixtures.directory("broken-export.sqlite3")
        do {
            try Catalog.saveCompatibilityBackup(from: broken, to: failedTarget)
            throw CheckFailure(location: "backup of a damaged database succeeded")
        } catch is CheckFailure {
            throw CheckFailure(location: "backup of a damaged database succeeded")
        } catch {
            try verify(!manager.fileExists(atPath: failedTarget.path))
        }
    }

    static func checkLegacyVideoWorkRescan() async throws {
        let fixtures = try Fixtures()
        let catalog = try Catalog(directory: fixtures.databaseDirectory)
        let cases: [(directory: String, layout: Layout, work: String, previous: [String], added: String)] = [
            ("Legacy Multi", .multiCreator, "Work", [
                "Work/视频/movie.mp4", "Work/官方样张/sample.jpg",
                "Maker/Album/keep.png",
            ], "Work/附加写真集/写真集/图片.png"),
            ("Legacy Creator", .creator, "", [
                "视频/movie.mp4", "官方样张/sample.jpg",
            ], "附加写真集/写真集/图片.png"),
            ("Legacy Flat", .flat, "", [
                "movie.mp4",
            ], "附加写真集/图片.png"),
        ]

        for test in cases {
            let root = fixtures.directory(test.directory)
            for path in test.previous { try fixtures.file(test.directory + "/" + path) }
            let inspection = try SourceScanner.inspect(root, dataDirectory: fixtures.databaseDirectory)
            let candidate = try required(inspection.candidates.first { $0.layout == test.layout })
            try await catalog.importSource(root: inspection.root, candidate: candidate)
            let before = try await catalog.snapshot()
            let source = try required(before.sources.first { $0.path == inspection.root.path })
            let original = before.media.filter { $0.source.id == source.id }
            try verify(original.contains { $0.name == "movie.mp4" })
            try verify(test.layout == .flat || original.contains { $0.name == "sample.jpg" })
            try verify(!before.videoWorks.contains { $0.video.source.id == source.id })

            try fixtures.file(test.directory + "/" + test.added)
            if test.layout == .flat { try fixtures.file(test.directory + "/官方样张.jpg") }
            try await catalog.update(source: source, entries: SourceScanner.rescan(source))
            let rescanned = try await catalog.snapshot()
            let result = try required(rescanned.videoWorks.first { $0.video.source.id == source.id })
            try verify(result.relativePath == test.work && result.video.source.layout == test.layout)
            try verify(result.photoSets.first?.photos.count == 1)
            if test.layout == .flat {
                try verify(result.samples.isEmpty && result.photoSets.first?.cover?.name == "官方样张.jpg")
            } else {
                try verify(result.samples.count == 1)
            }
            let available = Dictionary(uniqueKeysWithValues: rescanned.media.filter {
                $0.source.id == source.id && $0.existsInSource
            }.map { ($0.relativePath, $0.id) })
            try verify(original.allSatisfy { available[$0.relativePath] == $0.id })
        }
    }

    static func checkLegacyWorkRolesWithExtraPictures() async throws {
        let fixtures = try Fixtures()
        let cases = [
            ("Full", ["视频/main.mp4", "官方样张/sample.jpg", "附加写真集/册/封面.png", "附加写真集/册/1.png"]),
            ("Compact", ["main.mp4", "官方样张.jpg", "附加写真集/1.png"]),
        ]
        let catalog = try Catalog(directory: fixtures.databaseDirectory)
        for (name, files) in cases {
            for file in files { try fixtures.file("\(name)/\(file)") }
            let root = fixtures.directory(name)
            let original = try SourceScanner.inspect(root, dataDirectory: fixtures.databaseDirectory)
            try verify(original.candidates.map(\.layout) == [.flat])
            try await catalog.importSource(root: original.root, candidate: required(original.candidates.first))
            let before = try await catalog.snapshot()
            let source = try required(before.sources.first { $0.path == original.root.path })
            let work = try required(before.videoWorks.first { $0.video.source.id == source.id })

            try fixtures.file("\(name)/Other pictures/1.png")
            try fixtures.file("\(name)/Other books/Other set/1.png")
            let reopened = try SourceScanner.inspect(root, dataDirectory: fixtures.databaseDirectory)
            try verify(reopened.candidates.map(\.layout) == [.flat])
            try verify(Set(reopened.candidates[0].entries.map(\.relativePath)) == Set(files))
            try await catalog.update(source: source, entries: SourceScanner.rescan(source))
            let after = try await catalog.snapshot()
            try verify(after.videoWorks.first { $0.id == work.id } == work)
            try verify(after.media.filter { $0.source.id == source.id } == before.media.filter { $0.source.id == source.id })
        }
    }

    static func checkVideoWorkIndex() async throws {
        let fixtures = try Fixtures()
        let complete = "Works/Maker/Complete"
        let compact = "Compact"
        for file in ["视频/影片.mp4", "官方样张/样张.jpg", "附加写真集/图册 2/封面.jpg", "附加写真集/图册 2/照片 1.jpg"] {
            try fixtures.file(complete + "/" + file)
        }
        for file in ["影片.mov", "官方样张.jpg", "附加写真集/照片 2.png"] {
            try fixtures.file(compact + "/" + file)
        }
        let catalog = try Catalog(directory: fixtures.databaseDirectory)
        for (path, layout) in [("Works", Layout.multiCreator), (compact, .flat)] {
            let inspection = try SourceScanner.inspect(fixtures.directory(path), dataDirectory: fixtures.databaseDirectory)
            try verify(inspection.candidates.map(\.layout) == [layout])
            let candidate = try required(inspection.candidates.first)
            try verify(candidate.videoWorkCount == 1 && candidate.albumCount == 1)
            try await catalog.importSource(root: inspection.root, candidate: candidate)
        }
        let reopened = try Catalog(directory: fixtures.databaseDirectory)
        let initial = try await reopened.snapshot()
        let work = try required(initial.videoWorks.first { $0.structure == .complete })
        let flat = try required(initial.videoWorks.first { $0.structure == .compact })
        try verify(work.relativePath == "Maker/Complete" && work.samples.map(\.name) == ["样张.jpg"])
        try verify(work.photoSets.first?.cover?.name == "封面.jpg")
        try verify(flat.relativePath.isEmpty && flat.photoSets.first?.cover?.name == "官方样张.jpg")
        for source in initial.sources {
            let scan = try SourceScanner.scan(source)
            try verify(scan.matches(initial, for: source))
        }

        let completeAlbum = SourceAlbumKey(media: work.video)
        let compactAlbum = SourceAlbumKey(media: flat.video)
        let completeCover = [work.samples[0].id, work.photoSets[0].photos[0].id]
        let compactCover = [flat.photoSets[0].photos[0].id]
        let worksTag = try await reopened.addTag(named: "作品", to: completeAlbum)
        try await reopened.addTag(worksTag.id, to: compactAlbum)
        try await reopened.replaceCover(completeCover, for: completeAlbum)
        try await reopened.replaceCover(compactCover, for: compactAlbum)
        let completeSettings = try await reopened.sourceAlbumOrganization(for: completeAlbum)
        let compactSettings = try await reopened.sourceAlbumOrganization(for: compactAlbum)
        try verify(completeSettings.effectiveCoverIDs == completeCover && compactSettings.effectiveCoverIDs == compactCover)
        try verify(completeSettings.tags == [worksTag] && compactSettings.tags == [worksTag])

        let tagged = try await reopened.sourceAlbumIndex().taggedAlbums[worksTag.id]
        let index = SearchIndex(media: initial.media, sources: initial.sources)
        let taggedPhotos = index.globalSearch("照片", mode: .fuzzy, directories: false, files: true, taggedAlbums: tagged)
        try verify(Set(taggedPhotos.compactMap(\.sourceAlbum)) == [completeAlbum, compactAlbum])
        try verify(taggedPhotos.count == 2)
        let intermediate = SourceAlbumKey(sourceID: work.video.source.id, relativePath: work.relativePath + "/官方样张")
        try await expectAsyncError(AlbumOrganizationError.self) {
            try await reopened.setFavorite(true, for: intermediate)
        }

        try await reopened.markUnavailable(source: work.video.source)
        let offline = try await reopened.snapshot()
        try verify(offline.videoWorks.first { $0.id == work.id }?.video.isAvailable == false)
        try fixtures.file(complete + "/附加写真集/图册 2/照片 2.jpg")
        let scan = try SourceScanner.scan(work.video.source)
        try verify(!scan.matches(initial, for: work.video.source))
        let scanned = scan.entries
        try await reopened.update(source: work.video.source, entries: scanned)
        let rescanned = try await reopened.snapshot()
        let updated = try required(rescanned.videoWorks.first { $0.id == work.id })
        try verify(updated.video.isAvailable && updated.photoSets[0].photos.map(\.name) == ["照片 1.jpg", "照片 2.jpg"])
        try verify(scan.matches(rescanned, for: updated.video.source))
        for file in scanned {
            let contents = try Data(contentsOf: work.video.source.url.appendingPathComponent(file.relativePath))
            try verify(contents == Data("fixture".utf8))
        }
    }

    static func checkFlexibleVideoWorks() async throws {
        let fixtures = try Fixtures()
        for path in [
            "Parent/album/video.mp4", "Parent/album/pictures/2.png", "Parent/album/pictures/1.png",
            "Parent/album/pictures/.hidden.jpg", "Parent/album/pictures/note.txt",
            "Parent/WithStills/Movie/main.mkv", "Parent/WithStills/Movie/behind.jpg",
            "Parent/WithStills/Stills/spot.jpg", "Parent/WithStills/Books/Set 10/p1.png",
            "Parent/WithStills/Books/Set 2/front.jpg", "Parent/WithStills/Books/Set 2/p1.png",
            "Parent/WithoutStills/Screen/main.mov", "Parent/WithoutStills/Extras/Set 1/p1.png",
            "Parent/PhotoAlbum/ordinary.jpg",
            "CompactSample/feature.mp4", "CompactSample/preview.png", "CompactSample/photos/p1.jpg",
            "Ordinary/Video/movie.mp4", "Ordinary/Pictures/1.png",
        ] {
            try fixtures.file(path)
        }

        let catalog = try Catalog(directory: fixtures.databaseDirectory)
        let direct = try SourceScanner.inspect(fixtures.directory("Parent/album"), dataDirectory: fixtures.databaseDirectory)
        try verify(direct.candidates.map(\.layout) == [.flat])
        let directCandidate = try required(direct.candidates.first)
        try verify(directCandidate.videoWorkCount == 1 && directCandidate.albumCount == 1)
        try verify(Set(directCandidate.entries.map(\.relativePath)) == ["video.mp4", "pictures/1.png", "pictures/2.png"])
        try await catalog.importSource(root: direct.root, candidate: directCandidate)

        let parent = try SourceScanner.inspect(fixtures.directory("Parent"), dataDirectory: fixtures.databaseDirectory)
        try verify(parent.candidates.map(\.layout) == [.creator])
        let parentCandidate = try required(parent.candidates.first)
        try verify(parentCandidate.videoWorkCount == 3 && parentCandidate.albumCount == 4)
        try await catalog.importSource(root: parent.root, candidate: parentCandidate)

        let reopened = try Catalog(directory: fixtures.databaseDirectory)
        let snapshot = try await reopened.snapshot()
        let byRoot = Dictionary(uniqueKeysWithValues: snapshot.videoWorks.map { ($0.relativePath, $0) })
        for path in ["", "album"] {
            let work = try required(byRoot[path])
            try verify(work.structure == .compact && work.samples.isEmpty)
            let book = try required(work.photoSets.first)
            try verify(work.photoSets.count == 1 && book.title == "pictures" && book.cover == nil)
            try verify(book.photos.map(\.name) == ["1.png", "2.png"])
            try verify(book.photos.allSatisfy { SourceAlbumKey(media: $0) == SourceAlbumKey(media: work.video) })
        }
        let withStills = try required(byRoot["WithStills"])
        try verify(withStills.structure == .complete && withStills.samples.map(\.name) == ["spot.jpg"])
        try verify(withStills.photoSets.map(\.title) == ["Set 2", "Set 10"])
        try verify(withStills.photoSets[0].cover == nil && withStills.photoSets[0].photos.map(\.name) == ["front.jpg", "p1.png"])
        let withoutStills = try required(byRoot["WithoutStills"])
        try verify(withoutStills.structure == .complete && withoutStills.samples.isEmpty)
        try verify(snapshot.media.contains { $0.relativePath == "PhotoAlbum/ordinary.jpg" && $0.workAlbumPath == nil })
        try verify(snapshot.media.contains { $0.relativePath == "WithStills/Movie/behind.jpg" })

        let completeDirect = try SourceScanner.inspect(fixtures.directory("Parent/WithStills"),
                                                       dataDirectory: fixtures.databaseDirectory)
        try verify(completeDirect.candidates.map(\.layout) == [.flat])
        try await reopened.importSource(root: completeDirect.root, candidate: required(completeDirect.candidates.first))
        let imported = try await reopened.snapshot()
        let behind = try required(imported.media.first {
            $0.source.path == completeDirect.root.path && $0.relativePath == "Movie/behind.jpg"
        })
        try await reopened.update(source: behind.source, entries: SourceScanner.rescan(behind.source))
        let rescanned = try await reopened.snapshot()
        try verify(rescanned.media.contains { $0.id == behind.id && $0.existsInSource })

        let compactSample = fixtures.directory("CompactSample")
        guard case .recognized(let work) = try SourceScanner.inspectVideoWork(compactSample, dataDirectory: fixtures.databaseDirectory) else {
            throw CheckFailure(location: "未识别带任意命名子册封面的简化作品")
        }
        try verify(work.samples.isEmpty && work.photoSets.first?.cover?.relativePath == "preview.png")
        try fixtures.file("CompactSample/extra.jpg")
        guard case .recognized(let twoImages) = try SourceScanner.inspectVideoWork(compactSample, dataDirectory: fixtures.databaseDirectory) else {
            throw CheckFailure(location: "根目录普通图片影响作品识别")
        }
        try verify(twoImages.samples.isEmpty && twoImages.photoSets.count == 2)
        try fixtures.file("CompactSample/官方样张.jpg")
        try fixtures.file("CompactSample/官方样张.png")
        guard case .recognized(let markedImages) = try SourceScanner.inspectVideoWork(compactSample, dataDirectory: fixtures.databaseDirectory) else {
            throw CheckFailure(location: "同层图片的文件名不应阻止识别简化作品")
        }
        try verify(Set(markedImages.photoSets[0].photos.map(\.relativePath)) ==
                   ["extra.jpg", "preview.png", "官方样张.jpg", "官方样张.png"])

        let ordinary = try SourceScanner.inspect(fixtures.directory("Ordinary"), dataDirectory: fixtures.databaseDirectory)
        let ordinaryCandidate = try required(ordinary.candidates.first)
        try verify(ordinary.candidates.map(\.layout) == [.creator])
        try verify(ordinaryCandidate.videoWorkCount == 0 && ordinaryCandidate.albumCount == 2)

        try fixtures.file("Parent/WithStills/OtherStills/1.jpg")
        let ambiguous = fixtures.directory("Parent/WithStills")
        guard case .ambiguous = try SourceScanner.inspectVideoWork(ambiguous, dataDirectory: fixtures.databaseDirectory) else {
            throw CheckFailure(location: "多个并列样张目录应报告歧义")
        }

        try fixtures.file("Parent/WithoutStills/Extras/Set 2/封面.jpg")
        let coverOnly = fixtures.directory("Parent/WithoutStills")
        guard case .ambiguous = try SourceScanner.inspectVideoWork(coverOnly, dataDirectory: fixtures.databaseDirectory) else {
            throw CheckFailure(location: "只有专用封面且无照片的图册应报告歧义")
        }
    }

    static func checkCompactRootImages() async throws {
        let fixtures = try Fixtures()
        let cases: [(String, [String], [String], [String], String?)] = [
            ("Tape", ["cover.jpg"], ["cover.jpg"], [], nil),
            ("Covered", ["cover.jpg", "Book/page.jpg"], ["cover.jpg"], ["Book"], "cover.jpg"),
            ("Root", ["2.jpg", "10.jpg", "官方样张.jpg"], [], ["同层图片"], nil),
            ("Both", ["2.jpg", "10.jpg", "官方样张.jpg", "Book/page.jpg"], [], ["同层图片", "Book"], nil),
        ]
        let catalog = try Catalog(directory: fixtures.databaseDirectory)
        for (name, images, _, _, _) in cases {
            for path in ["main.mp4"] + images { try fixtures.file("Parent/\(name)/\(path)") }
            let direct = try SourceScanner.inspect(fixtures.directory("Parent/\(name)"), dataDirectory: fixtures.databaseDirectory)
            try await catalog.importSource(root: direct.root, candidate: required(direct.candidates.first))
        }
        let parent = try SourceScanner.inspect(fixtures.directory("Parent"), dataDirectory: fixtures.databaseDirectory)
        try await catalog.importSource(root: parent.root, candidate: required(parent.candidates.first))

        let snapshot = try await catalog.snapshot()
        try verify(snapshot.videoWorks.count == cases.count * 2)
        for (name, images, tape, titles, cover) in cases {
            let works = snapshot.videoWorks.filter { $0.title == name }
            try verify(works.count == 2)
            for work in works {
                try verify(work.structure == .compact && work.browsableSamples.isEmpty)
                try verify(work.tapeCoverCandidates.map(\.name) == tape && work.photoSets.map(\.title) == titles)
                try verify(work.photoSets.last?.cover?.name == cover)
                try verify(work.photoSets.flatMap(\.photos).map(\.name) ==
                           images.map { ($0 as NSString).lastPathComponent }.filter { $0 != "cover.jpg" })
            }
        }

        let exportedFile = fixtures.directory("root-images.json")
        try await catalog.portableBackup().encoded().write(to: exportedFile)
        let backup = try PortableLibraryBackup.load(exportedFile)
        let restoredData = fixtures.directory("Restore")
        let restore = try Catalog(directory: restoredData)
        let moved = fixtures.directory("Relocated")
        try FileManager.default.copyItem(at: parent.root, to: moved)
        // Map the separately registered direct sources to disjoint copies.
        let directCopy = fixtures.directory("Relocated direct")
        try FileManager.default.copyItem(at: parent.root, to: directCopy)
        let mappings = Dictionary(uniqueKeysWithValues: snapshot.sources.map {
            ($0.id, $0.path == parent.root.path ? moved :
                directCopy.appendingPathComponent($0.name, isDirectory: true))
        })
        let preview = try backup.preview(mappings: mappings, dataDirectory: restoredData)
        try await restore.restorePortableBackup(backup, preview: preview, dataDirectory: restoredData)
        let restored = try await restore.snapshot()
        for work in snapshot.videoWorks {
            let copy = try required(restored.videoWorks.first { $0.id == work.id })
            try verify(copy.tapeCoverCandidates.map(\.id) == work.tapeCoverCandidates.map(\.id) &&
                       copy.photoSets.map(\.title) == work.photoSets.map(\.title) &&
                       copy.photoSets.map { $0.cover?.id } == work.photoSets.map { $0.cover?.id } &&
                       copy.photoSets.map { $0.photos.map(\.id) } == work.photoSets.map { $0.photos.map(\.id) })
        }

        let tape = try required(snapshot.videoWorks.first { $0.title == "Tape" && $0.relativePath.isEmpty })
        try fixtures.file("Parent/Tape/Book/photo.jpg")
        try await catalog.update(source: tape.video.source, entries: SourceScanner.rescan(tape.video.source))
        let rescanned = try await catalog.snapshot()
        let withBook = try required(rescanned.videoWorks.first { $0.id == tape.id })
        try verify(withBook.tapeCoverCandidates.map(\.id) == tape.tapeCoverCandidates.map(\.id) &&
                   withBook.photoSets.first?.cover?.id == tape.tapeCoverCandidates.first?.id)
    }

    static func checkLegacyWorkAlbumOrganization() async throws {
        let fixtures = try Fixtures()
        for path in ["Complete/视频/影片.mp4", "Complete/官方样张/样张.jpg", "Complete/附加写真集/写真/封面.jpg",
                     "Complete/附加写真集/写真/完整照片.jpg", "Compact/影片.mov", "Compact/官方样张.jpg",
                     "Compact/附加写真集/简化照片.jpg"] {
            try fixtures.file("Legacy/" + path)
        }
        let inspection = try SourceScanner.inspect(fixtures.directory("Legacy"), dataDirectory: fixtures.databaseDirectory)
        let shallowWorks = try required(inspection.candidates.first { $0.layout == .creator })
        let catalog = try Catalog(directory: fixtures.databaseDirectory)
        try await catalog.importSource(root: inspection.root, candidate: shallowWorks)
        // Model the indexed rows after a legacy multi-creator source recognizes its shallow works.
        try fixtures.sql("UPDATE sources SET layout = 'multi-creator'")
        let snapshot = try await catalog.snapshot()
        let complete = try required(snapshot.videoWorks.first { $0.structure == .complete })
        let compact = try required(snapshot.videoWorks.first { $0.structure == .compact })
        let completeKey = SourceAlbumKey(sourceID: complete.video.source.id, relativePath: "Complete")
        let compactKey = SourceAlbumKey(sourceID: compact.video.source.id, relativePath: "Compact")
        let photographs = [complete.photoSets[0].photos[0], compact.photoSets[0].photos[0]]
        try verify(SourceAlbumKey(media: photographs[0]) == completeKey && SourceAlbumKey(media: photographs[1]) == compactKey)
        let tag = try await catalog.addTag(named: "浅层作品", to: completeKey)
        try await catalog.addTag(tag.id, to: compactKey)
        try await catalog.replaceCover([photographs[0].id, complete.samples[0].id], for: completeKey)
        try await catalog.replaceCover([photographs[1].id], for: compactKey)
        let collectionID = try await catalog.createAlbum(named: "作品选片")
        try await catalog.append(mediaIDs: [photographs[1].id], to: collectionID)
        let intermediary = SourceAlbumKey(sourceID: complete.video.source.id, relativePath: "Complete/官方样张")
        try await expectAsyncError(AlbumOrganizationError.self) {
            try await catalog.setFavorite(true, for: intermediary)
        }

        let reopened = try Catalog(directory: fixtures.databaseDirectory)
        let loaded = try await reopened.snapshot()
        let albums = try await reopened.sourceAlbumIndex()
        let index = SearchIndex(media: loaded.media, sources: loaded.sources)
        let workHits = index.globalSearch("", mode: .fuzzy, directories: true, files: false,
                                          taggedAlbums: albums.taggedAlbums[tag.id])
        try verify(Set(workHits.compactMap(\.sourceAlbum)) == [completeKey, compactKey] && workHits.count == 2)
        let groups = index.globalSearch("官方样张", mode: .exact, directories: true, files: false)
        try verify(groups.count == 1 && groups[0].category == .directory && groups[0].sourceAlbum == nil)

        let collection = try required(loaded.albums.first { $0.id == collectionID })
        let selectedAlbums = albums.albums(matchingAnyTagIDs: [tag.id, .max])
        try verify(index.globalSearch("官方样张", mode: .exact, directories: true, files: false,
                                      taggedAlbums: selectedAlbums).isEmpty)
        let collectionResults = index.globalSearch("照片", mode: .fuzzy, directories: false, files: true,
                                                   taggedAlbums: selectedAlbums) { result in
            if case .file(let item) = result { return collection.mediaIDs.contains(item.id) }
            return false
        }
        try verify(collectionResults.count == 1 && collectionResults.first?.sourceAlbum == compactKey)
        if case .file(let item) = try required(collectionResults.first) { try verify(item.id == photographs[1].id) }

        for (photo, key) in zip(photographs, [completeKey, compactKey]) {
            let hits = index.globalSearch(photo.name, mode: .exact, directories: false, files: true,
                                          taggedAlbums: albums.taggedAlbums[tag.id])
            guard case .file(let found) = try required(hits.first) else {
                throw CheckFailure(location: "作品照片未生成文件搜索结果")
            }
            try verify(found.id == photo.id && SourceAlbumKey(media: found) == key)
            let organization = try await reopened.sourceAlbumOrganization(for: key)
            try verify(organization.tags == [tag] && organization.effectiveCoverIDs.first == photo.id)
        }
    }

    static func checkAudioCatalogUpgrade() async throws {
        let fixtures = try Fixtures()
        let sourceURL = fixtures.directory("Source")
        let tracks = ["Music/1.MP3", "Music/2.m4a", "Music/3.FLAC", "Music/10.wav"]
        let workFiles = ["Work/video.mp4", "Work/官方样张.jpg", "Work/pictures/1.png", "Work/sidecar.wav"]
        let paths = tracks + workFiles + ["Music/2.jpg", "Work/pictures/cue.mp3"]
        for path in paths { try fixtures.file("Source/" + path) }

        let root = sourceURL.path.replacingOccurrences(of: "'", with: "''")
        let migrations = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../../shared/migrations").standardizedFileURL
        try FileManager.default.createDirectory(at: fixtures.databaseDirectory, withIntermediateDirectories: true)
        try Data().write(to: fixtures.databaseDirectory.appendingPathComponent("catalog.sqlite3"))
        for migration in ["001-initial.sql", "002-pending-rename.sql", "003-album-organization.sql",
                          "004-video-works.sql", "005-source-media-identities.sql"] {
            try fixtures.sql(String(contentsOf: migrations.appendingPathComponent(migration), encoding: .utf8))
        }
        try fixtures.sql("""
            INSERT INTO sources (id, path, layout) VALUES (4, '\(root)', 'creator');
            INSERT INTO media VALUES (8, 4, 'Work/video.mp4', 'video', 1),
                (9, 4, 'Work/官方样张.jpg', 'image', 1), (10, 4, 'Work/pictures/1.png', 'image', 1),
                (11, 4, 'Work/Offline.png', 'image', 0);
            UPDATE catalog_identity_sequence SET last_id = 50 WHERE entity = 'media';
            INSERT INTO albums (id, name) VALUES (20, '旧合集');
            INSERT INTO album_media VALUES (20, 8, 1), (20, 10, 0);
            INSERT INTO source_album_organization VALUES (30, 4, 'Work', 1, 7);
            INSERT INTO tags (id, name, normalized_name) VALUES (31, '旧标签', '旧标签');
            INSERT INTO source_album_tags VALUES (30, 31);
            INSERT INTO source_album_cover_media VALUES (30, 9, 0), (30, 10, 1);
            INSERT INTO video_works VALUES (8, 'compact');
            INSERT INTO video_work_images VALUES (8, 9, 'sample', 0, 0), (8, 10, 'photo', 0, 0);
            """)
        let oldVersion = try fixtures.scalar("PRAGMA user_version")
        try verify(oldVersion == 5)

        let catalog = try Catalog(directory: fixtures.databaseDirectory)
        let newVersion = try fixtures.scalar("PRAGMA user_version")
        try verify(newVersion == 7)
        let migrated = try await catalog.snapshot()
        let source = try required(migrated.sources.first)
        let work = try required(migrated.videoWorks.first)
        let albumKey = SourceAlbumKey(sourceID: source.id, relativePath: "Work")
        let album = try await catalog.sourceAlbumOrganization(for: albumKey)
        try verify(source.id == 4 && source.layout == .creator)
        try verify(migrated.media.map(\.id).sorted() == [8, 9, 10, 11])
        try verify(migrated.media.first { $0.id == 11 }?.isAvailable == false)
        try verify(migrated.albums.first?.mediaIDs == [10, 8])
        try verify(album.favorite && album.ratingHalf == 7 && album.tags.map(\.id) == [31] &&
                   album.configuredCoverIDs == [9, 10] && album.effectiveCoverIDs == [9, 10])
        try verify(work.video.id == 8 && work.samples.map(\.id) == [9] && work.photoSets.first?.photos.map(\.id) == [10])
        try verify(work.tapeCoverCandidates.map(\.id) == [9] && work.browsableSamples.isEmpty && work.photoSets.first?.cover?.id == 9)

        try await catalog.update(source: source, entries: SourceScanner.rescan(source))
        let rescanned = try await catalog.snapshot()
        let indexedTracks = rescanned.media.filter { $0.kind == .audio && $0.parentRelativePath == "Music" }
        try verify(Set(indexedTracks.map(\.relativePath)) == Set(tracks))
        try verify(indexedTracks.allSatisfy { $0.isAvailable && $0.id > 50 && $0.album == "Music" })
        let rescannedWork = try required(rescanned.videoWorks.first)
        try verify(rescannedWork.video.id == work.video.id && rescannedWork.samples.isEmpty &&
                   rescannedWork.photoSets == work.photoSets && rescanned.albums == migrated.albums)
        try verify(rescanned.media.first { $0.relativePath == "Work/sidecar.wav" }?.kind == .audio)

        let music = try SourceScanner.inspect(sourceURL.appendingPathComponent("Music"), dataDirectory: fixtures.databaseDirectory)
        try verify(music.candidates.first?.layout == .flat && music.candidates.first?.entries.filter { $0.kind == .audio }.count == 4)
    }

    static func checkSourceAlbumOrganization() async throws {
        let fixtures = try Fixtures()
        let sourceURL = fixtures.directory("Source")
        for name in ["Maker/Album/Image 2.png", "Maker/Album/Image 10.jpg", "Maker/Album/Clip.mp4", "Maker/Album2/Image.png"] {
            try fixtures.file("Source/" + name)
        }
        let root = sourceURL.path.replacingOccurrences(of: "'", with: "''")
        let sourceFile = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let migrations = sourceFile.appendingPathComponent("../../../../shared/migrations").standardizedFileURL
        try FileManager.default.createDirectory(at: fixtures.databaseDirectory, withIntermediateDirectories: true)
        try Data().write(to: fixtures.databaseDirectory.appendingPathComponent("catalog.sqlite3"))
        for migration in ["001-initial.sql", "002-pending-rename.sql"] {
            try fixtures.sql(String(contentsOf: migrations.appendingPathComponent(migration), encoding: .utf8))
        }
        try fixtures.sql("""
            INSERT INTO sources (id, path, layout) VALUES (4, '\(root)', 'multi-creator');
            INSERT INTO media (id, source_id, relative_path, kind)
                VALUES (8, 4, 'Maker/Album/Image 2.png', 'image'), (9, 4, 'Maker/Album/Image 10.jpg', 'image'),
                       (10, 4, 'Maker/Album/Clip.mp4', 'video'), (11, 4, 'Maker/Album2/Image.png', 'image');
            INSERT INTO albums (id, name) VALUES (20, '旧版合集');
            INSERT INTO album_media VALUES (20, 8, 1), (20, 11, 0);
            """)
        let originalVersion = try fixtures.scalar("PRAGMA user_version")
        try verify(originalVersion == 2)

        let catalog = try Catalog(directory: fixtures.databaseDirectory)
        let source = try required(try await catalog.snapshot().sources.first)
        let album = SourceAlbumKey(sourceID: source.id, relativePath: "Maker/Album")
        let sibling = SourceAlbumKey(sourceID: source.id, relativePath: "Maker/Album2")
        let defaultOrganization = try await catalog.sourceAlbumOrganization(for: album)
        try verify(defaultOrganization.ratingHalf == nil && !defaultOrganization.favorite &&
                   defaultOrganization.configuredCoverIDs.isEmpty && defaultOrganization.effectiveCoverIDs == [8])
        try await catalog.setFavorite(true, for: album)
        try await catalog.setRatingHalf(0, for: album)
        try await catalog.setRatingHalf(7, for: sibling)
        let trip = try await catalog.addTag(named: "　 ＴＲＩＰ   图片 ", to: album)
        let duplicate = try await catalog.addTag(named: "trip 图片", to: sibling)
        try verify(duplicate == trip && trip.name == "TRIP 图片" && trip.normalizedName == "trip 图片")
        try verify(SourceAlbumTag.names(from: "ΟΣ İ").normalized == "οσ i\u{0307}")
        let scenic = try await catalog.addTag(named: "风景", to: album)
        try await catalog.addTag(trip.id, to: sibling)
        let tagged = try await catalog.sourceAlbums(tagID: trip.id)
        try verify(tagged == [album, sibling])
        try await expectAsyncError(AlbumOrganizationError.self) {
            try await catalog.renameTag(trip.id, to: scenic.name)
        }
        try await catalog.renameTag(trip.id, to: "旅行")
        try await catalog.replaceCover([9, 8], for: album)
        try await expectAsyncError(AlbumOrganizationError.self) {
            try await catalog.replaceCover([9, 11], for: album)
        }
        try await expectAsyncError(AlbumOrganizationError.self) {
            try await catalog.replaceCover([10], for: album)
        }
        try fixtures.sql("""
            CREATE TRIGGER reject_second_cover BEFORE INSERT ON source_album_cover_media
            WHEN NEW.position = 1 BEGIN SELECT RAISE(ABORT, 'fixture failure'); END;
            """)
        do {
            try await catalog.replaceCover([8, 9], for: album)
            throw CheckFailure(location: "封面写入局部失败未报告")
        } catch {
            try verify(error.localizedDescription.contains("fixture failure"))
        }
        try fixtures.sql("DROP TRIGGER reject_second_cover")

        let reopened = try Catalog(directory: fixtures.databaseDirectory)
        let persisted = try await reopened.sourceAlbumOrganization(for: album)
        let persistedSibling = try await reopened.sourceAlbumOrganization(for: sibling)
        let library = try await reopened.snapshot()
        try verify(persisted.favorite && persisted.ratingHalf == 0 && persisted.tags.contains { $0.name == "旅行" })
        try verify(persistedSibling.ratingHalf == 7 && !persistedSibling.favorite)
        try verify(persisted.configuredCoverIDs == [9, 8] && persisted.effectiveCoverIDs == [9, 8])
        try verify(library.albums.first?.mediaIDs == [11, 8])
        let organizationIndex = try await reopened.sourceAlbumIndex()
        try verify(organizationIndex.configuredCovers[album] == [9, 8])
        try verify(organizationIndex.favoriteAlbums == [album] && organizationIndex.ratingsHalf == [album: 0, sibling: 7])
        try verify(organizationIndex.tags(for: album) == persisted.tags && organizationIndex.tags(for: sibling) == persistedSibling.tags)
        try verify(SourceAlbumTag.suggestions(matching: "旅", from: organizationIndex.tags).map(\.id) == [trip.id])
        let search = SearchIndex(media: library.media, sources: library.sources)
        let filtered = search.globalSearch("", mode: .fuzzy, directories: true, files: true,
                                           taggedAlbums: organizationIndex.taggedAlbums[scenic.id])
        try verify(filtered.filter { $0.category == .album }.map(\.sourceAlbum) == [album])
        try verify(filtered.count == 4 && filtered.allSatisfy { $0.sourceAlbum == album })
        let filteredFiles = search.globalSearch("Image", mode: .fuzzy, directories: false, files: true,
                                                taggedAlbums: organizationIndex.taggedAlbums[scenic.id])
        try verify(filteredFiles.count == 2 && filteredFiles.allSatisfy { $0.sourceAlbum == album })

        let other = try await reopened.addTag(named: "Other", to: sibling)
        let tagIndex = try await reopened.sourceAlbumIndex()
        try verify(tagIndex.albums(matchingAnyTagIDs: [scenic.id, other.id]) == [album, sibling])
        let overlapping = tagIndex.albums(matchingAnyTagIDs: [scenic.id, other.id, trip.id])
        let unionAlbums = search.globalSearch("", mode: .fuzzy, directories: true, files: false, taggedAlbums: overlapping)
        try verify(unionAlbums.count == 2 && Set(unionAlbums.compactMap(\.sourceAlbum)) == [album, sibling])
        let unionHits = search.globalSearch("Image", mode: .fuzzy, directories: false, files: true, taggedAlbums: overlapping)
        try verify(unionHits.count == 3 && Set(unionHits.compactMap(\.sourceAlbum)) == [album, sibling])
        let exact = search.globalSearch("Image.png", mode: .exact, directories: false, files: true, taggedAlbums: overlapping)
        try verify(exact.count == 1 && exact.first?.sourceAlbum == sibling)
        let unfiltered = tagIndex.albums(matchingAnyTagIDs: [])
        let stale = tagIndex.albums(matchingAnyTagIDs: [.max])
        try verify(unfiltered == nil && stale == [])
        try verify(search.globalSearch("Image", mode: .fuzzy, directories: false, files: true, taggedAlbums: unfiltered).count == 3)
        try verify(search.globalSearch("Image", mode: .fuzzy, directories: false, files: true, taggedAlbums: stale).isEmpty)
        try await reopened.removeTag(other.id, from: sibling)
        let unlinked = try await reopened.sourceAlbumIndex()
        try verify(unlinked.tags.contains(other) && unlinked.albums(matchingAnyTagIDs: [other.id]) == [])
        try await reopened.deleteTag(other.id)

        let removedCover = sourceURL.appendingPathComponent("Maker/Album/Image 10.jpg")
        let outside = fixtures.directory("Unavailable.jpg")
        try FileManager.default.moveItem(at: removedCover, to: outside)
        try await reopened.update(source: source, entries: SourceScanner.rescan(source))
        let fallback = try await reopened.sourceAlbumOrganization(for: album)
        try verify(fallback.configuredCoverIDs == [9, 8] && fallback.effectiveCoverIDs == [8])
        try FileManager.default.moveItem(at: outside, to: removedCover)
        try await reopened.update(source: source, entries: SourceScanner.rescan(source))
        let recovered = try await reopened.sourceAlbumOrganization(for: album)
        try verify(recovered.effectiveCoverIDs == [9, 8])
        try fixtures.file("Source/Maker/Album/Later.png")
        try await reopened.update(source: source, entries: SourceScanner.rescan(source))
        let upgraded = try await reopened.snapshot()
        let added = try required(upgraded.media.first { $0.name == "Later.png" })
        try verify(added.id > 11 && upgraded.albums.first?.mediaIDs == [11, 8])
        try await reopened.markUnavailable(source: source)
        let offline = try await reopened.sourceAlbumOrganization(for: album)
        try verify(offline.configuredCoverIDs == [9, 8] && offline.effectiveCoverIDs.isEmpty)

        try await reopened.setRatingHalf(nil, for: album)
        try await reopened.removeTag(trip.id, from: album)
        let detached = try await reopened.sourceAlbums(tagID: trip.id)
        try verify(detached == [sibling])
        try await reopened.deleteTag(trip.id)
        let remaining = try await reopened.albumTags()
        let deletedLinks = try await reopened.sourceAlbums(tagID: trip.id)
        let cleared = try await reopened.sourceAlbumOrganization(for: album)
        try verify(remaining == [scenic] && deletedLinks.isEmpty && cleared.ratingHalf == nil && cleared.favorite)
        let clearedIndex = try await reopened.sourceAlbumIndex()
        try verify(clearedIndex.favoriteAlbums == [album] && clearedIndex.ratingsHalf == [sibling: 7])
        try verify(clearedIndex.albums(matchingAnyTagIDs: [trip.id]) == [])
    }

    static func checkUnreadableWorkLookahead() throws {
        guard geteuid() != 0 else { return }
        let fixtures = try Fixtures()
        try fixtures.file("Source/Maker/Album/keep.jpg")
        let locked = fixtures.directory("Source/Maker/Album/locked")
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: false)
        try verify(chmod(locked.path, 0) == 0)
        defer { _ = chmod(locked.path, S_IRWXU) }
        let inspection = try SourceScanner.inspect(fixtures.directory("Source"), dataDirectory: fixtures.databaseDirectory)
        try verify(inspection.candidates.map(\.layout) == [.multiCreator])
        try verify(inspection.candidates[0].entries.map(\.relativePath) == ["Maker/Album/keep.jpg"])
    }

    private static func checkPhotoSpreads() throws {
        let cases: [(count: Int, coverSingle: Bool, pages: [[Int]])] = [
            (6, true, [[0], [1, 2], [3, 4], [5]]),
            (6, false, [[0, 1], [2, 3], [4, 5]]),
            (7, true, [[0], [1, 2], [3, 4], [5, 6]]),
            (7, false, [[0, 1], [2, 3], [4, 5], [6]]),
        ]
        for (count, coverSingle, pages) in cases {
            for (offset, spread) in pages.enumerated() {
                for page in spread {
                    let actual = PhotoSpread(index: page, count: count, coverSingle: coverSingle) { _ in true }
                    try verify(actual.first == spread[0])
                    try verify(actual.second == (spread.count == 2 ? spread[1] : nil))
                    try verify(actual.previous == (offset > 0 ? pages[offset - 1][0] : nil))
                    try verify(actual.next == (offset + 1 < pages.count ? pages[offset + 1][0] : nil))
                }
            }
        }

        let beforeVideo = PhotoSpread(index: 2, count: 7, coverSingle: false) { $0 != 3 }
        try verify(beforeVideo.first == 2 && beforeVideo.second == nil && beforeVideo.next == 3)
        let afterVideo = PhotoSpread(index: 4, count: 7, coverSingle: true) { $0 != 3 }
        try verify(afterVideo.first == 4 && afterVideo.second == nil && afterVideo.previous == 3 && afterVideo.next == 5)
    }

    static func checkLayouts() throws {
        let fixtures = try Fixtures()
        let root = fixtures.directory("Creators")
        try fixtures.file("Creators/Existing/01.JPG")
        try fixtures.file("Creators/北京/旅行/10.png")
        try fixtures.file("Creators/北京/旅行/2.MOV")
        try fixtures.file("Creators/北京/旅行/nested/ignored.png")
        try fixtures.file("Creators/北京/旅行/other nested/ignored.png")
        try fixtures.file("Creators/北京/旅行/.ignored.gif")
        try fixtures.file("Creators/北京/旅行/note.txt")
        try fixtures.file("outside.webp")
        try FileManager.default.createSymbolicLink(
            at: fixtures.directory("Creators/北京/旅行/link.webp"),
            withDestinationURL: fixtures.directory("outside.webp")
        )

        let inspection = try SourceScanner.inspect(root, dataDirectory: fixtures.databaseDirectory)
        try verify(inspection.candidates.map(\.layout) == [.creator, .multiCreator])
        try verify(inspection.candidates[0].entries.map(\.relativePath) == ["Existing/01.JPG"])
        try verify(Set(inspection.candidates[1].entries.map(\.relativePath)) == ["北京/旅行/10.png", "北京/旅行/2.MOV"])
        try verify(inspection.candidates[1].albumCount == 1)
    }

    static func checkMediaSort() async throws {
        let fixtures = try Fixtures()
        let root = fixtures.directory("Sort")
        let early = Date(timeIntervalSince1970: 1_000)
        let late = Date(timeIntervalSince1970: 2_000)

        for (name, size, time) in [("1.png", 20, late), ("2.png", 20, early),
                                   ("10.png", 3, early), ("20.png", 10, late)] {
            try fixtures.file("Sort/" + name)
            let url = root.appendingPathComponent(name)
            try Data(repeating: 1, count: size).write(to: url)
            try FileManager.default.setAttributes([.modificationDate: time], ofItemAtPath: url.path)
        }

        let catalog = try Catalog(directory: fixtures.databaseDirectory)
        let inspected = try SourceScanner.inspect(root, dataDirectory: fixtures.databaseDirectory)
        try await catalog.importSource(root: root, candidate: try required(inspected.candidates.first))
        let indexed = try await catalog.snapshot().media.reversed()
        let items = Array(indexed)
        // Leave a stale entry in the catalog to exercise live metadata failure.
        try FileManager.default.moveItem(at: root.appendingPathComponent("20.png"),
                                          to: fixtures.directory("unavailable.png"))

        try verify(MediaSort().arrange(items) == items)
        try verify(MediaSort(field: .name).arrange(items).map(\.name) == ["1.png", "2.png", "10.png", "20.png"])
        try verify(MediaSort(field: .name, descending: true).arrange(items).map(\.name) == ["20.png", "10.png", "2.png", "1.png"])
        try verify(MediaSort(field: .size).arrange(items).map(\.name) == ["10.png", "1.png", "2.png", "20.png"])
        try verify(MediaSort(field: .size, descending: true).arrange(items).map(\.name) == ["1.png", "2.png", "10.png", "20.png"])
        try verify(MediaSort(field: .modified).arrange(items).map(\.name) == ["2.png", "10.png", "1.png", "20.png"])
        try verify(MediaSort(field: .modified, descending: true).arrange(items).map(\.name) == ["1.png", "2.png", "10.png", "20.png"])
    }

    static func checkVideoWorks() throws {
        let fixtures = try Fixtures()
        for path in [
            "Complete/视频/影片.mp4", "Complete/官方样张/样张.jpg",
            "Complete/附加写真集/写真集 10/封面.png", "Complete/附加写真集/写真集 10/图片.png",
            "Complete/附加写真集/写真集 2/封面.jpg", "Complete/附加写真集/写真集 2/图片.png",
            "Compact/影片.MOV", "Compact/官方样张.jpg", "Compact/其他.jpg",
            "Compact/附加写真集/图片 10.png", "Compact/附加写真集/图片 2.png",
            "Ordinary/影片.mp4",
        ] {
            try fixtures.file(path)
        }
        let completeRoot = fixtures.directory("Complete")
        try FileManager.default.createSymbolicLink(
            at: completeRoot.appendingPathComponent("视频/链接.mp4"),
            withDestinationURL: fixtures.directory("Ordinary/影片.mp4")
        )
        let complete = try SourceScanner.inspectVideoWork(completeRoot, dataDirectory: fixtures.databaseDirectory)
        guard case .recognized(let work) = complete else {
            throw CheckFailure(location: "完整作品目录无法识别")
        }
        try verify(work.structure == .complete && work.video.relativePath == "视频/影片.mp4")
        try verify(work.samples.map(\.relativePath) == ["官方样张/样张.jpg"])
        try verify(work.photoSets.map(\.relativePath) == ["附加写真集/写真集 2", "附加写真集/写真集 10"])
        try verify(work.photoSets[0].cover?.relativePath == "附加写真集/写真集 2/封面.jpg")
        try verify(work.photoSets[1].photos.map(\.relativePath) == ["附加写真集/写真集 10/图片.png"])

        let compactRoot = fixtures.directory("Compact")
        let compact = try SourceScanner.inspectVideoWork(compactRoot, dataDirectory: fixtures.databaseDirectory)
        guard case .recognized(let flat) = compact else {
            throw CheckFailure(location: "简化作品目录无法识别")
        }
        try verify(flat.structure == .compact && flat.video.relativePath == "影片.MOV")
        try verify(flat.samples.isEmpty && flat.photoSets.count == 2)
        try verify(Set(flat.photoSets[0].photos.map(\.relativePath)) == ["官方样张.jpg", "其他.jpg"])
        try verify(flat.photoSets[1].photos.map(\.relativePath) == ["附加写真集/图片 2.png", "附加写真集/图片 10.png"])

        let ordinary = fixtures.directory("Ordinary")
        guard case .unrecognized = try SourceScanner.inspectVideoWork(ordinary, dataDirectory: fixtures.databaseDirectory) else {
            throw CheckFailure(location: "普通媒体目录被误判为作品")
        }
        let normalImport = try SourceScanner.inspect(ordinary, dataDirectory: fixtures.databaseDirectory)
        try verify(normalImport.candidates.map(\.layout) == [.flat])

        try fixtures.file("Compact/Other/Album/second.mp4")
        guard case .ambiguous = try SourceScanner.inspectVideoWork(compactRoot, dataDirectory: fixtures.databaseDirectory) else {
            throw CheckFailure(location: "额外层级中发现多个主视频时应报告歧义")
        }
        try fixtures.file("Compact/SAMPLE.mkv")
        guard case .ambiguous = try SourceScanner.inspectVideoWork(compactRoot, dataDirectory: fixtures.databaseDirectory) else {
            throw CheckFailure(location: "多个主视频应报告歧义")
        }
        try fixtures.file("Complete/附加写真集/写真集 2/封面.png")
        guard case .ambiguous = try SourceScanner.inspectVideoWork(completeRoot, dataDirectory: fixtures.databaseDirectory) else {
            throw CheckFailure(location: "多个封面应报告歧义")
        }
    }

    static func checkVideoFormats() async throws {
        let fixtures = try Fixtures()
        let source = fixtures.directory("Video")
        for name in ["clip.TS", "clip.ts.mov", "clip.mkv", "clip.webm", "clip.avi"] {
            try fixtures.file("Video/" + name)
        }
        let inspection = try SourceScanner.inspect(source, dataDirectory: fixtures.databaseDirectory)
        let candidate = try required(inspection.candidates.first)
        try verify(Set(candidate.entries.map(\.relativePath)) == ["clip.TS", "clip.ts.mov", "clip.mkv", "clip.webm", "clip.avi"])
        try verify(candidate.entries.allSatisfy { $0.kind == .video })
        let catalog = try Catalog(directory: fixtures.databaseDirectory)
        try await catalog.importSource(root: source, candidate: candidate)
        let library = try await catalog.snapshot()
        let index = SearchIndex(media: library.media, sources: library.sources)
        for name in ["clip.TS", "clip.mkv", "clip.webm", "clip.avi"] {
            let found = index.search(name.lowercased(), mode: .exact, directories: false, files: true)
            try verify(found.map(\.name) == [name])
        }
    }

    static func checkPortableBackup() async throws {
        let fixtures = try Fixtures()
        try fixtures.file("Original A/Gallery/1.jpg")
        try fixtures.file("Original A/Gallery/2.jpg")
        try fixtures.file("Original B/3.flac")
        try fixtures.file("Original B/4.mp4")
        try fixtures.file("Original B/5.jpg")
        let before = try Catalog(directory: fixtures.databaseDirectory)
        for folder in ["Original A", "Original B"] {
            let inspection = try SourceScanner.inspect(fixtures.directory(folder), dataDirectory: fixtures.databaseDirectory)
            try await before.importSource(root: inspection.root, candidate: inspection.candidates[0])
        }
        let scanned = try await before.snapshot()
        let byName = Dictionary(uniqueKeysWithValues: scanned.media.map { ($0.name, $0.id) })
        let ordered = try ["3.flac", "1.jpg", "2.jpg"].map { try required(byName[$0]) }
        let albumID = try await before.createAlbum(named: "保留次序")
        try await before.append(mediaIDs: ordered, to: albumID)
        let gallery = SourceAlbumKey(sourceID: scanned.sources[0].id, relativePath: "Gallery")
        try await before.setFavorite(true, for: gallery)
        try await before.setRatingHalf(7, for: gallery)
        _ = try await before.addTag(named: "归档", to: gallery)

        let exported = try await before.portableBackup().encoded()
        let asText = String(decoding: exported, as: UTF8.self)
        try verify(!asText.contains(fixtures.directory("Original A").deletingLastPathComponent().path))
        try verify(!asText.contains("/Users/") && !asText.contains("Original A/Gallery"))
        let exportedFile = fixtures.directory("backup.json")
        try exported.write(to: exportedFile)
        let backup = try PortableLibraryBackup.load(exportedFile)
        try verify(backup.sources.map(\.name) == ["Original A", "Original B"])
        try fixtures.file("Moved A/Gallery/1.jpg")
        try fixtures.file("Moved B/3.flac")
        try fixtures.file("Moved B/4.mp4")
        try fixtures.file("Moved B/5.jpg")
        let locations = Dictionary(uniqueKeysWithValues: zip(
            backup.sources.map(\.id), ["Moved A", "Moved B"].map { fixtures.directory($0).resolvingSymlinksInPath() }
        ))
        let data = fixtures.directory("Restored")
        let restore = try Catalog(directory: data)
        let partial = try backup.preview(mappings: [:], dataDirectory: data)
        try verify(partial.sources.allSatisfy { $0.folder == nil })
        try await expectAsyncError(LibraryBackupError.self) {
            try await restore.restorePortableBackup(backup, preview: partial, dataDirectory: data)
        }
        let sharedRoot = try required(locations[backup.sources[0].id])
        try expectError(LibraryBackupError.self) {
            try backup.preview(mappings: Dictionary(uniqueKeysWithValues: backup.sources.map { ($0.id, sharedRoot) }),
                               dataDirectory: data)
        }
        let preview = try backup.preview(mappings: locations, dataDirectory: data)
        try verify(preview.sources[0].matching == ["Gallery/1.jpg"] && preview.sources[0].missing == ["Gallery/2.jpg"])
        try verify(preview.collections[0].matching == 2 && preview.collections[0].missing == 1)
        try await restore.restorePortableBackup(backup, preview: preview, dataDirectory: data)
        let restored = try await restore.snapshot()
        try verify(restored.albums.first?.mediaIDs == ordered)
        try verify(restored.sources.map(\.name).sorted() == ["Original A", "Original B"])
        try verify(Set(restored.media.map(\.id)) == Set(scanned.media.map(\.id)))
        try verify(restored.media.first { $0.name == "2.jpg" }?.existsInSource == false)
        try verify(restored.media.first { $0.name == "3.flac" }?.kind == .audio)
        let organization = try await restore.sourceAlbumOrganization(for: gallery)
        try verify(organization.favorite && organization.ratingHalf == 7 && organization.tags.map(\.name) == ["归档"])
        try await expectAsyncError(LibraryBackupError.self) {
            try await restore.restorePortableBackup(backup, preview: preview, dataDirectory: data)
        }
        let stable = try await restore.snapshot()
        try verify(restored.sources == stable.sources && restored.media == stable.media)

        var malformed = try required(JSONSerialization.jsonObject(with: exported) as? [String: Any])
        var tables = try required(malformed["tables"] as? [String: [[Any]]])
        let malformedFile = fixtures.directory("work-without-photos.json")
        tables["video_work_images"] = []
        for name in ["3.flac", "4.mp4"] {
            tables["video_works"] = [[try required(byName[name]), "compact"]]
            malformed["tables"] = tables
            try JSONSerialization.data(withJSONObject: malformed).write(to: malformedFile)
            try expectError(LibraryBackupError.self) { try PortableLibraryBackup.load(malformedFile) }
        }

        tables["video_work_images"] = [[try required(byName["4.mp4"]), "photo", 0, 0, try required(byName["5.jpg"])]]
        malformed["tables"] = tables
        try JSONSerialization.data(withJSONObject: malformed).write(to: malformedFile)
        try expectError(LibraryBackupError.self) { try PortableLibraryBackup.load(malformedFile) }

        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../../shared/fixtures/picosmic-backup-v1.json").standardizedFileURL
        let legacy = try PortableLibraryBackup.load(fixture)
        try verify(!legacy.sources.isEmpty && legacy.sources[0].displayName != nil)
    }

    static func checkWorkspaceMigration() async throws {
        let fixtures = try Fixtures()
        let files = FileManager.default
        let first = fixtures.databaseDirectory
        let second = fixtures.directory("Second workspace")
        let target = fixtures.directory("Migrated workspace")
        let installation = fixtures.directory("iPreview.app")
        let source = fixtures.directory("Media")
        let sourceFile = fixtures.directory("Media/album/sample.png")
        let foreign = fixtures.directory("Foreign")
        try fixtures.file("Media/album/sample.png")
        try fixtures.file("Foreign/sentinel.txt")
        for folder in [first, second, target, installation] {
            try files.createDirectory(at: folder, withIntermediateDirectories: false)
        }

        func open(_ folder: URL, mode: WorkspaceDirectory.Opening = .selected,
                  sources: [URL] = []) throws -> Catalog {
            try WorkspaceDirectory.open(folder, mode: mode, workspaceRoots: [first, second], sourceRoots: sources,
                                        installation: installation)
        }

        let workspaceA = try open(first)
        try withExtendedLifetime(workspaceA) {
            try expectError(WorkspaceDirectoryError.self) { try open(first, mode: .existing) }
        }
        let workspaceB = try open(second)
        try expectError(WorkspaceDirectoryError.self) { try open(source, sources: [source]) }
        try expectError(WorkspaceDirectoryError.self) { try open(installation) }
        try expectError(WorkspaceDirectoryError.self) { try open(foreign) }
        let foreignItems = try files.contentsOfDirectory(atPath: foreign.path)
        try verify(foreignItems == ["sentinel.txt"])

        for (catalog, folder, albumName) in [(workspaceA, first, "Only A"), (workspaceB, second, "Only B")] {
            let inspection = try SourceScanner.inspect(source, dataDirectory: folder)
            try await catalog.importSource(root: inspection.root, candidate: try required(inspection.candidates.first))
            let snapshot = try await catalog.snapshot()
            let album = try await catalog.createAlbum(named: albumName)
            try await catalog.append(mediaIDs: snapshot.media.map(\.id), to: album)
        }
        let before = try Data(contentsOf: sourceFile)
        let originalA = try await workspaceA.snapshot()
        let originalB = try await workspaceB.snapshot()
        try verify(originalA.albums.map(\.name) == ["Only A"])
        try verify(originalB.albums.map(\.name) == ["Only B"])
        for file in ["MP3 Originals/1-1/history.json", "Media Originals/1-1/history.json",
                     "Photo Originals/backup/original.jpg", WorkspaceDirectory.backupSettingsName] {
            try fixtures.file("Data/\(file)")
        }
        try fixtures.sql("PRAGMA journal_mode = WAL;")
        _ = try await workspaceA.createAlbum(named: "Committed to WAL")

        try await expectAsyncError(WorkspaceDirectoryError.self) {
            try await workspaceA.migrateWorkspace(to: foreign, workspaceRoots: [first, second],
                                                  sourceRoots: [source], installation: installation)
        }
        let migrated = try await workspaceA.migrateWorkspace(to: target, workspaceRoots: [first, second],
                                                             sourceRoots: [source], installation: installation)
        let copied = try await migrated.snapshot()
        let kept = try await workspaceA.snapshot()
        try verify(copied.albums == kept.albums)
        try verify(copied.albums.map(\.name) == ["Only A", "Committed to WAL"])
        try verify(copied.sources == kept.sources)
        try verify(copied.media == kept.media)
        let after = try Data(contentsOf: sourceFile)
        try verify(after == before)
        for file in ["MP3 Originals/1-1/history.json", "Media Originals/1-1/history.json",
                     "Photo Originals/backup/original.jpg", WorkspaceDirectory.backupSettingsName] {
            let original = try Data(contentsOf: first.appending(path: file))
            let duplicate = try Data(contentsOf: target.appending(path: file))
            try verify(duplicate == original)
        }
        try withExtendedLifetime(migrated) {
            try expectError(WorkspaceDirectoryError.self) { try open(target, mode: .existing) }
        }
    }

    static func checkPersistence() async throws {
        let fixtures = try Fixtures()
        let catalog = try Catalog(directory: fixtures.databaseDirectory)
        try fixtures.file("First/Album/10.png")
        try fixtures.file("First/Album/2.png")
        try fixtures.file("Second/01.MOV")

        for name in ["First", "Second"] {
            let inspection = try SourceScanner.inspect(fixtures.directory(name), dataDirectory: fixtures.databaseDirectory)
            try await catalog.importSource(root: inspection.root, candidate: try required(inspection.candidates.first))
        }

        let before = try await catalog.snapshot()
        try verify(before.media.map(\.name) == ["2.png", "10.png", "01.MOV"])
        let albumID = try await catalog.createAlbum(named: "混合精选")
        let memberIDs = [before.media[1].id, before.media[2].id]
        try await catalog.append(mediaIDs: memberIDs, to: albumID)
        try await catalog.append(mediaIDs: [memberIDs[0]], to: albumID)
        try await catalog.move(mediaID: memberIDs[0], in: albumID, by: 1)
        try await catalog.rename(albumID: albumID, to: "新名称")

        let reopened = try Catalog(directory: fixtures.databaseDirectory)
        let reopenedSnapshot = try await reopened.snapshot()
        try verify(reopenedSnapshot.albums.first?.name == "新名称")
        try verify(reopenedSnapshot.albums.first?.mediaIDs == Array(memberIDs.reversed()))

        let source = try required(reopenedSnapshot.sources.first)
        let offline = fixtures.directory("First-offline")
        try FileManager.default.moveItem(at: source.url, to: offline)
        try expectError(ScanError.self) { try SourceScanner.rescan(source) }
        try await reopened.markUnavailable(source: source)
        let unavailable = try await reopened.snapshot()
        try verify(unavailable.media.first?.isAvailable == false)
        try verify(unavailable.albums.first?.mediaIDs == Array(memberIDs.reversed()))

        try FileManager.default.moveItem(at: offline, to: source.url)
        try await reopened.update(source: source, entries: SourceScanner.rescan(source))
        let restored = try await reopened.snapshot()
        try verify(restored.media.allSatisfy(\.isAvailable))
        try verify(restored.media.map(\.id) == before.media.map(\.id))

        let replaced = try restored.media[1].readableURL()
        try FileManager.default.moveItem(at: replaced, to: fixtures.directory("Moved.png"))
        try FileManager.default.createSymbolicLink(at: replaced, withDestinationURL: fixtures.directory("Moved.png"))
        try expectError(FileError.self) { try restored.media[1].readableURL() }
        try await reopened.update(source: source, entries: SourceScanner.rescan(source))
        let missing = try await reopened.snapshot()
        try verify(missing.media[1].existsInSource == false)
        try verify(missing.albums.first?.mediaIDs == Array(memberIDs.reversed()))

        try await reopened.remove(mediaIDs: [memberIDs[0]], from: albumID)
        let removed = try await reopened.snapshot()
        try verify(removed.albums.first?.mediaIDs == [memberIDs[1]])
    }

    static func checkSourceMaintenance() async throws {
        let fixtures = try Fixtures()
        for path in ["Original/Album/keep.jpg", "Original/Album/missing.jpg", "Original/Album/.ignore.jpg",
                     "Original/Album/notes.txt", "Target/Album/keep.jpg", "Target/Album/new.jpg", "Other/file.jpg"] {
            try fixtures.file(path)
        }
        let catalog = try Catalog(directory: fixtures.databaseDirectory)
        let original = try SourceScanner.inspect(fixtures.directory("Original"), dataDirectory: fixtures.databaseDirectory)
        let candidate = try required(original.candidates.first)
        try verify(original.summary(for: candidate).ignoredCount == 2)
        try await catalog.importSource(root: original.root, candidate: candidate, displayName: "  测试来源  ")
        if original.root.path.hasPrefix("/var/") {
            let alias = URL(fileURLWithPath: "/private" + original.root.path, isDirectory: true)
            try await expectAsyncError(ScanError.self) {
                try await catalog.importSource(root: alias, candidate: candidate, displayName: "重复登记")
            }
        }
        let other = try SourceScanner.inspect(fixtures.directory("Other"), dataDirectory: fixtures.databaseDirectory)
        try await catalog.importSource(root: other.root, candidate: try required(other.candidates.first))
        let before = try await catalog.snapshot()
        let source = try required(before.sources.first { $0.name == "测试来源" })
        let sourceItems = before.media.filter { $0.source.id == source.id }
        let album = try await catalog.createAlbum(named: "保留顺序")
        let orderedIDs = Array(sourceItems.reversed().map(\.id))
        try await catalog.append(mediaIDs: orderedIDs, to: album)
        try await catalog.setFavorite(true, for: SourceAlbumKey(sourceID: source.id, relativePath: "Album"))

        let originalOffline = fixtures.directory("Original-offline")
        try FileManager.default.moveItem(at: source.url, to: originalOffline)
        try await catalog.markUnavailable(source: source)
        let offline = try await catalog.snapshot()
        let disconnected = try required(offline.sources.first { $0.id == source.id })
        try verify(!disconnected.isAvailable)
        try verify(offline.media.filter { $0.source.id == source.id }.allSatisfy { !$0.isAvailable })
        try await expectAsyncError(ScanError.self) { _ = try await catalog.previewReconnect(disconnected, to: other.root) }
        let plan = try await catalog.previewReconnect(disconnected, to: fixtures.directory("Target"))
        try verify(plan.matchingCount == 1 && plan.missingPaths == ["Album/missing.jpg"])
        _ = try await catalog.reconnect(plan)
        let reconnected = try await catalog.snapshot()
        let updated = try required(reconnected.sources.first { $0.id == source.id })
        try verify(updated.name == source.name && updated.path == plan.directory.path && updated.layout == source.layout)
        try verify(updated.isAvailable)
        try verify(reconnected.albums.first?.mediaIDs == orderedIDs)
        try verify(reconnected.media.first { $0.id == sourceItems.first?.id }?.isAvailable == true)
        try verify(reconnected.media.first { $0.name == "new.jpg" }?.isAvailable == true)
        let organization = try await catalog.sourceAlbumOrganization(for: SourceAlbumKey(sourceID: source.id, relativePath: "Album"))
        try verify(organization.favorite)
        let cleanup = try await catalog.previewCleanup(updated)
        try verify(cleanup.paths == ["Album/missing.jpg"] && cleanup.collectionReferences == 1)
        try fixtures.file("Target/Album/missing.jpg")
        try await expectAsyncError(SourceRenameError.self) { try await catalog.cleanMissing(cleanup) }
        try FileManager.default.moveItem(at: fixtures.directory("Target/Album/missing.jpg"), to: fixtures.directory("Moved.jpg"))
        try await catalog.cleanMissing(cleanup)
        let cleaned = try await catalog.snapshot()
        let keepID = try required(sourceItems.first).id
        try verify(cleaned.albums.first?.mediaIDs == [keepID])
        try verify(cleaned.media.filter { $0.source.id == updated.id }.map(\.name) == ["keep.jpg", "new.jpg"])
        try verify(FileManager.default.fileExists(atPath: originalOffline.appendingPathComponent("Album/missing.jpg").path))
    }

    static func checkPartialSourceScan() async throws {
        guard geteuid() != 0 else { return }
        let fixtures = try Fixtures()
        try fixtures.file("Source/Locked/keep.jpg")
        try fixtures.file("Source/Readable/missing.jpg")
        let inspection = try SourceScanner.inspect(fixtures.directory("Source"), dataDirectory: fixtures.databaseDirectory)
        let catalog = try Catalog(directory: fixtures.databaseDirectory)
        try await catalog.importSource(root: inspection.root, candidate: try required(inspection.candidates.first))
        let initial = try await catalog.snapshot()
        let source = try required(initial.sources.first)
        let lockedID = try required(initial.media.first { $0.name == "keep.jpg" }).id
        let album = try await catalog.createAlbum(named: "保留引用", mediaID: lockedID)
        let locked = source.url.appendingPathComponent("Locked")
        try verify(chmod(locked.path, 0) == 0)
        defer { _ = chmod(locked.path, S_IRWXU) }
        try FileManager.default.moveItem(at: source.url.appendingPathComponent("Readable/missing.jpg"),
                                         to: fixtures.directory("Missing.jpg"))
        try fixtures.file("Source/Readable/new.jpg")
        let scan = try SourceScanner.scan(source)
        try verify(scan.summary.issues.map(\.path) == ["Locked"])
        try await catalog.update(source: source, entries: scan.entries, issues: scan.summary.issues)
        let indexed = try await catalog.snapshot()
        try verify(indexed.media.first { $0.id == lockedID }?.existsInSource == true)
        try verify(indexed.media.first { $0.name == "missing.jpg" }?.existsInSource == false)
        try verify(indexed.media.first { $0.name == "new.jpg" }?.existsInSource == true)
        try verify(indexed.albums.first { $0.id == album }?.mediaIDs == [lockedID])
        try await expectAsyncError(ScanError.self) { try await catalog.previewCleanup(source) }
    }

    static func checkPartialVideoWorkScan() async throws {
        guard geteuid() != 0 else { return }
        let fixtures = try Fixtures()
        for path in ["Locked/main.mov", "Locked/Photos/keep.jpg", "Readable/main.mov", "Readable/Photos/old.jpg"] {
            try fixtures.file("Source/" + path)
        }
        let catalog = try Catalog(directory: fixtures.databaseDirectory)
        let inspection = try SourceScanner.inspect(fixtures.directory("Source"), dataDirectory: fixtures.databaseDirectory)
        try await catalog.importSource(root: inspection.root, candidate: try required(inspection.candidates.first))
        let before = try await catalog.snapshot()
        let source = try required(before.sources.first)
        let lockedWork = try required(before.videoWorks.first { $0.relativePath == "Locked" })
        let readableWork = try required(before.videoWorks.first { $0.relativePath == "Readable" })

        let lockedDirectory = source.url.appendingPathComponent("Locked/Photos")
        try verify(chmod(lockedDirectory.path, 0) == 0)
        defer { _ = chmod(lockedDirectory.path, S_IRWXU) }
        try FileManager.default.moveItem(at: source.url.appendingPathComponent("Readable/Photos/old.jpg"),
                                         to: fixtures.directory("Moved.jpg"))
        for path in ["Readable/Photos/updated.jpg", "New/main.mov", "New/Photos/new.jpg"] {
            try fixtures.file("Source/" + path)
        }
        let scan = try SourceScanner.scan(source)
        try verify(scan.summary.issues.map(\.path) == ["Locked/Photos"])
        try await catalog.update(source: source, entries: scan.entries, issues: scan.summary.issues)
        let after = try await catalog.snapshot()
        let actual = Dictionary(uniqueKeysWithValues: after.videoWorks.map { ($0.relativePath, $0) })
        try verify(actual["Locked"] == lockedWork)
        try verify(actual["Readable"]?.video.id == readableWork.video.id)
        try verify(actual["Readable"]?.photoSets.first?.photos.map(\.name) == ["updated.jpg"])
        try verify(actual["New"]?.photoSets.first?.photos.map(\.name) == ["new.jpg"])
    }

    static func checkCleanupAfterLastWorkPhoto() async throws {
        let fixtures = try Fixtures()
        for path in ["Source/main.mov", "Source/官方样张.jpg", "Source/Photos/last.jpg"] {
            try fixtures.file(path)
        }
        let catalog = try Catalog(directory: fixtures.databaseDirectory)
        let inspection = try SourceScanner.inspect(fixtures.directory("Source"), dataDirectory: fixtures.databaseDirectory)
        try await catalog.importSource(root: inspection.root, candidate: try required(inspection.candidates.first))
        let initial = try await catalog.snapshot()
        let work = try required(initial.videoWorks.first)
        let source = work.video.source
        let photo = try required(work.photoSets.first?.photos.first)
        let album = try await catalog.createAlbum(named: "作品选片")
        try await catalog.append(mediaIDs: [photo.id, work.video.id], to: album)
        try FileManager.default.moveItem(at: source.url.appendingPathComponent(photo.relativePath),
                                         to: fixtures.directory("Moved.jpg"))
        try fixtures.file("Source/new.mp3")

        // The cleanup is the first scan after the work loses its last photo.
        let cleanup = try await catalog.previewCleanup(source)
        try verify(cleanup.paths == [photo.relativePath] && cleanup.collectionReferences == 1)
        try await catalog.cleanMissing(cleanup)
        let cleaned = try await catalog.snapshot()
        let coverOnly = try required(cleaned.videoWorks.first)
        try verify(coverOnly.id == work.id && coverOnly.photoSets.isEmpty &&
                   coverOnly.tapeCoverCandidates.first?.id == work.photoSets.first?.cover?.id)
        try verify(cleaned.media.contains { $0.id == work.video.id && $0.isAvailable })
        try verify(cleaned.media.contains { $0.name == "new.mp3" && $0.isAvailable })
        try verify(!cleaned.media.contains { $0.id == photo.id })
        try verify(cleaned.albums.first?.mediaIDs == [work.video.id])
        let backup = try await catalog.portableBackup()
        let file = fixtures.directory("portable.json")
        try backup.encoded().write(to: file)
        _ = try PortableLibraryBackup.load(file)
    }

    static func checkOrderingAndBatchReferenceRemoval() async throws {
        let fixtures = try Fixtures()
        for path in ["First/01.png", "First/02.png", "Second/03.mov", "Second/04.png"] {
            try fixtures.file(path)
        }
        let catalog = try Catalog(directory: fixtures.databaseDirectory)
        for name in ["First", "Second"] {
            let inspection = try SourceScanner.inspect(fixtures.directory(name), dataDirectory: fixtures.databaseDirectory)
            try await catalog.importSource(root: inspection.root, candidate: try required(inspection.candidates.first))
        }

        let before = try await catalog.snapshot()
        let mediaIDs = before.media.map(\.id)
        let selectedIDs = [mediaIDs[0], mediaIDs[2]]
        let order = [mediaIDs[3], mediaIDs[0], mediaIDs[1], mediaIDs[2]]
        let albumID = try await catalog.createAlbum(named: "Batch")
        let otherAlbumID = try await catalog.createAlbum(named: "Shared")
        try await catalog.append(mediaIDs: order, to: albumID)
        try await catalog.append(mediaIDs: selectedIDs, to: otherAlbumID)

        let paths = try before.media.map { try $0.readableURL() }
        let bytes = try paths.map { try Data(contentsOf: $0) }
        let times = try paths.map { try $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }

        try await catalog.move(mediaID: mediaIDs[3], in: albumID, to: 2, expectedOrder: order)
        let reordered = try await catalog.snapshot()
        try verify(reordered.albums.first { $0.id == albumID }?.mediaIDs == [mediaIDs[0], mediaIDs[1], mediaIDs[3], mediaIDs[2]])
        let otherWindow = try Catalog(directory: fixtures.databaseDirectory)
        try await expectAsyncError(AlbumOrderError.self) {
            try await otherWindow.move(mediaID: mediaIDs[0], in: albumID, to: 0, expectedOrder: order)
        }

        try await catalog.remove(mediaIDs: selectedIDs, from: albumID)

        let reopened = try Catalog(directory: fixtures.databaseDirectory)
        let after = try await reopened.snapshot()
        try verify(after.albums.first { $0.id == albumID }?.mediaIDs == [mediaIDs[1], mediaIDs[3]])
        try verify(after.albums.first { $0.id == otherAlbumID }?.mediaIDs == selectedIDs)
        try verify(after.media == before.media)
        let afterBytes = try paths.map { try Data(contentsOf: $0) }
        let afterTimes = try paths.map { try $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }
        try verify(afterBytes == bytes && afterTimes == times)
    }

    static func checkSourceDeletion() async throws {
        let fixtures = try Fixtures()
        try fixtures.file("Removed/photo.png")
        try fixtures.file("Kept/one.png")
        try fixtures.file("Kept/two.png")
        let catalog = try Catalog(directory: fixtures.databaseDirectory)
        for name in ["Kept", "Removed"] {
            let inspection = try SourceScanner.inspect(fixtures.directory(name), dataDirectory: fixtures.databaseDirectory)
            try await catalog.importSource(root: inspection.root, candidate: try required(inspection.candidates.first))
        }
        let imported = try await catalog.snapshot()
        let removed = try required(imported.sources.first { $0.name == "Removed" })
        let item = try required(imported.media.first { $0.source.id == removed.id })
        let path = try item.readableURL()
        let contents = try Data(contentsOf: path)
        let kept = imported.media.filter { $0.source.id != removed.id }.map(\.id).reversed()
        let memberOrder = Array(kept.prefix(1)) + [item.id] + Array(kept.dropFirst())
        let collection = try await catalog.createAlbum(named: "Shared")
        try await catalog.append(mediaIDs: memberOrder, to: collection)
        let tag = try await catalog.addTag(named: "Shared Tag", to: SourceAlbumKey(sourceID: removed.id, relativePath: ""))
        try await catalog.markUnavailable(source: removed)

        let stale = try await catalog.snapshot()
        let otherWindow = try Catalog(directory: fixtures.databaseDirectory)
        _ = try await otherWindow.createAlbum(named: "Other")
        try await expectAsyncError(SourceDeletionChangedError.self) {
            try await catalog.deleteSource(removed.id, expectedDataVersion: stale.dataVersion)
        }
        let refreshed = try await catalog.snapshot()
        try verify(refreshed.sources.contains { $0.id == removed.id })
        try await catalog.deleteSource(removed.id, expectedDataVersion: refreshed.dataVersion)

        let after = try await otherWindow.snapshot()
        let remainingTagged = try await otherWindow.sourceAlbums(tagID: tag.id)
        try verify(after.sources.map(\.name) == ["Kept"] && after.media.count == 2)
        try verify(after.albums.first { $0.id == collection }?.mediaIDs == Array(kept))
        try verify(remainingTagged.isEmpty)
        let preserved = try Data(contentsOf: path)
        try verify(preserved == contents)

        let reopened = try Catalog(directory: fixtures.databaseDirectory)
        let inspection = try SourceScanner.inspect(fixtures.directory("Removed"), dataDirectory: fixtures.databaseDirectory)
        try await reopened.importSource(root: inspection.root, candidate: try required(inspection.candidates.first))
        let reimported = try await reopened.snapshot()
        let newSource = try required(reimported.sources.first { $0.name == removed.name })
        let newMedia = try required(reimported.media.first { $0.source.id == newSource.id })
        try verify(newSource.id > removed.id && newMedia.id > item.id && newMedia.relativePath == item.relativePath)
        try verify(reimported.albums.first { $0.id == collection }?.mediaIDs == Array(kept))
    }

    static func checkAlbumDeletion() async throws {
        let fixtures = try Fixtures()
        try fixtures.file("First/01.png")
        try fixtures.file("Second/02.mov")
        let catalog = try Catalog(directory: fixtures.databaseDirectory)
        for name in ["First", "Second"] {
            let inspection = try SourceScanner.inspect(fixtures.directory(name), dataDirectory: fixtures.databaseDirectory)
            try await catalog.importSource(root: inspection.root, candidate: try required(inspection.candidates.first))
        }

        let imported = try await catalog.snapshot()
        let paths = try imported.media.map { try $0.readableURL() }
        let bytes = try paths.map { try Data(contentsOf: $0) }
        let times = try paths.map { try $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }
        let memberIDs = imported.media.map(\.id)
        let retained = try await catalog.createAlbum(named: "Retained")
        let deleted = try await catalog.createAlbum(named: "Shared")
        try await catalog.append(mediaIDs: Array(memberIDs.reversed()), to: retained)
        try await catalog.append(mediaIDs: memberIDs, to: deleted)
        try await catalog.markUnavailable(source: imported.sources[0])

        try fixtures.sql("""
            CREATE TRIGGER reject_member_delete BEFORE DELETE ON album_media
            BEGIN SELECT RAISE(ABORT, 'test member delete failure'); END;
            """)
        let beforeFailure = try await catalog.snapshot()
        do {
            try await catalog.delete(albumID: deleted, expectedDataVersion: beforeFailure.dataVersion)
            throw CheckFailure(location: "album deletion must report cascade failure")
        } catch {
            try verify(error.localizedDescription.contains("test member delete failure"))
        }
        let failed = try await catalog.snapshot()
        try verify(failed.albums == beforeFailure.albums)
        try fixtures.sql("DROP TRIGGER reject_member_delete")

        let original = try await catalog.snapshot()
        let otherWindow = try Catalog(directory: fixtures.databaseDirectory)
        let otherSnapshot = try await otherWindow.snapshot()
        try await otherWindow.delete(albumID: deleted, expectedDataVersion: otherSnapshot.dataVersion)
        let recreated = try await otherWindow.createAlbum(named: "Shared")
        try verify(recreated == deleted)
        try await expectAsyncError(AlbumDeletionError.self) {
            try await catalog.delete(albumID: deleted, expectedDataVersion: original.dataVersion)
        }
        let after = try await catalog.snapshot()
        try verify(after.albums.first { $0.id == recreated }?.mediaIDs == [])
        try verify(after.albums.first { $0.id == retained }?.mediaIDs == Array(memberIDs.reversed()))
        try verify(after.media == original.media)
        try await catalog.delete(albumID: recreated, expectedDataVersion: after.dataVersion)
        let reopened = try await otherWindow.snapshot()
        try verify(reopened.albums.map(\.id) == [retained])
        let afterBytes = try paths.map { try Data(contentsOf: $0) }
        let afterTimes = try paths.map { try $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }
        try verify(afterBytes == bytes && afterTimes == times)
    }

    static func checkSourceOperationUndo() async throws {
        let fixtures = try Fixtures()
        let selected = fixtures.directory("Undo")
        try FileManager.default.createDirectory(at: selected, withIntermediateDirectories: true)
        let physical = try required(realpath(selected.path, nil))
        defer { free(physical) }
        let root = URL(fileURLWithPath: String(cString: physical), isDirectory: true)
        // Two structurally valid MPEG-1 Layer III frame headers for the metadata reader.
        let frame = Data([0xff, 0xfb, 0x90, 0x64]) + Data(repeating: 0, count: 413)
        let original = frame + frame
        let initialURL = root.appendingPathComponent("initial.mp3")
        try original.write(to: initialURL)
        let dataDirectory = root.deletingLastPathComponent().appendingPathComponent("Catalog", isDirectory: true)
        let catalog = try Catalog(directory: dataDirectory)
        let inspection = try SourceScanner.inspect(root, dataDirectory: dataDirectory)
        try await catalog.importSource(root: root, candidate: try required(inspection.candidates.first))
        let seed = try await catalog.snapshot()
        let media = try required(seed.media.first)
        let album = try await catalog.createAlbum(named: "原身份", mediaID: media.id)
        _ = try await catalog.renameSourceItem(sourceID: media.source.id, path: media.relativePath, mediaID: media.id, to: "edited")
        try await catalog.rename(albumID: album, to: "合集新名称")
        let renamed = try await catalog.snapshot()
        let current = try required(renamed.media.first)
        let first = try await catalog.editMp3Metadata(current)
        _ = try await catalog.saveMp3Metadata(first, title: "First", artist: "One")
        let second = try await catalog.editMp3Metadata(current)
        _ = try await catalog.saveMp3Metadata(second, title: "Second", artist: "Two")

        let url = try current.readableURL()
        let held = fixtures.directory("Held.mp3")
        try FileManager.default.moveItem(at: url, to: held)
        try FileManager.default.copyItem(at: held, to: url)
        try await expectAsyncError(SourceUndoError.self) { try await catalog.undoSourceOperation() }
        try FileManager.default.moveItem(at: url, to: fixtures.directory("Replacement.mp3"))
        try FileManager.default.moveItem(at: held, to: url)
        _ = try await catalog.undoSourceOperation()
        let firstAgain = try await catalog.editMp3Metadata(current)
        try verify(firstAgain.title == "First" && firstAgain.artist == "One")
        _ = try await catalog.undoSourceOperation()
        let cleared = try await catalog.editMp3Metadata(current)
        try verify(cleared.title.isEmpty && cleared.artist.isEmpty)
        _ = try await catalog.undoSourceOperation()
        let originalAlbum = try await catalog.snapshot()
        try verify(originalAlbum.albums.first?.name == "原身份" && originalAlbum.media.first?.name == "edited.mp3")
        _ = try await catalog.undoSourceOperation()
        let restored = try await catalog.snapshot()
        try verify(restored.media.first?.id == media.id && restored.media.first?.name == "initial.mp3")
        try verify(restored.albums.first { $0.id == album }?.mediaIDs == [media.id])
        let restoredBytes = try Data(contentsOf: initialURL)
        try verify(restoredBytes == original)
        _ = try await catalog.replayHistory(.redo)
        let renamedAgain = try await catalog.snapshot()
        try verify(renamedAgain.albums.first?.name == "原身份" && renamedAgain.media.first?.name == "edited.mp3")
        _ = try await catalog.replayHistory(.redo)
        let albumAgain = try await catalog.snapshot()
        try verify(albumAgain.albums.first?.name == "合集新名称")
        _ = try await catalog.replayHistory(.redo)
        let firstRedone = try await catalog.editMp3Metadata(current)
        try verify(firstRedone.title == "First" && firstRedone.artist == "One")
        _ = try await catalog.replayHistory(.redo)
        let secondRedone = try await catalog.editMp3Metadata(current)
        let finished = try await catalog.replayHistory(.redo)
        try verify(secondRedone.title == "Second" && secondRedone.artist == "Two" && finished.result == nil)
    }

    static func checkAlbumOperationHistory() async throws {
        let fixtures = try Fixtures()
        for path in ["Source/1.png", "Source/2.png", "Source/3.png", "Source/4.png"] { try fixtures.file(path) }
        let directory = fixtures.databaseDirectory
        let catalog = try Catalog(directory: directory)
        let inspection = try SourceScanner.inspect(fixtures.directory("Source"), dataDirectory: directory)
        try await catalog.importSource(root: inspection.root, candidate: try required(inspection.candidates.first))
        let sources = try await catalog.snapshot()
        let ids = sources.media.map(\.id)
        let other = try await catalog.createAlbum(named: "Shared", mediaID: ids[1])
        let album = try await catalog.createAlbum(named: "Collection")
        try await catalog.append(mediaIDs: ids, to: album)
        let before = try await catalog.snapshot()

        try await catalog.remove(mediaIDs: [ids[1]], from: album)
        let removed = try await catalog.snapshot()
        _ = try await catalog.replayHistory(.undo)
        let undone = try await catalog.snapshot()
        try verify(undone.albums == before.albums)
        try await catalog.append(mediaIDs: [ids[0]], to: album)
        try await catalog.move(mediaID: ids[0], in: album, by: -1)
        try await expectAsyncError(AlbumOrderError.self) {
            try await catalog.move(mediaID: ids[0], in: album, to: 1, expectedOrder: [])
        }
        _ = try await catalog.replayHistory(.redo)
        let redone = try await catalog.snapshot()
        try verify(redone.albums == removed.albums)
        _ = try await catalog.replayHistory(.undo)

        try await catalog.remove(mediaIDs: [ids[0], ids[2]], from: album)
        let clearedRedo = await catalog.canRedoSourceOperation
        try verify(!clearedRedo)
        _ = try await catalog.replayHistory(.undo)
        let checkpoint = await catalog.suspendHistory()
        let separate = try Catalog(directory: fixtures.directory("Separate"))
        _ = try await separate.createAlbum(named: "Different")
        let independent = try await separate.replayHistory(.redo)
        try verify(independent.result == nil)

        let reopened = try Catalog(directory: directory)
        await reopened.resumeHistory(checkpoint)
        _ = try await reopened.replayHistory(.redo)
        let batch = try await reopened.snapshot()
        try verify(batch.albums.first { $0.id == album }?.mediaIDs == [ids[1], ids[3]])
        _ = try await reopened.replayHistory(.undo)
        try await reopened.move(mediaID: ids[0], in: album, to: 3, expectedOrder: ids)
        let moved = try await reopened.snapshot()
        _ = try await reopened.replayHistory(.undo)
        let orderRestored = try await reopened.snapshot()
        try verify(orderRestored.albums == before.albums)
        _ = try await reopened.replayHistory(.redo)
        let orderRedone = try await reopened.snapshot()
        try verify(orderRedone.albums == moved.albums && orderRedone.media == before.media)

        try await reopened.delete(albumID: album, expectedDataVersion: orderRedone.dataVersion)
        let deleted = try await reopened.snapshot()
        try verify(deleted.albums.map(\.id) == [other])
        _ = try await reopened.replayHistory(.undo)
        let recovered = try await reopened.snapshot()
        try verify(recovered.albums == moved.albums)
        _ = try await reopened.replayHistory(.redo)
        let afterDeletion = try await reopened.snapshot()
        try verify(afterDeletion.albums == deleted.albums)

        let new = try await reopened.createAlbum(named: "Repeated name", mediaID: ids[2])
        _ = try await reopened.replayHistory(.undo)
        let creationUndone = try await reopened.snapshot()
        try verify(creationUndone.albums == deleted.albums)
        _ = try await reopened.replayHistory(.redo)
        let created = try await reopened.snapshot()
        try verify(created.albums.first { $0.id == new }?.mediaIDs == [ids[2]])
        try await reopened.remove(mediaIDs: [ids[2]], from: new)
        let external = try await catalog.snapshot()
        try await catalog.delete(albumID: new, expectedDataVersion: external.dataVersion)
        let recreated = try await catalog.createAlbum(named: "Repeated name")
        try verify(recreated == new)
        try await expectAsyncError(SourceUndoError.self) { _ = try await reopened.replayHistory(.undo) }
        let protected = try await reopened.snapshot()
        try verify(protected.albums.first { $0.id == recreated }?.mediaIDs == [])
    }

    static func checkAlbumHistoryAcrossWALClosure() async throws {
        let fixtures = try Fixtures()
        let directory = fixtures.databaseDirectory
        let file = Catalog.catalogFile(in: directory)
        let wal = file.path + "-wal"
        let manager = FileManager.default
        let second = fixtures.directory("Second")
        let installation = fixtures.directory("iPreview.app")
        func open(_ folder: URL) throws -> Catalog {
            try WorkspaceDirectory.open(folder, mode: .isolated, workspaceRoots: [directory, second],
                                        sourceRoots: [], installation: installation)
        }
        func verifyClosed() throws {
            let held = try WorkspaceLock.isHeld(in: directory)
            try verify(!held)
            if manager.fileExists(atPath: wal) {
                let attributes = try manager.attributesOfItem(atPath: wal)
                try verify(attributes[.size] as? UInt64 == 0)
            }
        }
        func suspend() async throws -> SuspendedWorkspaceHistory {
            let catalog = try open(directory)
            try fixtures.sql("PRAGMA journal_mode = WAL")
            let first = try await catalog.createAlbum(named: "First")
            try await catalog.rename(albumID: first, to: "Renamed")
            _ = try await catalog.createAlbum(named: "Second")
            _ = try await catalog.replayHistory(.undo)
            let walAttributes = try manager.attributesOfItem(atPath: wal)
            try verify((walAttributes[.size] as? UInt64 ?? 0) > 0)
            return await catalog.suspendHistory()
        }
        func verifyReplay(_ history: SuspendedWorkspaceHistory) async throws {
            let reopened = try open(directory)
            await reopened.resumeHistory(history)
            let before = try await reopened.snapshot()
            try verify(before.albums.map(\.name) == ["Renamed"])
            _ = try await reopened.replayHistory(.redo)
            let redone = try await reopened.snapshot()
            try verify(redone.albums.map(\.name) == ["Renamed", "Second"])
            for expected in [["Renamed"], ["First"], []] {
                _ = try await reopened.replayHistory(.undo)
                let undone = try await reopened.snapshot()
                try verify(undone.albums.map(\.name) == expected)
            }
        }
        func verifyStale(_ history: SuspendedWorkspaceHistory, names: [String]) async throws {
            let reopened = try open(directory)
            await reopened.resumeHistory(history)
            try await expectAsyncError(SourceUndoError.self) { try await reopened.replayHistory(.undo) }
            try await expectAsyncError(SourceUndoError.self) { try await reopened.replayHistory(.redo) }
            let protected = try await reopened.snapshot()
            try verify(protected.albums.map(\.name) == names)
        }

        let unchanged = try await suspend()
        try verifyClosed()
        let separate = try open(second)
        _ = try await separate.createAlbum(named: "Other workspace")
        try await verifyReplay(unchanged)

        let replaced = try await suspend()
        try verifyClosed()
        let duplicate = fixtures.directory("duplicate.sqlite3")
        try manager.copyItem(at: file, to: duplicate)
        try manager.moveItem(at: file, to: fixtures.directory("original.sqlite3"))
        try manager.moveItem(at: duplicate, to: file)
        try await verifyStale(replaced, names: ["Renamed"])

        try fixtures.sql("DELETE FROM albums")
        let modified = try await suspend()
        try verifyClosed()
        try fixtures.sql("INSERT INTO albums (name) VALUES ('External')")
        try await verifyStale(modified, names: ["Renamed", "External"])
    }

    static func checkReclaimingRenameDestination() async throws {
        let fixtures = try Fixtures()
        for name in ["1.mp3", "1.mp4", "2.mp3", "protected.mp3", "recovery.mp3"] {
            try fixtures.file("Source/" + name)
        }
        let root = fixtures.directory("Source")
        let inspected = try SourceScanner.inspect(root, dataDirectory: fixtures.databaseDirectory)
        let catalog = try Catalog(directory: fixtures.databaseDirectory)
        try await catalog.importSource(root: inspected.root, candidate: try required(inspected.candidates.first))
        let before = try await catalog.snapshot()
        let track = try required(before.media.first { $0.name == "2.mp3" })
        let stale = try required(before.media.first { $0.name == "1.mp3" })
        let protected = try required(before.media.first { $0.name == "protected.mp3" })
        let recovery = try required(before.media.first { $0.name == "recovery.mp3" })
        let collection = try await catalog.createAlbum(named: "保持引用")
        try await catalog.append(mediaIDs: [protected.id, track.id], to: collection)
        for item in [stale, protected, recovery] {
            try FileManager.default.moveItem(at: root.appendingPathComponent(item.name),
                                             to: fixtures.directory(item.name))
        }
        try await catalog.update(source: track.source, entries: SourceScanner.rescan(track.source))

        let occupied = root.appendingPathComponent("1.mp3")
        let unrelated = Data("different on-disk file".utf8)
        try unrelated.write(to: occupied)
        do {
            _ = try await catalog.renameSourceItem(sourceID: track.source.id, path: track.relativePath, mediaID: track.id, to: "1")
            throw CheckFailure(location: "disk collision should be rejected before inspecting the index")
        } catch SourceRenameError.diskCollision {}
        let diskBytes = try Data(contentsOf: occupied)
        try verify(diskBytes == unrelated)
        try FileManager.default.moveItem(at: occupied, to: fixtures.directory("collision.mp3"))
        do {
            _ = try await catalog.renameSourceItem(sourceID: track.source.id, path: track.relativePath, mediaID: track.id, to: "protected")
            throw CheckFailure(location: "referenced missing destination must stay reserved")
        } catch SourceRenameError.indexedCollision {}

        try fixtures.sql("""
            CREATE TRIGGER reject_reuse BEFORE UPDATE OF relative_path ON media
            BEGIN SELECT RAISE(ABORT, 'reject destination reuse'); END;
            """)
        do {
            _ = try await catalog.renameSourceItem(sourceID: track.source.id, path: track.relativePath, mediaID: track.id, to: "1")
            throw CheckFailure(location: "failed index update should restore both rows")
        } catch {
            try verify(error.localizedDescription.contains("reject destination reuse"))
        }
        let rolledBack = try await catalog.snapshot()
        try verify(rolledBack.media.contains { $0.id == stale.id && !$0.isAvailable })
        try verify(FileManager.default.fileExists(atPath: root.appendingPathComponent("2.mp3").path))
        try verify(!FileManager.default.fileExists(atPath: occupied.path))
        try fixtures.sql("DROP TRIGGER reject_reuse")

        let renamed = try await catalog.renameSourceItem(sourceID: track.source.id, path: track.relativePath, mediaID: track.id, to: "1")
        try verify(renamed == "1.mp3")
        let after = try await catalog.snapshot()
        try verify(after.media.contains { $0.id == track.id && $0.name == "1.mp3" && $0.isAvailable })
        try verify(!after.media.contains { $0.id == stale.id })
        try verify(after.media.contains { $0.name == "1.mp4" && $0.isAvailable })
        try verify(after.media.contains { $0.id == protected.id && !$0.isAvailable })
        try verify(after.albums.first { $0.id == collection }?.mediaIDs == [protected.id, track.id])

        let identity = try renameFixtureIdentity(occupied)
        try fixtures.sql("INSERT INTO pending_rename VALUES (1, \(track.source.id), '1.mp3', 'recovery.mp3', 0, '\(identity)')")
        try FileManager.default.moveItem(at: occupied, to: root.appendingPathComponent("recovery.mp3"))
        let reopened = try Catalog(directory: fixtures.databaseDirectory)
        try verify(reopened.renameRecoveryNotice == nil)
        let recovered = try await reopened.snapshot()
        try verify(recovered.media.contains { $0.id == track.id && $0.name == "recovery.mp3" && $0.isAvailable })
        try verify(!recovered.media.contains { $0.id == recovery.id })
        try verify(recovered.albums.first { $0.id == collection }?.mediaIDs == [protected.id, track.id])
    }

    static func checkSourceRename() async throws {
        let fixtures = try Fixtures()
        try fixtures.file("Source/Artist/Album/Original.PNG")
        try fixtures.file("Source/Artist/Album/Offline.png")
        try fixtures.file("Source/Artist/Album2/Other.png")
        try fixtures.file("Source/Second Creator/Album/Second.png")
        let root = fixtures.directory("Source")
        let inspection = try SourceScanner.inspect(root, dataDirectory: fixtures.databaseDirectory)
        let initial = try Catalog(directory: fixtures.databaseDirectory)
        try await initial.importSource(root: inspection.root, candidate: try required(inspection.candidates.first))
        let before = try await initial.snapshot()
        let source = try required(before.sources.first)
        let original = try required(before.media.first { $0.name == "Original.PNG" })
        let offline = try required(before.media.first { $0.name == "Offline.png" })
        let other = try required(before.media.first { $0.name == "Other.png" })
        let secondCreatorItem = try required(before.media.first { $0.name == "Second.png" })
        let favourite = try await initial.createAlbum(named: "Pinned", mediaID: original.id)

        // Reopen a populated version 1 database and retain all IDs and virtual references.
        try fixtures.sql("""
            DROP TRIGGER remember_source_id;
            DROP TRIGGER remember_media_id;
            DROP TABLE catalog_identity_sequence;
            DROP TABLE video_work_images;
            DROP TABLE video_works;
            DROP TABLE source_album_cover_media;
            DROP TABLE source_album_tags;
            DROP TABLE tags;
            DROP TABLE source_album_organization;
            DROP TABLE pending_rename;
            ALTER TABLE sources DROP COLUMN display_name;
            PRAGMA user_version = 1;
            """)
        let catalog = try Catalog(directory: fixtures.databaseDirectory)
        let migrated = try await catalog.snapshot()
        try verify(migrated.media.map(\.id) == before.media.map(\.id))
        try verify(migrated.albums.first { $0.id == favourite }?.mediaIDs == [original.id])
        try fixtures.sql("""
            INSERT INTO source_album_organization (id, source_id, album_path, favorite, rating_half)
                VALUES (101, \(source.id), 'Artist/Album', 1, 0),
                       (102, \(source.id), 'Artist/Album2', 0, NULL),
                       (103, \(source.id), 'Second Creator/Album', 0, 7);
            INSERT INTO tags (id, name, normalized_name) VALUES (104, 'Travel', 'travel');
            INSERT INTO source_album_tags VALUES (101, 104);
            INSERT INTO source_album_cover_media VALUES (101, \(original.id), 0), (101, \(offline.id), 1);
            """)

        let originalURL = try original.readableURL()
        let bytes = try Data(contentsOf: originalURL)
        let originalModificationDate = try originalURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        try FileManager.default.moveItem(at: try offline.readableURL(), to: fixtures.directory("Unavailable.png"))
        try await catalog.update(source: source, entries: SourceScanner.rescan(source))
        try fixtures.file("Source/Artist/Album/Occupied.PNG")
        try await expectAsyncError(SourceRenameError.self) {
            try await catalog.renameSourceItem(sourceID: source.id, path: original.relativePath, mediaID: original.id, to: "Occupied")
        }
        // The unavailable row also reserves this basename regardless of extension case.
        try await expectAsyncError(SourceRenameError.self) {
            try await catalog.renameSourceItem(sourceID: source.id, path: original.relativePath, mediaID: original.id, to: "offline")
        }
        for target in ["", ".hidden", "../escape", "nested/name", "bad:name", "bad\\name", " NUL\0"] {
            try await expectAsyncError(SourceRenameError.self) {
                try await catalog.renameSourceItem(sourceID: source.id, path: original.relativePath, mediaID: original.id, to: target)
            }
        }

        // A failed SQLite write after moving must restore the original name and allow retry.
        try fixtures.sql("""
            CREATE TRIGGER reject_rename BEFORE UPDATE OF relative_path ON media
            BEGIN SELECT RAISE(ABORT, 'test index failure'); END;
            """)
        do {
            _ = try await catalog.renameSourceItem(sourceID: source.id, path: original.relativePath,
                                                   mediaID: original.id, to: "Rollback")
            throw CheckFailure(location: "rename must report index failure")
        } catch {
            try verify(error.localizedDescription.contains("test index failure"))
        }
        try verify(FileManager.default.fileExists(atPath: originalURL.path))
        try verify(!FileManager.default.fileExists(atPath: root.appendingPathComponent("Artist/Album/Rollback.PNG").path))
        try fixtures.sql("DROP TRIGGER reject_rename")

        let staleVersion = try await catalog.scanVersion(for: source.id)
        let staleScan = try SourceScanner.rescan(source)
        let separate = try Catalog(directory: fixtures.databaseDirectory)
        let caseOnly = try await separate.renameSourceItem(sourceID: source.id, path: original.relativePath,
                                                          mediaID: original.id, to: "original")
        try await expectAsyncError(SourceRenameError.self) {
            try await catalog.update(source: source, entries: staleScan, expectedVersion: staleVersion)
        }
        try await expectAsyncError(SourceRenameError.self) {
            let staleCandidate = try required(inspection.candidates.first)
            try await catalog.importSource(root: inspection.root, candidate: staleCandidate, expectedVersion: staleVersion)
        }
        let composed = try await catalog.renameSourceItem(sourceID: source.id, path: caseOnly,
                                                         mediaID: original.id, to: "Café")
        let composedSnapshot = try await catalog.snapshot()
        let decomposedName = "Café".decomposedStringWithCanonicalMapping
        let decomposed = try await catalog.renameSourceItem(sourceID: source.id, path: composed,
                                                           mediaID: original.id, to: decomposedName)
        let decomposedSnapshot = try await catalog.snapshot()
        let renamed = try required(decomposedSnapshot.media.first { $0.id == original.id })
        try verify(composedSnapshot.dataVersion == decomposedSnapshot.dataVersion)
        try verify(composedSnapshot.media != decomposedSnapshot.media)
        try verify(renamed.relativePath.utf8.elementsEqual(decomposed.utf8))
        _ = try await catalog.prepareMediaTrash(renamed)
        let spellings = try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("Artist/Album").path)
        try verify(spellings.contains { $0.utf8.elementsEqual((decomposedName + ".PNG").utf8) })
        let changedURL = root.appendingPathComponent(decomposed)
        let changedBytes = try Data(contentsOf: changedURL)
        let changedDate = try changedURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        try verify(changedBytes == bytes && changedDate == originalModificationDate)

        // Album and Album2 are distinct path components even though one name begins with the other.
        let nested = try SourceScanner.inspect(root.appendingPathComponent("Artist/Album2"), dataDirectory: fixtures.databaseDirectory)
        try await catalog.importSource(root: nested.root, candidate: try required(nested.candidates.first))
        let albumPath = try await catalog.renameSourceItem(sourceID: source.id, path: "Artist/Album",
                                                         mediaID: nil, to: "Renamed Album")
        try verify(albumPath == "Artist/Renamed Album")
        let creatorPath = try await catalog.renameSourceItem(sourceID: source.id, path: "Second Creator",
                                                           mediaID: nil, to: "New Creator")
        let after = try await catalog.snapshot()
        try verify(after.media.first { $0.id == original.id }?.relativePath == albumPath + "/" + decomposedName + ".PNG")
        try verify(after.media.first { $0.id == offline.id }?.relativePath == albumPath + "/Offline.png")
        try verify(after.media.first { $0.id == offline.id }?.isAvailable == false)
        try verify(after.media.first { $0.id == other.id }?.relativePath == "Artist/Album2/Other.png")
        try verify(after.media.first { $0.id == secondCreatorItem.id }?.relativePath == creatorPath + "/Album/Second.png")
        try verify(after.albums.first { $0.id == favourite }?.mediaIDs == [original.id])
        let organizationRows = try fixtures.scalar("""
            SELECT COUNT(*) FROM source_album_organization WHERE
                (id = 101 AND album_path = 'Artist/Renamed Album' AND favorite = 1 AND rating_half = 0)
                OR (id = 102 AND album_path = 'Artist/Album2' AND rating_half IS NULL)
                OR (id = 103 AND album_path = 'New Creator/Album' AND rating_half = 7);
            """)
        let tagCount = try fixtures.scalar("SELECT COUNT(*) FROM source_album_tags WHERE source_album_id = 101 AND tag_id = 104")
        let coverCount = try fixtures.scalar("""
            SELECT COUNT(*) FROM source_album_cover_media WHERE source_album_id = 101 AND
                ((position = 0 AND media_id = \(original.id)) OR (position = 1 AND media_id = \(offline.id)));
            """)
        try verify(organizationRows == 3 && tagCount == 1 && coverCount == 2)

        try await expectAsyncError(SourceRenameError.self) {
            try await catalog.renameSourceItem(sourceID: source.id, path: "Artist", mediaID: nil, to: "Blocked")
        }
        let movedFolder = fixtures.directory("Redirected")
        let renamedFolder = root.appendingPathComponent(albumPath)
        try FileManager.default.moveItem(at: renamedFolder, to: movedFolder)
        try FileManager.default.createSymbolicLink(at: renamedFolder, withDestinationURL: movedFolder)
        try await expectAsyncError(SourceRenameError.self) {
            try await catalog.renameSourceItem(sourceID: source.id, path: albumPath + "/" + decomposedName + ".PNG",
                                               mediaID: original.id, to: "Blocked")
        }
        try verify(FileManager.default.fileExists(atPath: movedFolder.appendingPathComponent(decomposedName + ".PNG").path))
        try verify(!FileManager.default.fileExists(atPath: movedFolder.appendingPathComponent("Blocked.PNG").path))
    }

    static func checkReservedDirectoryName() async throws {
        let fixtures = try Fixtures()
        try fixtures.file("Source/Future.PNG/Archived.jpg")
        try fixtures.file("Source/Direct.PNG")
        let root = fixtures.directory("Source")
        let catalog = try Catalog(directory: fixtures.databaseDirectory)
        let withAlbum = try SourceScanner.inspect(root, dataDirectory: fixtures.databaseDirectory)
        try await catalog.importSource(root: withAlbum.root, candidate: try required(withAlbum.candidates.first))
        try FileManager.default.moveItem(at: root.appendingPathComponent("Future.PNG"), to: fixtures.directory("Outside"))
        let flat = try SourceScanner.inspect(root, dataDirectory: fixtures.databaseDirectory)
        try await catalog.importSource(root: flat.root, candidate: try required(flat.candidates.first))
        let snapshot = try await catalog.snapshot()
        let media = try required(snapshot.media.first { $0.relativePath == "Direct.PNG" })
        try await expectAsyncError(SourceRenameError.self) {
            try await catalog.renameSourceItem(sourceID: media.source.id, path: media.relativePath,
                                               mediaID: media.id, to: "Future")
        }
        try verify(FileManager.default.fileExists(atPath: root.appendingPathComponent("Direct.PNG").path))
    }

    static func checkStaleFolderAnchor() async throws {
        let fixtures = try Fixtures()
        try fixtures.file("Source/Album/Original.PNG")
        let root = fixtures.directory("Source")
        let firstWindow = try Catalog(directory: fixtures.databaseDirectory)
        let inspection = try SourceScanner.inspect(root, dataDirectory: fixtures.databaseDirectory)
        try await firstWindow.importSource(root: inspection.root, candidate: try required(inspection.candidates.first))
        let initial = try await firstWindow.snapshot()
        let original = try required(initial.media.first)

        let secondWindow = try Catalog(directory: fixtures.databaseDirectory)
        _ = try await secondWindow.renameSourceItem(sourceID: original.source.id, path: "Album", mediaID: nil, to: "Moved")
        try fixtures.file("Source/Album/Replacement.PNG")
        try await secondWindow.update(source: original.source, entries: SourceScanner.rescan(original.source))
        try await expectAsyncError(SourceRenameError.self) {
            try await firstWindow.renameSourceItem(sourceID: original.source.id, path: "Album", mediaID: nil, to: "Wrong",
                                                   expectedFolderMemberID: original.id)
        }
        try verify(FileManager.default.fileExists(atPath: root.appendingPathComponent("Album/Replacement.PNG").path))
        try verify(!FileManager.default.fileExists(atPath: root.appendingPathComponent("Wrong").path))
    }

    static func checkRenameRecovery() async throws {
        let fixtures = try Fixtures()
        try fixtures.file("Source/Before.PNG")
        let inspection = try SourceScanner.inspect(fixtures.directory("Source"), dataDirectory: fixtures.databaseDirectory)
        let first = try Catalog(directory: fixtures.databaseDirectory)
        try await first.importSource(root: inspection.root, candidate: try required(inspection.candidates.first))
        let before = try await first.snapshot()
        let item = try required(before.media.first)
        let original = try item.readableURL()
        let identity = try renameFixtureIdentity(original)
        let moved = inspection.root.appendingPathComponent("After.PNG")

        try fixtures.sql("""
            INSERT INTO pending_rename VALUES (1, \(item.source.id), 'Before.PNG', 'After.PNG', 0, '\(identity)');
            """)
        let unchanged = try Catalog(directory: fixtures.databaseDirectory)
        try verify(unchanged.renameRecoveryNotice == nil)
        let unchangedSnapshot = try await unchanged.snapshot()
        try verify(unchangedSnapshot.media.first?.name == "Before.PNG")

        try fixtures.sql("""
            INSERT INTO pending_rename VALUES (1, \(item.source.id), 'Before.PNG', 'After.PNG', 0, '\(identity)');
            """)
        try FileManager.default.moveItem(at: original, to: moved)
        let recovered = try Catalog(directory: fixtures.databaseDirectory)
        try verify(recovered.renameRecoveryNotice == nil)
        let recoveredSnapshot = try await recovered.snapshot()
        try verify(recoveredSnapshot.media.first?.name == "After.PNG" && recoveredSnapshot.media.first?.id == item.id)

        try fixtures.sql("""
            INSERT INTO pending_rename VALUES (1, \(item.source.id), 'After.PNG', 'Unknown.PNG', 0, '\(identity)');
            """)
        try FileManager.default.moveItem(at: moved, to: inspection.root.appendingPathComponent("Third.PNG"))
        let uncertain = try Catalog(directory: fixtures.databaseDirectory)
        let notice = try required(uncertain.renameRecoveryNotice)
        try verify(notice.contains(inspection.root.path) && notice.contains("After.PNG") && notice.contains("Unknown.PNG"))
        try await expectAsyncError(SourceRenameError.self) {
            try await uncertain.update(source: item.source, entries: SourceScanner.rescan(item.source))
        }
        let uncertainSnapshot = try await uncertain.snapshot()
        try verify(uncertainSnapshot.media.first?.name == "After.PNG" && uncertainSnapshot.media.first?.id == item.id)
        try verify(FileManager.default.fileExists(atPath: inspection.root.appendingPathComponent("Third.PNG").path))
    }

    static func checkSearch() async throws {
        let fixtures = try Fixtures()
        try fixtures.file("Library/北京/旅行.PNG")
        try fixtures.file("Library/Summer Library/2.png")
        try fixtures.file("Library/Summer Library/10.png")
        try fixtures.file("Elsewhere/2.png")
        try fixtures.file("Elsewhere/Frame.v2.jpg")
        try fixtures.file("Teams/远山/湖光/湖光.png")
        try fixtures.file("Teams/海岛/湖光/海岸.png")
        let catalog = try Catalog(directory: fixtures.databaseDirectory)
        let inspection = try SourceScanner.inspect(fixtures.directory("Library"), dataDirectory: fixtures.databaseDirectory)
        try await catalog.importSource(root: inspection.root, candidate: try required(inspection.candidates.first))
        let elsewhere = try SourceScanner.inspect(fixtures.directory("Elsewhere"), dataDirectory: fixtures.databaseDirectory)
        try await catalog.importSource(root: elsewhere.root, candidate: try required(elsewhere.candidates.first))
        let teams = try SourceScanner.inspect(fixtures.directory("Teams"), dataDirectory: fixtures.databaseDirectory)
        try await catalog.importSource(root: teams.root, candidate: try required(teams.candidates.first))
        let snapshot = try await catalog.snapshot()
        let index = SearchIndex(media: snapshot.media, sources: snapshot.sources)

        try verify(index.search("旅行.ＰＮＧ", mode: .exact, directories: false, files: true).map(\.name) == ["旅行.PNG"])
        try verify(index.search("旅行", mode: .exact, directories: false, files: true).map(\.name) == ["旅行.PNG"])
        try verify(index.search("旅行.jpg", mode: .exact, directories: false, files: true).isEmpty)
        try verify(index.search("旅行.pn", mode: .exact, directories: false, files: true).isEmpty)
        try verify(index.search("beijing", mode: .fuzzy, directories: true, files: false).map(\.name) == ["旅行.PNG"])
        try verify(index.search("bj", mode: .fuzzy, directories: true, files: false).map(\.name) == ["旅行.PNG"])
        try verify(index.search("beijing", mode: .fuzzy, directories: false, files: true).isEmpty)
        try verify(index.search("lvxing", mode: .fuzzy, directories: false, files: true).map(\.name) == ["旅行.PNG"])
        try verify(index.search("sumer", mode: .fuzzy, directories: true, files: false).map(\.name) == ["2.png", "10.png"])
        try verify(index.search("北京", mode: .exact, directories: false, files: false).isEmpty)

        let local = index.search("2.png", mode: .exact, directories: false, files: true) { $0.source.name == "Library" }
        try verify(local.map(\.directories) == [["Library", "Summer Library"]])
        let barePrefix = GlobalSearchTerm("@")
        try verify(barePrefix.mode == .fuzzy && barePrefix.text == "@")
        let joinedPrefix = GlobalSearchTerm("@2.png")
        try verify(joinedPrefix.mode == .fuzzy && joinedPrefix.text == "@2.png")
        let pendingExact = GlobalSearchTerm("@ ")
        try verify(pendingExact.mode == .exact && pendingExact.text.isEmpty)
        let exactTerm = GlobalSearchTerm("  ＠　2.png ")
        let globalFiles = index.globalSearch(exactTerm.text, mode: exactTerm.mode, directories: false, files: true).compactMap { hit -> Media? in
            if case .file(let item) = hit { item } else { nil }
        }
        try verify(Set(globalFiles.map { $0.source.name }) == ["Library", "Elsewhere"])
        let scopedFiles = index.globalSearch(exactTerm.text, mode: exactTerm.mode, directories: true, files: true) {
            if case .file(let media) = $0 { return media.source.name == "Library" }
            return false
        }
        try verify(scopedFiles == local.map(GlobalSearchResult.file))
        try verify(index.globalSearch("2", mode: .exact, directories: false, files: true).count == 2)
        try verify(index.globalSearch("2.jpg", mode: .exact, directories: false, files: true).isEmpty)
        try verify(index.globalSearch("frame.v2", mode: .exact, directories: false, files: true).count == 1)
        try verify(index.globalSearch("frame.v2.png", mode: .exact, directories: false, files: true).isEmpty)
        try verify(index.globalSearch("Summer", mode: .exact, directories: true, files: false).isEmpty)
        let globalFolders = index.globalSearch("sumer", mode: .fuzzy, directories: true, files: false)
        try verify(globalFolders.count == 1)
        guard case .directory(let directory) = globalFolders[0] else {
            throw CheckFailure(location: "global search must return the matching directory")
        }
        try verify(directory.components == ["Library", "Summer Library"])
        try verify(globalFolders[0].category == .album)
        try verify(index.globalSearch("Library", mode: .exact, directories: true, files: false).map(\.category) == [.creator])
        try verify(index.globalSearch("Elsewhere", mode: .exact, directories: true, files: false).map(\.category) == [.album])
        try verify(index.globalSearch("Teams", mode: .exact, directories: true, files: false).map(\.category) == [.directory])
        try verify(index.globalSearch("远山", mode: .exact, directories: true, files: false).map(\.category) == [.creator])
        let sameName = index.globalSearch("湖光", mode: .exact, directories: true, files: true)
        try verify(sameName.map(\.category) == [.album, .album, .file])
        let scoped = index.globalSearch("湖光", mode: .exact, directories: true, files: true) { result in
            switch result {
            case .directory(let directory): directory.relativePath.hasPrefix("远山/")
            case .file(let item): item.relativePath.hasPrefix("远山/")
            }
        }
        try verify(scoped.map(\.category) == [.album, .file])
        try verify(index.globalSearch("sumer", mode: .fuzzy, directories: true, files: false) {
            if case .directory(let folder) = $0 { return folder.source.name == "Elsewhere" }
            return false
        }.isEmpty)
    }
}

struct Fixtures {
    private let root: URL

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("iPreview-tests-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    var databaseDirectory: URL { directory("Data") }

    func directory(_ path: String) -> URL { root.appendingPathComponent(path) }

    func sql(_ command: String) throws {
        try withDatabase { database in
            try verify(sqlite3_exec(database, command, nil, nil, nil) == SQLITE_OK)
        }
    }

    func scalar(_ query: String) throws -> Int64 {
        try withDatabase { database in
            var statement: OpaquePointer?
            try verify(sqlite3_prepare_v2(database, query, -1, &statement, nil) == SQLITE_OK)
            defer { sqlite3_finalize(statement) }
            try verify(sqlite3_step(statement) == SQLITE_ROW)
            return sqlite3_column_int64(statement, 0)
        }
    }

    private func withDatabase<T>(_ operation: (OpaquePointer) throws -> T) throws -> T {
        let path = databaseDirectory.appendingPathComponent("catalog.sqlite3").path
        var database: OpaquePointer?
        let opened = sqlite3_open_v2(path, &database, SQLITE_OPEN_READWRITE, nil)
        defer { sqlite3_close(database) }
        try verify(opened == SQLITE_OK)
        return try operation(required(database))
    }

    func file(_ path: String) throws {
        let url = directory(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("fixture".utf8).write(to: url)
    }
}

private struct CheckFailure: LocalizedError {
    let location: String

    var errorDescription: String? { "Catalog check failed at \(location)" }
}

func verify(_ condition: @autoclosure () -> Bool, line: UInt = #line) throws {
    guard condition() else { throw CheckFailure(location: "line \(line)") }
}

func required<T>(_ value: T?, line: UInt = #line) throws -> T {
    guard let value else { throw CheckFailure(location: "line \(line)") }
    return value
}

func expectError<T, Failure: Error>(
    _ type: Failure.Type,
    line: UInt = #line,
    operation: () throws -> T
) throws {
    do {
        _ = try operation()
    } catch is Failure {
        return
    }
    throw CheckFailure(location: "line \(line)")
}

func expectAsyncError<T, Failure: Error>(
    _ type: Failure.Type,
    line: UInt = #line,
    operation: () async throws -> T
) async throws {
    do {
        _ = try await operation()
    } catch is Failure {
        return
    }
    throw CheckFailure(location: "line \(line)")
}

private func renameFixtureIdentity(_ url: URL) throws -> String {
    let volumeName = try url.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString
    let volume = try required(volumeName.flatMap(UUID.init(uuidString:)))
    let volumeKey = withUnsafeBytes(of: volume.uuid) { Data($0).base64EncodedString() }
    var entry = stat()
    try verify(lstat(url.path, &entry) == 0)
    return "\(volumeKey):\(entry.st_ino):\(entry.st_birthtimespec.tv_sec):\(entry.st_birthtimespec.tv_nsec)"
}
