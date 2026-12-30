import Foundation
import ImageIO
import iPreviewCore

extension CatalogChecks {
    static func photoSamples(in folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let definitions: [(String, String?, Double?, String?)] = [
            ("01-phone.jpg", "2024:02:29 23:45:00", 33.8600, nil),
            ("02-camera.jpg", "2024:02:29 23:55:00", nil, nil),
            ("03-web.jpg", nil, nil, "https://example.org/photos/3"),
            ("04-near.jpg", "2024:03:01 08:30:00", 33.8610, nil),
            ("05-far.jpg", nil, 33.9900, nil)
        ]
        for (i, item) in definitions.enumerated() {
            let (name, time, latitude, link) = item
            let context = try required(CGContext(data: nil, width: 512, height: 320, bitsPerComponent: 8, bytesPerRow: 0,
                                                  space: CGColorSpaceCreateDeviceRGB(),
                                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            context.setFillColor(red: 0.1 + CGFloat(i) * 0.18, green: 0.45, blue: 0.75, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 512, height: 320))
            context.setFillColor(gray: 1, alpha: 1)
            for mark in 0...i {
                context.fillEllipse(in: CGRect(x: 52 + mark * 86, y: 128, width: 64, height: 64))
            }
            var properties: [CFString: Any] = [:]
            if let time {
                properties[kCGImagePropertyExifDictionary] = [kCGImagePropertyExifDateTimeOriginal: time,
                                                              kCGImagePropertyExifOffsetTimeOriginal: "+11:00"]
            }
            if let latitude {
                properties[kCGImagePropertyGPSDictionary] = [
                    kCGImagePropertyGPSLatitude: latitude, kCGImagePropertyGPSLatitudeRef: "S",
                    kCGImagePropertyGPSLongitude: 151.21, kCGImagePropertyGPSLongitudeRef: "E"
                ] as [CFString: Any]
            }
            if let link { properties[kCGImagePropertyIPTCDictionary] = [kCGImagePropertyIPTCSource: link] }
            let destination = try required(CGImageDestinationCreateWithURL(folder.appendingPathComponent(name) as CFURL,
                                                                            "public.jpeg" as CFString, 1, nil))
            CGImageDestinationAddImage(destination, try required(context.makeImage()), properties as CFDictionary)
            try verify(CGImageDestinationFinalize(destination))
        }
    }

    static func checkPhotos() async throws {
        let fixtures = try Fixtures()
        let folder = fixtures.directory("Samples")
        try photoSamples(in: folder)
        try fixtures.file("Samples/06-corrupt.jpg")
        try fixtures.file("Samples/video.mp4")
        let data = fixtures.databaseDirectory
        let catalog = try Catalog(directory: data)
        let inspected = try SourceScanner.inspect(folder, dataDirectory: data)
        try await catalog.importSource(root: folder, candidate: required(inspected.candidates.first))
        let snapshot = try await catalog.snapshot()
        let bytes = try snapshot.media.map { try Data(contentsOf: $0.readableURL()) }
        let photos = try await catalog.indexPhotos(snapshot.media)
        try verify(photos.count == 6 && !photos[5].readable)
        let center = photos[0].fields.location
        try verify(center.latitude == -33.86 && center.longitude == 151.21)
        try verify(photos[0].fields.taken == "2024-02-29 23:45:00 +11:00")
        try verify(photos[1].fields.location.isEmpty && !photos[1].fields.taken.isEmpty)
        try verify(photos[2].fields.taken.isEmpty && photos[2].modified != nil)
        try verify(photos[2].fields.source == "https://example.org/photos/3")
        let groups = try await catalog.recommendations(for: snapshot.media, excluding: [])
        try verify(groups.first { $0.dimension == "日期" }?.members == [photos[0].id, photos[1].id])
        try verify(!groups.contains { $0.dimension == "地点" })
        let boundaries = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../../shared/fixtures/test-districts.geojson").standardizedFileURL
        try await expectAsyncError(PhotoEditError.self) { try await catalog.installDistricts(from: photos[0].media.readableURL()) }
        try await catalog.installDistricts(from: boundaries)
        let installed = try await catalog.recommendations(for: snapshot.media, excluding: [])
        try verify(installed == groups)
        try await catalog.enableDistricts(true)
        let target = fixtures.directory("Moved")
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
        let reopenedDistricts = try await catalog.migrateWorkspace(to: target, workspaceRoots: [data],
            sourceRoots: [folder], installation: fixtures.directory("Install"))
        let enabled = try await reopenedDistricts.recommendations(for: snapshot.media, excluding: [])
        try verify(enabled.first { $0.name == "海湾区" }?.members == [photos[0].id, photos[3].id])
        try await catalog.enableDistricts(false)
        let disabled = try await catalog.recommendations(for: snapshot.media, excluding: [])
        try verify(disabled == groups)
        try await catalog.uninstallDistricts()
        let absent = await catalog.districtStatus
        try verify(absent == .absent && FileManager.default.fileExists(atPath: boundaries.path))
        let reduced = try await catalog.recommendations(for: snapshot.media, excluding: [photos[0].id])
        try verify(reduced.isEmpty)
        var filter = PhotoFilter()
        filter.place = .near(center)
        try verify(photos.filter(filter.matches).map(\.id) == [photos[0].id, photos[3].id])
        filter.place = .unknown
        filter.datePrefix = "2024-02"
        try verify(photos.filter(filter.matches) == [photos[1]])

        var edit = PhotoEdit()
        edit.time = .shiftMinutes(30)
        var place = PhotoLocation()
        place.name = "海港"
        edit.location = place
        edit.tags = .add(["假期", "海边", "假期"])
        let plan = try edit.preview(Array(photos.prefix(3)))
        try verify(plan[0].after.fields.taken == "2024-03-01 00:15:00 +11:00")
        try verify(plan[1].after.fields.taken == "2024-03-01 00:25:00 +11:00")
        try verify(plan[2].after.fields.taken.isEmpty && plan[0].after.fields.location == center)
        try verify(plan[1].after.fields.location.name == "海港" && plan[1].after.fields.location.latitude == nil)
        let draft: Set<Int64> = [photos[0].id, photos[1].id]
        let scoped = PhotoFilter().results(in: photos, members: draft, adding: false)
        try verify(scoped.total == 2 && scoped.days == ["2024-02-29"] && scoped.hasUnknownPlace)
        let outside = PhotoFilter().results(in: photos, members: draft, adding: true)
        try verify(outside.total == photos.count - 2 && outside.days.contains(""))
        var extra = PhotoEdit()
        extra.tags = .add(["室内"])
        let tagged = try extra.preview([plan[1].after])[0].after
        let samples = [plan[0].after, tagged, plan[2].after]
        var facets = PhotoFilter()
        facets.place = .near(center)
        let near = facets.results(in: samples, members: draft, adding: false)
        try verify(near.photos == [samples[0]] && !near.tags.contains("室内") && near.names == ["海港"])
        facets.place = .all
        facets.tags = ["海边", "室内"]
        let both = facets.results(in: samples, members: draft, adding: false)
        try verify(both.photos == [tagged] && both.days == ["2024-03-01"] && !both.hasUnknownPlace)
        let before = try await catalog.indexPhotos(snapshot.media)
        try verify(before == photos)
        try await catalog.savePhotoChanges(plan)
        try await expectAsyncError(PhotoEditError.self) { try await catalog.savePhotoChanges(plan) }
        try await catalog.savePhotoChanges(plan.map(\.inverse))
        let reverted = try await catalog.indexPhotos(snapshot.media)
        try verify(reverted == photos)
        try await catalog.savePhotoChanges(plan)

        var single = PhotoEdit()
        single.time = .fillDate("2025-02-29")
        try expectError(PhotoEditError.self) { try single.preview([plan[2].after]) }
        single.time = .fillDate("2024-03-01")
        single.source = "file:///private"
        try expectError(PhotoEditError.self) { try single.preview([plan[2].after]) }
        single.source = "https://example.org/revised"
        let link = "https://example.org/revised"
        let page = try PhotoSourcePage.extract(html: """
            <html><head><title>默认标题</title><meta content="海风 &amp; 海浪" property="og:title">
            <script type="application/ld+json">{"@graph":[{"author":{"name":"林一"},"datePublished":"2019-06-03"}]}</script>
            </head><body><figure><figcaption>雨后 <b>海岸</b></figcaption></figure></body></html>
            """, url: link)
        try verify(page.url == link && page.title == "海风 & 海浪" && page.author == "林一")
        try verify(page.caption == "雨后 海岸" && page.published == "2019-06-03")
        for invalid in ["http://example.org/", "https://user@example.org/", "https://127.0.0.1/", "https://[::1]/",
                        "https://localhost/", "https://printer.local/", "https://example.org:8443/", "file:///private/"] {
            try await expectAsyncError(PhotoEditError.self) { try await PhotoSourcePage.fetch(invalid) }
        }
        let graph = """
            <html><head><title>网站</title><script type="application/ld+json">{"@graph":[
              {"@type":"WebPage","@id":"https://example.org/revised#webpage"},
              {"@type":"WebSite","creator":{"name":"设计公司"}},
              {"@type":"NewsArticle","url":"https://example.org/other","datePublished":"2000-01-01"},
              {"@type":"Article","mainEntityOfPage":{"@id":"/revised#webpage"},"headline":"原文","author":{"name":"作者"}}
            ]}</script></head></html>
            """
        let article = try PhotoSourcePage.extract(html: graph, url: link)
        try verify(article.title == "原文" && article.author == "作者" && article.published.isEmpty)
        let ambiguous = try PhotoSourcePage.extract(html: graph, url: "https://example.org")
        try verify(ambiguous.title == "网站" && ambiguous.author.isEmpty && ambiguous.published.isEmpty)
        let mixed = try PhotoSourcePage.extract(html: """
            <meta itemprop="headline" content="标题"><meta itemprop="caption" content="图注">
            <script type="application/ld+json">{"@type":"Article","url":"/revised","author":"作者"}</script>
            """, url: link)
        try verify(mixed.title == "标题" && mixed.caption == "图注" && mixed.author == "作者")
        let withBase = """
            <html><head><base href="/other/"><title>页面</title>
            <script type="application/ld+json">{"@type":"Article","url":"story","author":"乙"}</script>
            </head></html>
            """
        for (path, author) in [("current", ""), ("other", "乙")] {
            let resolved = try PhotoSourcePage.extract(html: withBase, url: "https://example.org/\(path)/story")
            try verify(resolved.author == author)
        }
        let partial = try PhotoSourcePage.extract(html: "<html><head><title>无署名</title></head></html>", url: link)
        try verify(partial.title == "无署名" && partial.author.isEmpty && partial.published.isEmpty)
        for unsafe in ["<html><body>无元数据</body></html>", "<!ENTITY x SYSTEM 'file:///private'><title>&x;</title>"] {
            try expectError(PhotoEditError.self) { try PhotoSourcePage.extract(html: unsafe, url: link) }
        }
        var sourceOnly = PhotoEdit()
        sourceOnly.source = link
        sourceOnly.page = page
        let attributed = try required(sourceOnly.preview([plan[2].after]).first)
        try verify(attributed.after.taken.isEmpty && attributed.inverse.after.fields == plan[2].after.fields)
        try expectError(PhotoEditError.self) { try sourceOnly.preview(photos) }
        sourceOnly.source = "https://example.org/changed"
        try expectError(PhotoEditError.self) { try sourceOnly.preview([attributed.after]) }
        sourceOnly.page = nil
        let relinked = try required(sourceOnly.preview([attributed.after]).first)
        try verify(relinked.after.fields.page == nil)
        single.page = page
        single.tags = .remove(["假期"])
        try await catalog.savePhotoChanges(single.preview([plan[2].after]))
        let changed = try await catalog.indexPhotos(snapshot.media)
        try verify(changed[2].fields.taken == "2024-03-01" && changed[2].fields.tags == ["海边"])
        try verify(changed[2].fields.page == page)
        try verify(changed[2].fields.source == single.source && changed[2].original == photos[2].original)
        filter.place = .named("海港")
        filter.tags = ["假期", "海边"]
        filter.datePrefix = "2024-03-01"
        let ids = changed.filter(filter.matches).map(\.id)
        try verify(ids == [photos[1].id])
        _ = try await catalog.createAlbum(named: "结果", mediaIDs: ids)
        try await catalog.savePhotoChanges([plan[1].inverse])
        let reopened = try Catalog(directory: data)
        let persisted = try await reopened.snapshot()
        try verify(persisted.albums.first?.mediaIDs == ids)
        let latest = try await reopened.indexPhotos(persisted.media)
        try verify(latest.filter(filter.matches).isEmpty)
        let backupFile = fixtures.directory("photos.json")
        try await reopened.portableBackup().encoded().write(to: backupFile)
        let backup = try PortableLibraryBackup.load(backupFile)
        let dest = fixtures.directory("Restored")
        let restore = try Catalog(directory: dest)
        let preview = try backup.preview(mappings: [snapshot.sources[0].id: folder], dataDirectory: dest)
        try await restore.restorePortableBackup(backup, preview: preview, dataDirectory: dest)
        let restored = try await restore.indexPhotos(restore.snapshot().media)
        try verify(restored.map(\.fields) == latest.map(\.fields))
        try fixtures.sql("""
            UPDATE photo_index SET metadata = json_set(metadata, '$.stamp', json('{"modified":1234,"size":512}'))
            WHERE media_id = \(photos[0].id)
            """)
        let rebuilt = try await reopened.indexPhotos(persisted.media)
        try verify(rebuilt == latest)
        let validStamps = try fixtures.scalar("SELECT COUNT(*) FROM photo_index WHERE json_extract(metadata,'$.stamp.device') IS NOT NULL")
        try verify(validStamps == 5)
        let originalAlbums = persisted.albums
        try await expectAsyncError((any Error).self) {
            try await reopened.createAlbum(named: "失效引用", mediaIDs: [photos[0].id, -1])
        }
        let after = try await reopened.snapshot()
        try verify(after.albums == originalAlbums)
        let currentBytes = try persisted.media.map { try Data(contentsOf: $0.readableURL()) }
        try verify(currentBytes == bytes)
        let phone = try photos[0].media.readableURL()
        let offline = fixtures.directory("temporarily-unavailable.jpg")
        try FileManager.default.moveItem(at: phone, to: offline)
        let missing = try await reopened.indexPhotos([photos[0].media])
        try verify(!missing[0].readable && missing[0].fields == latest[0].fields)
        try FileManager.default.copyItem(at: photos[2].media.readableURL(), to: phone)
        // The source changed after preview, without a fresh index read.
        try await expectAsyncError(PhotoEditError.self) { try await reopened.savePhotoChanges([plan[0].inverse]) }
        let replacement = try await reopened.indexPhotos([photos[0].media])
        try verify(replacement[0].original == photos[2].original && replacement[0].fields.tags == latest[0].fields.tags)
        try await expectAsyncError(PhotoEditError.self) { try await reopened.savePhotoChanges([plan[0].inverse]) }
        let web = photos[2].media
        try FileManager.default.moveItem(at: web.readableURL(), to: fixtures.directory("lost.jpg"))
        try await reopened.update(source: web.source, entries: SourceScanner.rescan(web.source))
        let cleanup = try await reopened.previewCleanup(web.source)
        try verify(cleanup.photoCorrections == 1)
        let camera = photos[1].media
        do {
            _ = try await reopened.renameSourceItem(sourceID: camera.source.id, path: camera.relativePath,
                                                     mediaID: camera.id, to: "03-web")
            try verify(false)
        } catch SourceRenameError.indexedCollision {}
        let current = try await reopened.snapshot()
        try await reopened.deleteSource(snapshot.sources[0].id, expectedDataVersion: current.dataVersion)
        let count = try fixtures.scalar("SELECT count(*) FROM photo_index")
        try verify(count == 0)
    }
}
