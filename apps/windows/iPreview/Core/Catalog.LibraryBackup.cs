using System.Text.Json;

namespace IPreview;

internal sealed record PortableRestoreSource(PortableSource Source, string? RootPath,
    IReadOnlyList<string> Found, IReadOnlyList<string> Missing);
internal sealed record PortableRestoreCollection(string Name, int Found, int Missing);
internal sealed record PortableRestorePreview(PortableLibrary Document, IReadOnlyList<PortableRestoreSource> Sources,
    IReadOnlyList<PortableRestoreCollection> Collections, IReadOnlySet<long> FoundMedia)
{
    public bool Ready => Sources.All(source => source.RootPath is not null);
}

internal sealed partial class Catalog
{
    public bool CanRestorePortableLibrary => database.Query("""
        SELECT NOT EXISTS(SELECT 1 FROM sources)
           AND NOT EXISTS(SELECT 1 FROM media)
           AND NOT EXISTS(SELECT 1 FROM albums)
           AND NOT EXISTS(SELECT 1 FROM source_album_organization)
           AND NOT EXISTS(SELECT 1 FROM tags)
           AND NOT EXISTS(SELECT 1 FROM pending_rename)
           AND NOT EXISTS(SELECT 1 FROM video_works);
        """, row => row.Number(0) != 0).Single();

    public void ExportPortableLibrary(string path)
    {
        if (!Path.GetExtension(path).Equals(".json", StringComparison.OrdinalIgnoreCase))
            throw new IOException("请选择 JSON 文件。");
        CheckBackupFolder(Path.GetDirectoryName(Path.GetFullPath(path))!);
        PortableLibrary.WriteAtomic(path, PortableSnapshot());
    }

    public LibraryBackupSettings ReadBackupSettings()
    {
        try
        {
            var settings = JsonSerializer.Deserialize<LibraryBackupSettings>(File.ReadAllBytes(BackupSettingsPath))
                ?? throw new InvalidDataException("无法读取自动备份设置。");
            BackupInterval.ForCode(settings.Frequency);
            if (settings.MonthlyAnchorDay is < 1 or > 31)
                throw new InvalidDataException("自动备份每月日期无效。");
            return settings;
        }
        catch (FileNotFoundException)
        {
            var legacyPath = Path.Combine(dataDirectory, LegacyBackupSettingsFile);
            string directory;
            try { directory = File.ReadAllText(legacyPath); }
            catch (FileNotFoundException) { return new(); }
            var lastSuccess = Directory.Exists(directory) ? PortableLibrary.LastSnapshotWrite(directory) : null;
            return new(directory, LastSuccess: lastSuccess);
        }
    }

    public void SaveBackupSettings(LibraryBackupSettings settings) =>
        PortableLibrary.WriteAtomic(BackupSettingsPath, JsonSerializer.SerializeToUtf8Bytes(settings));

    public (LibraryBackupSettings Settings, string? PruningWarning) SaveAutomaticBackupIfDue(
        LibraryBackupSettings settings, DateTimeOffset now, TimeZoneInfo zone)
    {
        if (settings.Directory is not { } directory)
            return (settings, null);
        var interval = BackupInterval.ForCode(settings.Frequency);
        if (settings.LastSuccess is { } previous && now < interval.Next(previous, settings.MonthlyAnchorDay, zone))
            return (settings, null);

        CheckBackupFolder(directory);
        PortableLibrary.WriteScheduled(directory, PortableSnapshot(), now);
        var result = settings with
        {
            LastSuccess = now,
            MonthlyAnchorDay = settings.Frequency == "1mo"
                ? settings.MonthlyAnchorDay ?? TimeZoneInfo.ConvertTime(now, zone).Day : null
        };
        SaveBackupSettings(result);
        try
        {
            PortableLibrary.PruneHistory(directory);
            return (result, null);
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException)
        {
            return (result, error.Message);
        }
    }

    private const string BackupSettingsFile = "portable-backup-settings.json";
    private const string LegacyBackupSettingsFile = "portable-backup-directory.txt";
    private string BackupSettingsPath => Path.Combine(dataDirectory, BackupSettingsFile);

    private void CheckBackupFolder(string directory)
    {
        if (Contains(dataDirectory, directory))
            throw new IOException("请在当前资料库数据目录之外选择备份位置。");
        if (!MediaFiles.IsLocalRootAvailable(directory))
            throw new IOException("请选择可访问的本地备份目录。");
        var roots = database.Query("SELECT path FROM sources;", row => row.Text(0));
        if (roots.Any(root => Contains(root, directory)))
            throw new IOException("备份目录不能位于已登记的媒体源内。");
    }

    private byte[] PortableSnapshot() => database.InTransaction(() =>
    {
        var tables = new Dictionary<string, object?[][]>(StringComparer.Ordinal);
        foreach (var table in PortableLibrary.Schema)
        {
            var rows = database.Query($"SELECT {table.Columns} FROM {table.Name} ORDER BY {table.Order};",
                fields => table.Cells.Select((type, index) => ReadPortableCell(fields, type, index)).ToArray()).ToArray();
            if (table.Name == "sources")
            {
                foreach (var row in rows)
                    row[1] = PortableRootName((string)row[1]!);
            }
            tables.Add(table.Name, rows);
        }
        var corrections = database.Query("SELECT media_id, corrections FROM photo_index WHERE corrections IS NOT NULL",
            r => (Id: r.Number(0), Json: r.Text(1))).ToDictionary(c => c.Id,
                c => JsonSerializer.SerializeToElement(PhotoCorrection.Parse(c.Json), PhotoCorrection.Json));
        return PortableLibrary.Encode(tables, corrections);
    }, write: false);

    private static object? ReadPortableCell(Sqlite.Fields fields, PortableCell type, int index) => type switch
    {
        PortableCell.Number => fields.Number(index),
        PortableCell.Text => fields.Text(index),
        PortableCell.NullableNumber => fields.NullableNumber(index),
        PortableCell.NullableText => fields.NullableText(index),
        _ => throw new InvalidOperationException("Unknown portable catalog value type.")
    };

    private static string PortableRootName(string path)
    {
        var name = Path.GetFileName(Path.TrimEndingDirectorySeparator(path));
        return string.IsNullOrEmpty(name) ? "媒体源" : name;
    }

    public PortableRestorePreview PreviewPortableRestore(PortableLibrary document, IReadOnlyDictionary<long, string> paths)
    {
        var found = new HashSet<long>();
        var roots = new List<string>();
        var sourceIds = document.Sources.Select(source => source.Id).ToHashSet();
        if (paths.Keys.Any(key => !sourceIds.Contains(key)))
            throw new InvalidDataException("备份中没有对应的来源。");

        var bySource = document.Media.ToLookup(item => item.SourceId);
        var previews = new List<PortableRestoreSource>();
        foreach (var entry in document.Sources)
        {
            string? root = null;
            Source? source = null;
            if (paths.TryGetValue(entry.Id, out var path))
            {
                root = Path.TrimEndingDirectorySeparator(Path.GetFullPath(path));
                CheckSourcePath(root);
                if (!MediaFiles.IsLocalRootAvailable(root))
                    throw new IOException($"「{entry.DisplayName ?? entry.RootName}」需要可访问的本地媒体目录。");
                if (roots.Any(other => Contains(other, root) || Contains(root, other)))
                    throw new IOException("备份来源目录不能相同或互相包含。");
                roots.Add(root);
                source = new Source(entry.Id, root, entry.Layout, true);
            }

            var available = new List<string>();
            var missing = new List<string>();
            foreach (var item in bySource[entry.Id])
            {
                if (source is not null && CanResolveMedia(source, item))
                {
                    available.Add(item.RelativePath);
                    found.Add(item.Id);
                }
                else
                    missing.Add(item.RelativePath);
            }
            previews.Add(new(entry, root, available, missing));
        }

        var membership = document.Tables("album_media").ToLookup(row => (long)row[0]!, row => (long)row[1]!);
        var collections = document.Tables("albums").Select(row =>
        {
            var items = membership[(long)row[0]!];
            var matches = items.Count(found.Contains);
            return new PortableRestoreCollection((string)row[1]!, matches, items.Count() - matches);
        }).ToArray();
        return new(document, previews, collections, found);
    }

    private static bool CanResolveMedia(Source source, PortableMedia item)
    {
        try
        {
            var path = MediaFiles.OpenPath(new Media(item.Id, source, item.RelativePath, item.Kind, true));
            using var handle = File.OpenHandle(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            return true;
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException)
        {
            return false;
        }
    }

    public void RestorePortableLibrary(PortableRestorePreview preview)
    {
        if (!preview.Ready)
            throw new InvalidOperationException("请为备份中的每个来源选择目录。");
        var paths = preview.Sources.ToDictionary(source => source.Source.Id, source => source.RootPath!);
        var renewed = PreviewPortableRestore(preview.Document, paths);
        if (!preview.FoundMedia.SetEquals(renewed.FoundMedia))
            throw new IOException("源文件状态在预览后发生变化，请重新核对恢复预览。");
        var sourceById = renewed.Sources.ToDictionary(source => source.Source.Id);
        database.InTransaction(() =>
        {
            if (!CanRestorePortableLibrary)
                throw new InvalidOperationException("仅可将备份恢复到空资料库。");
            foreach (var table in PortableLibrary.Schema)
            {
                if (table.Name == "catalog_identity_sequence")
                {
                    foreach (var row in preview.Document.Tables(table.Name))
                        database.Execute("UPDATE catalog_identity_sequence SET last_id = MAX(last_id, ?) WHERE entity = ?;",
                            row[1], row[0]);
                    continue;
                }
                var parameters = string.Join(", ", Enumerable.Repeat("?", table.Cells.Length));
                var sql = $"INSERT INTO {table.Name} ({table.Columns}) VALUES ({parameters});";
                foreach (var row in preview.Document.Tables(table.Name))
                {
                    var values = (object?[])row.Clone();
                    if (table.Name == "sources")
                    {
                        var source = sourceById[(long)row[0]!];
                        var root = source.RootPath!;
                        values[1] = root;
                        values[3] = 1L;
                        if (values[4] is null && source.Source.RootName != PortableRootName(root))
                            values[4] = source.Source.RootName;
                    }
                    else if (table.Name == "media")
                        values[4] = renewed.FoundMedia.Contains((long)row[0]!) ? 1L : 0L;
                    database.Execute(sql, values);
                }
            }
            foreach (var (id, json) in preview.Document.PhotoCorrections)
                database.Execute("INSERT INTO photo_index(media_id,corrections) VALUES(?,?)", id, json);
        });
    }
}
