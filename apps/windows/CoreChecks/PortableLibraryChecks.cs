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

        Require(original.AutomaticBackupFolder is null, "automatic backup starts disabled");
        original.SetAutomaticBackupFolder(exportFolder);
        Require(original.AutomaticBackupFolder == exportFolder, "automatic backup directory persists in the catalog profile");
        var day = new DateOnly(2026, 1, 1);
        original.LibraryWriteCompleted += () => original.SaveAutomaticBackup(exportFolder, day);
        original.RenameAlbum(albumId, "变更后立即落盘");
        var latest = Path.Combine(exportFolder, "ipreview-latest.json");
        Require(PortableLibrary.Read(latest).Tables("albums").Single()[1] as string == "变更后立即落盘",
            "committed changes refresh latest synchronously");
        var firstDay = Path.Combine(exportFolder, "ipreview-2026-01-01.json");
        var firstSnapshot = File.ReadAllBytes(firstDay);
        original.RenameAlbum(albumId, "当日第二次变更");
        Require(File.ReadAllBytes(firstDay).SequenceEqual(firstSnapshot) &&
            PortableLibrary.Read(latest).Tables("albums").Single()[1] as string == "当日第二次变更",
            "same-day writes update latest without replacing the dated snapshot");
        File.WriteAllText(Path.Combine(exportFolder, "ipreview-keep-me.json"), "unrelated");
        for (var offset = 1; offset <= 7; offset++)
            original.SaveAutomaticBackup(exportFolder, day.AddDays(offset));
        Require(!File.Exists(Path.Combine(exportFolder, "ipreview-2026-01-01.json")) &&
            Directory.GetFiles(exportFolder, "ipreview-2026-*.json").Length == 7 &&
            File.Exists(Path.Combine(exportFolder, "ipreview-keep-me.json")),
            "daily backup prunes only its own dated files to seven");
        var lastGood = File.ReadAllBytes(latest);
        var blocked = day.AddDays(8);
        Directory.CreateDirectory(Path.Combine(exportFolder,
            $"ipreview-{blocked.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture)}.json"));
        try
        {
            original.SaveAutomaticBackup(exportFolder, blocked);
            throw new InvalidOperationException("Core check failed: a directory cannot be replaced by a daily backup");
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { }
        Require(File.ReadAllBytes(latest).SequenceEqual(lastGood) &&
            Directory.GetFiles(exportFolder, ".ipreview-*.tmp").Length == 0,
            "a failed atomic backup preserves the previous latest and leaves no partial file");
    }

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
