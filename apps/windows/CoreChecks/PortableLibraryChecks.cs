using System.Globalization;
using System.Text.Json.Nodes;
using IPreview;

internal static class PortableLibraryChecks
{
    public static void Run(string work)
    {
        var sourceRoot = Directory.CreateDirectory(Path.Combine(work, "original")).FullName;
        var newRoot = Directory.CreateDirectory(Path.Combine(work, "moved")).FullName;
        var exportFolder = Directory.CreateDirectory(Path.Combine(work, "backups")).FullName;
        var backup = Path.Combine(exportFolder, "library.json");
        foreach (var name in new[] { "1.jpg", "2.jpg", "3.jpg" })
            File.WriteAllText(Path.Combine(sourceRoot, name), name);
        foreach (var name in new[] { "1.jpg", "3.jpg" })
            File.Copy(Path.Combine(sourceRoot, name), Path.Combine(newRoot, name));

        using var original = new Catalog(Path.Combine(work, "original-catalog"));
        var sourceId = original.Import(sourceRoot, Layout.Flat, MediaFiles.Scan(sourceRoot, Layout.Flat));
        var media = original.Read().Media.OrderBy(item => item.FileName, StringComparer.Ordinal).ToArray();
        var albumId = original.CreateAlbum("合成收藏");
        long[] order = [media[2].Id, media[0].Id, media[1].Id];
        original.AppendToAlbum(albumId, order);
        var organization = new SourceAlbumKey(sourceId, "");
        original.SetRatingHalf(7, organization);
        original.ReplaceCover([media[2].Id, media[0].Id], organization);
        original.ExportPortableLibrary(backup);
        var json = JsonNode.Parse(File.ReadAllText(backup))!.AsObject();
        var exportedSource = json["tables"]!["sources"]!.AsArray().Single()!.AsArray();
        Require(exportedSource[1]!.GetValue<string>() == "original" &&
            !File.ReadAllText(backup).Contains(sourceRoot.Replace("\\", "\\\\"), StringComparison.Ordinal),
            "exports a source basename without its local path");
        var document = PortableLibrary.Read(backup);
        Require(document.Sources.Single().Id == sourceId && document.Media.Count == 3,
            "reads native portable media identities");
        var overlapDocument = (JsonObject)json.DeepClone();
        overlapDocument["tables"]!["sources"]!.AsArray().Add(new JsonArray(100, "another", "flat", 1, null));
        var overlapPath = Path.Combine(exportFolder, "overlap.json");
        File.WriteAllText(overlapPath, overlapDocument.ToJsonString());
        var foreignNames = (JsonObject)json.DeepClone();
        var foreignPath = @"Album:1\photo.jpg";
        foreignNames["tables"]!["media"]!.AsArray().Add(new JsonArray(100, sourceId, foreignPath, "image", 1));
        var foreignBackup = Path.Combine(exportFolder, "foreign-name.json");
        File.WriteAllText(foreignBackup, foreignNames.ToJsonString());
        var damagedWork = (JsonObject)json.DeepClone();
        damagedWork["tables"]!["media"]!.AsArray()[0]!.AsArray()[3] = "video";
        damagedWork["tables"]!["video_works"]!.AsArray().Add(new JsonArray(media[0].Id, "compact"));
        var damagedWorkBackup = Path.Combine(exportFolder, "damaged-work.json");
        File.WriteAllText(damagedWorkBackup, damagedWork.ToJsonString());
        Reject<InvalidDataException>(() => PortableLibrary.Read(damagedWorkBackup), "a video work without photos is rejected");

        using var recovered = new Catalog(Path.Combine(work, "recovered-catalog"));
        Require(!recovered.PreviewPortableRestore(document, new Dictionary<long, string>()).Ready,
            "an unmapped source is not ready to restore");
        var nested = Directory.CreateDirectory(Path.Combine(newRoot, "nested")).FullName;
        Reject<IOException>(() => recovered.PreviewPortableRestore(PortableLibrary.Read(overlapPath),
            new Dictionary<long, string> { [sourceId] = newRoot, [100] = nested }), "nested source mappings are rejected");
        var mappings = new Dictionary<long, string> { [sourceId] = newRoot };
        var foreignPreview = recovered.PreviewPortableRestore(PortableLibrary.Read(foreignBackup), mappings);
        Require(foreignPreview.Sources.Single().Missing.Contains(foreignPath),
            "portable filename components stay intact when local media cannot resolve them");
        var preview = recovered.PreviewPortableRestore(document, mappings);
        Require(preview.Ready && preview.Sources.Single().Missing.SequenceEqual(["2.jpg"]) &&
            preview.Collections.Single() == new PortableRestoreCollection("合成收藏", 2, 1),
            "preview identifies the missing local file and collection membership");
        recovered.RestorePortableLibrary(preview);
        var restored = recovered.Read();
        Require(restored.Sources[sourceId].Path == newRoot && restored.Sources[sourceId].Name == "original" &&
            restored.AlbumMembers[albumId].Select(item => item.Id).SequenceEqual(order) &&
            !restored.AlbumMembers[albumId][2].Available,
            "restores the original name, media identities, order and offline reference");
        var restoredOrganization = recovered.ReadSourceAlbumIndex();
        Require(restoredOrganization.RatingsHalf[organization] == 7 &&
            restoredOrganization.ConfiguredCovers[organization].SequenceEqual([media[2].Id, media[0].Id]),
            "restores the source album rating and configured cover order");
        Reject<InvalidOperationException>(() => recovered.RestorePortableLibrary(preview),
            "a second restore cannot modify a nonempty library");
        File.Copy(Path.Combine(sourceRoot, "2.jpg"), Path.Combine(newRoot, "2.jpg"));
        recovered.Rescan(sourceId, MediaFiles.Scan(newRoot, Layout.Flat));
        Require(recovered.Read().AlbumMembers[albumId].Select(item => (item.Id, item.Available))
            .SequenceEqual(order.Select(id => (id, true))), "rescan reconnects missing media without replacing its identity");

        json["tables"]!["source_album_tags"]!.AsArray().Add(new JsonArray(999, 999));
        var invalid = Path.Combine(exportFolder, "invalid.json");
        File.WriteAllText(invalid, json.ToJsonString());
        using var unchanged = new Catalog(Path.Combine(work, "unchanged-catalog"));
        var invalidPlan = unchanged.PreviewPortableRestore(PortableLibrary.Read(invalid), mappings);
        Reject<InvalidOperationException>(() => unchanged.RestorePortableLibrary(invalidPlan),
            "invalid relationships fail during the restore transaction");
        Require(unchanged.CanRestorePortableLibrary, "failed restore rolls back sources, media and albums");

        CheckSchedule(original, Path.Combine(work, "original-catalog"), exportFolder, albumId);
        CheckCalendarIntervals();
    }

    private static void CheckSchedule(Catalog original, string profile, string exportFolder, long albumId)
    {
        var zone = TimeZoneInfo.Utc;
        var now = Instant("2026-01-10T10:00:00+00:00");
        Require(original.ReadBackupSettings() is { Directory: null, Frequency: "1d", LastSuccess: null },
            "automatic backup starts disabled with a daily interval");
        for (var day = 1; day <= 4; day++)
        {
            var legacy = Path.Combine(exportFolder, $"ipreview-2026-01-{day:00}.json");
            File.WriteAllText(legacy, "legacy");
            File.SetLastWriteTimeUtc(legacy, new(2026, 1, day, 15, 0, 0, DateTimeKind.Utc));
        }
        File.WriteAllText(Path.Combine(profile, "portable-backup-directory.txt"), exportFolder);
        Require(original.ReadBackupSettings() == new LibraryBackupSettings(exportFolder, LastSuccess: now.AddDays(-6).AddHours(5)),
            "upgrades the legacy directory and anchors the initial schedule to the latest historical file");

        var settings = new LibraryBackupSettings(exportFolder, "1h");
        settings = original.SaveAutomaticBackupIfDue(settings, now, zone).Settings;
        var latest = Path.Combine(exportFolder, "ipreview-latest.json");
        var first = Path.Combine(exportFolder, "ipreview-2026-01-10T100000000Z.json");
        var firstSnapshot = File.ReadAllBytes(first);
        using (var reopened = new Catalog(profile))
            Require(reopened.ReadBackupSettings() == settings, "first snapshot, interval and success persist across reopen");
        original.RenameAlbum(albumId, "计划备份期间修改");
        Require(original.SaveAutomaticBackupIfDue(settings, now.AddMinutes(5), zone).Settings == settings &&
            File.ReadAllBytes(latest).SequenceEqual(firstSnapshot),
            "ordinary writes and timer checks do not publish an early latest");
        settings = original.SaveAutomaticBackupIfDue(settings, now.AddHours(1), zone).Settings;
        Require(File.ReadAllBytes(first).SequenceEqual(firstSnapshot) &&
            PortableLibrary.Read(latest).Tables("albums").Single()[1] as string == "计划备份期间修改",
            "a later same-day interval publishes the updated library and preserves the previous snapshot");
        var catchUp = now.AddHours(21);
        settings = original.SaveAutomaticBackupIfDue(settings, catchUp, zone).Settings;
        Require(original.SaveAutomaticBackupIfDue(settings, catchUp, zone).Settings == settings &&
            Directory.GetFiles(exportFolder, "ipreview-*Z.json").Length == 3,
            "catch-up after several elapsed intervals publishes exactly one snapshot");

        File.WriteAllText(Path.Combine(exportFolder, "ipreview-keep-me.json"), "unrelated");
        for (var offset = 1; offset <= 3; offset++)
            settings = original.SaveAutomaticBackupIfDue(settings, catchUp.AddHours(offset), zone).Settings;
        Require(!File.Exists(Path.Combine(exportFolder, "ipreview-2026-01-03.json")) &&
            File.Exists(Path.Combine(exportFolder, "ipreview-2026-01-04.json")) &&
            Directory.GetFiles(exportFolder, "ipreview-2026-*.json").Length == 7 &&
            File.Exists(Path.Combine(exportFolder, "ipreview-keep-me.json")),
            "automatic backup counts both historical filename styles and prunes only its own snapshots");

        var lastGood = File.ReadAllBytes(latest);
        var blocked = catchUp.AddHours(4);
        var blockedPath = Directory.CreateDirectory(Path.Combine(exportFolder, PortableLibrary.SnapshotName(blocked))).FullName;
        var blockedWrite = false;
        try { original.SaveAutomaticBackupIfDue(settings, blocked, zone); }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { blockedWrite = true; }
        Require(blockedWrite && original.ReadBackupSettings() == settings && File.ReadAllBytes(latest).SequenceEqual(lastGood) &&
            Directory.GetFiles(exportFolder, ".ipreview-*.tmp").Length == 0,
            "a failed publish keeps the previous success and latest without leaving partial files");
        Directory.Delete(blockedPath);
        Require(original.SaveAutomaticBackupIfDue(settings, blocked, zone).Settings.LastSuccess == blocked,
            "the same due time succeeds once the destination is available");
    }

    private static void CheckCalendarIntervals()
    {
        Require(BackupInterval.Options.Select(option => option.Code).SequenceEqual(
            ["1h", "2h", "4h", "8h", "12h", "24h", "1d", "3d", "5d", "7d", "14d", "1mo"]),
            "all twelve frequency options are available");
        var pacific = TimeZoneInfo.FindSystemTimeZoneById("America/Los_Angeles");
        var beforeSpring = Instant("2026-03-07T10:00:00-08:00");
        var beforeAutumn = Instant("2026-10-31T10:00:00-07:00");
        var day = BackupInterval.ForCode("1d");
        var fixedDay = BackupInterval.ForCode("24h");
        var hour = BackupInterval.ForCode("1h");
        Require(hour.Next(Instant("2026-03-08T01:30:00-08:00"), null, pacific) ==
                Instant("2026-03-08T03:30:00-07:00") &&
            hour.Next(Instant("2026-11-01T01:30:00-07:00"), null, pacific) ==
                Instant("2026-11-01T01:30:00-08:00"),
            "one elapsed hour spans both a skipped and a repeated clock hour");
        Require(day.Next(beforeSpring, null, pacific) == Instant("2026-03-08T10:00:00-07:00") &&
            fixedDay.Next(beforeSpring, null, pacific) == Instant("2026-03-08T11:00:00-07:00") &&
            day.Next(beforeAutumn, null, pacific) == Instant("2026-11-01T10:00:00-08:00") &&
            fixedDay.Next(beforeAutumn, null, pacific) == Instant("2026-11-01T09:00:00-08:00"),
            "day and hour frequencies distinguish the spring and autumn clock changes");
        Require(day.Next(Instant("2026-03-07T02:30:00-08:00"), null, pacific) ==
                Instant("2026-03-08T03:30:00-07:00") &&
            day.Next(Instant("2026-10-31T01:30:00-07:00"), null, pacific) ==
                Instant("2026-11-01T01:30:00-07:00"),
            "calendar frequencies use the first repeated time and move nonexistent times by the daylight gap");
        var month = BackupInterval.ForCode("1mo");
        foreach (var year in new[] { 2024, 2026 })
        {
            var january = new DateTimeOffset(year, 1, 31, 18, 0, 0, TimeSpan.Zero);
            var february = month.Next(january, 31, pacific);
            var march = month.Next(february, 31, pacific);
            Require(february.Day == DateTime.DaysInMonth(year, 2) && march.Day == 31 && march.Month == 3,
                "monthly backup retains the original month-end day across February");
        }
    }

    private static DateTimeOffset Instant(string value) =>
        DateTimeOffset.ParseExact(value, "yyyy-MM-dd'T'HH:mm:sszzz", CultureInfo.InvariantCulture);

    private static void Require(bool condition, string description)
    {
        if (!condition)
            throw new InvalidOperationException("Portable library check failed: " + description);
    }

    private static void Reject<T>(Action action, string description) where T : Exception
    {
        try { action(); }
        catch (T) { return; }
        throw new InvalidOperationException("Portable library check failed: " + description);
    }
}
