using System.Globalization;
using System.Text.Json;

namespace IPreview;

internal enum PortableCell { Number, Text, NullableNumber, NullableText }

internal sealed record PortableTable(string Name, string Columns, string Order, params PortableCell[] Cells);
internal sealed record PortableSource(long Id, string RootName, Layout Layout, string? DisplayName);
internal sealed record PortableMedia(long Id, long SourceId, string RelativePath, MediaKind Kind);

internal sealed class PortableLibrary
{
    private const string Format = "ipreview-library";
    private const int Version = 1;
    private static readonly JsonSerializerOptions JsonOptions = new() { WriteIndented = true };

    internal static readonly PortableTable[] Schema =
    [
        new("sources", "id, path, layout, available, display_name", "id",
            PortableCell.Number, PortableCell.Text, PortableCell.Text, PortableCell.Number, PortableCell.NullableText),
        new("media", "id, source_id, relative_path, kind, available", "id",
            PortableCell.Number, PortableCell.Number, PortableCell.Text, PortableCell.Text, PortableCell.Number),
        new("albums", "id, name", "id", PortableCell.Number, PortableCell.Text),
        new("album_media", "album_id, media_id, position", "album_id, position, media_id",
            PortableCell.Number, PortableCell.Number, PortableCell.Number),
        new("source_album_organization", "id, source_id, album_path, favorite, rating_half, display_name", "id",
            PortableCell.Number, PortableCell.Number, PortableCell.Text, PortableCell.Number,
            PortableCell.NullableNumber, PortableCell.NullableText),
        new("tags", "id, name, normalized_name", "id", PortableCell.Number, PortableCell.Text, PortableCell.Text),
        new("source_album_tags", "source_album_id, tag_id", "source_album_id, tag_id",
            PortableCell.Number, PortableCell.Number),
        new("source_album_cover_media", "source_album_id, media_id, position", "source_album_id, position",
            PortableCell.Number, PortableCell.Number, PortableCell.Number),
        new("video_works", "video_id, structure", "video_id", PortableCell.Number, PortableCell.Text),
        new("video_work_images", "video_id, role, set_position, position, media_id", "video_id, role, set_position, position",
            PortableCell.Number, PortableCell.Text, PortableCell.Number, PortableCell.Number, PortableCell.Number),
        new("catalog_identity_sequence", "entity, last_id", "entity", PortableCell.Text, PortableCell.Number),
    ];

    private readonly Dictionary<string, object?[][]> tables;
    public IReadOnlyList<PortableSource> Sources { get; }
    internal Dictionary<long, string> PhotoCorrections { get; } = [];
    public IReadOnlyList<PortableMedia> Media { get; }

    private PortableLibrary(Dictionary<string, object?[][]> tables)
    {
        this.tables = tables;
        EnsureIdentifiers("sources", "media", "albums", "source_album_organization", "tags", "video_works");

        Sources = Tables("sources").Select(row =>
        {
            var name = (string)row[1]!;
            Require(!string.IsNullOrWhiteSpace(name) && !name.Contains('/') && name is not ("." or ".."),
                "来源名称无效。");
            var layout = (string)row[2]!;
            Require(layout is "flat" or "creator" or "multi-creator", "来源布局无效。");
            Require((long)row[3]! is 0 or 1, "来源可用状态无效。");
            return new PortableSource((long)row[0]!, name, MediaFiles.DecodeLayout(layout), (string?)row[4]);
        }).ToArray();
        var sourceIds = Sources.Select(source => source.Id).ToHashSet();
        Media = Tables("media").Select(row =>
        {
            var source = (long)row[1]!;
            var path = (string)row[2]!;
            var kind = (string)row[3]!;
            Require(sourceIds.Contains(source), "媒体引用了不存在的来源。");
            Require(IsRelativePath(path), "媒体相对路径无效。");
            Require(kind is "image" or "video" or "audio", "媒体类型无效。");
            Require((long)row[4]! is 0 or 1, "媒体可用状态无效。");
            return new PortableMedia((long)row[0]!, source, path, MediaFiles.DecodeKind(kind));
        }).ToArray();
        foreach (var row in Tables("source_album_organization"))
            Require((string)row[2]! == "" || IsRelativePath((string)row[2]!), "专辑相对路径无效。");
        var albumIds = Tables("albums").Select(row => (long)row[0]!).ToHashSet();
        var mediaIds = Media.Select(item => item.Id).ToHashSet();
        foreach (var row in Tables("album_media"))
            Require(albumIds.Contains((long)row[0]!) && mediaIds.Contains((long)row[1]!), "合集成员引用无效。");

        ValidateVideoWorks();
        var sequence = Tables("catalog_identity_sequence");
        Require(sequence.Length == 2 && sequence.Select(row => (string)row[0]!).ToHashSet().SetEquals(["source", "media"]) &&
            sequence.All(row => (long)row[1]! >= 0), "媒体库标识序号无效。");
    }

    internal object?[][] Tables(string name) => tables[name];

    public static PortableLibrary Read(string path)
    {
        var data = File.ReadAllBytes(path);
        using var json = JsonDocument.Parse(data);
        Require(json.RootElement.ValueKind == JsonValueKind.Object, "备份必须是 JSON 对象。");
        if (json.RootElement.TryGetProperty("format", out _))
            return Parse(json.RootElement);
        using var legacy = JsonDocument.Parse(PicosmicBackup.NormalizeV1(data));
        return Parse(legacy.RootElement);
    }

    private static PortableLibrary Parse(JsonElement root)
    {
        Require(root.TryGetProperty("format", out var format) && format.ValueKind == JsonValueKind.String &&
            format.GetString() == Format, "无法识别备份格式。");
        Require(root.TryGetProperty("schemaVersion", out var version) && version.ValueKind == JsonValueKind.Number &&
            version.TryGetInt32(out var number) && number == Version, "当前版本不支持该 JSON 备份版本。");
        Require(root.TryGetProperty("exportedAt", out var date) && date.ValueKind == JsonValueKind.String &&
            date.TryGetDateTimeOffset(out _), "备份的导出日期无效。");
        Require(root.TryGetProperty("tables", out var tablesObject) && tablesObject.ValueKind == JsonValueKind.Object,
            "备份缺少媒体库表。");
        var names = tablesObject.EnumerateObject().Select(property => property.Name).ToArray();
        Require(names.Length == Schema.Length && names.ToHashSet(StringComparer.Ordinal).SetEquals(Schema.Select(table => table.Name)),
            "备份中的媒体库表不完整或重复。");
        var tables = new Dictionary<string, object?[][]>(StringComparer.Ordinal);
        foreach (var table in Schema)
        {
            var rows = tablesObject.GetProperty(table.Name);
            Require(rows.ValueKind == JsonValueKind.Array, $"备份表 {table.Name} 内容无效。");
            tables.Add(table.Name, rows.EnumerateArray().Select(row => DecodeRow(table, row)).ToArray());
        }
        var result = new PortableLibrary(tables);
        if (root.TryGetProperty("photoCorrections", out var photos) && photos.ValueKind != JsonValueKind.Null)
        {
            Require(photos.ValueKind == JsonValueKind.Object, "照片修正格式无效。");
            var images = result.Media.Where(m => m.Kind == MediaKind.Image).Select(m => m.Id).ToHashSet();
            foreach (var pair in photos.EnumerateObject())
            {
                var json = pair.Value.GetRawText();
                Require(long.TryParse(pair.Name, out var id) && pair.Name == id.ToString() && images.Contains(id) &&
                    result.PhotoCorrections.TryAdd(id, json), "照片修正引用无效。");
                PhotoCorrection.Parse(json);
            }
        }
        return result;
    }

    private static object?[] DecodeRow(PortableTable table, JsonElement row)
    {
        Require(row.ValueKind == JsonValueKind.Array && row.GetArrayLength() == table.Cells.Length,
            $"备份表 {table.Name} 的记录字段数无效。");
        return row.EnumerateArray().Select((value, index) => DecodeCell(value, table.Cells[index], table.Name)).ToArray();
    }

    private static object? DecodeCell(JsonElement value, PortableCell type, string table)
    {
        if (value.ValueKind == JsonValueKind.Null && type is (PortableCell.NullableNumber or PortableCell.NullableText))
            return null;
        if (value.ValueKind == JsonValueKind.Number && type is (PortableCell.Number or PortableCell.NullableNumber) &&
            value.TryGetInt64(out var number))
            return number;
        if (value.ValueKind == JsonValueKind.String && type is (PortableCell.Text or PortableCell.NullableText) &&
            value.GetString() is { } text && !text.Contains('\0'))
            return text;
        throw new InvalidDataException($"备份表 {table} 的记录值无效。");
    }

    private void EnsureIdentifiers(params string[] names)
    {
        foreach (var name in names)
        {
            var seen = new HashSet<long>();
            foreach (var row in Tables(name))
            {
                var id = (long)row[0]!;
                Require(id > 0 && seen.Add(id), $"备份表 {name} 的标识重复或无效。");
            }
        }
    }

    private static bool IsRelativePath(string path)
    {
        // Archive paths use only / as a separator. The local resolver separately checks Windows filename constraints.
        return path.Split('/').All(part => part is not ("" or "." or ".."));
    }

    private void ValidateVideoWorks()
    {
        var media = Media.ToDictionary(item => item.Id);
        var works = Tables("video_works");
        var workIds = works.Select(row => (long)row[0]!).ToHashSet();
        var images = Tables("video_work_images").ToLookup(row => (long)row[0]!);
        Require(images.All(group => workIds.Contains(group.Key)), "图片引用了不存在的视频作品。");
        foreach (var row in works)
        {
            var id = (long)row[0]!;
            var video = media.GetValueOrDefault(id);
            Require(video is { Kind: MediaKind.Video } && (string)row[1]! is "complete" or "compact",
                "视频作品的主影片或结构无效。");
            var entries = images[id];
            foreach (var entry in entries)
            {
                var image = media.GetValueOrDefault((long)entry[4]!);
                Require(image is { Kind: MediaKind.Image } && image.SourceId == video!.SourceId &&
                    (string)entry[1]! is "sample" or "cover" or "photo", "视频作品的图片关联无效。");
            }
            var compact = (string)row[1]! == "compact";
            var root = SourceRename.SplitPath(video!.RelativePath).Parent;
            bool IsRootImage(object?[] entry) => compact &&
                SourceRename.SplitPath(media[(long)entry[4]!].RelativePath).Parent == root;

            var sets = entries.Where(entry => (string)entry[1]! != "sample").GroupBy(entry => (long)entry[2]!).ToArray();
            var coverOnly = compact && entries.Count() == 1 &&
                entries.Any(entry => (string)entry[1]! == "sample" && IsRootImage(entry));
            Require(coverOnly || (sets.Length > 0 &&
                sets.All(set => set.Any(entry => (string)entry[1]! == "photo") &&
                    set.Where(entry => (string)entry[1]! == "photo").All(entry =>
                        media[(long)entry[4]!].RelativePath.Contains('/') || IsRootImage(entry)))),
                "视频作品的样张或图册无效。");
            var photos = entries.Where(entry => (string)entry[1]! == "photo").ToArray();
            var rootPhotos = photos.Where(IsRootImage).ToArray();
            if (rootPhotos.Length > 0)
            {
                var sameSet = photos.Where(photo => (long)photo[2]! == (long)rootPhotos[0][2]!);
                Require(rootPhotos.Length > 1 && rootPhotos.SequenceEqual(sameSet),
                    "同层图片册必须含有至少两张同层图片。");
            }
        }
    }

    private static void Require(bool condition, string message)
    {
        if (!condition)
            throw new InvalidDataException(message);
    }

    internal static byte[] Encode(Dictionary<string, object?[][]> tables,
        Dictionary<long, JsonElement>? photoCorrections = null) => JsonSerializer.SerializeToUtf8Bytes(
        new { format = Format, schemaVersion = Version, exportedAt = DateTimeOffset.UtcNow, tables, photoCorrections }, JsonOptions);

    internal static void WriteAtomic(string destination, byte[] data, bool overwrite = true)
    {
        var folder = Path.GetDirectoryName(Path.GetFullPath(destination))!;
        var temporary = Path.Combine(folder, $".ipreview-{Guid.NewGuid():N}.tmp");
        try
        {
            using (var output = new FileStream(temporary, FileMode.CreateNew, FileAccess.Write, FileShare.None))
            {
                output.Write(data);
                output.Flush(flushToDisk: true);
            }
            File.Move(temporary, destination, overwrite);
        }
        finally
        {
            File.Delete(temporary);
        }
    }

    private const string SnapshotNameFormat = "'ipreview-'yyyy-MM-dd'T'HHmmssfff'Z.json'";
    private const string LegacySnapshotNameFormat = "'ipreview-'yyyy-MM-dd'.json'";

    internal static string SnapshotName(DateTimeOffset instant) =>
        instant.UtcDateTime.ToString(SnapshotNameFormat, CultureInfo.InvariantCulture);

    internal static DateTimeOffset? LastSnapshotWrite(string directory) =>
        Snapshots(directory).Select(entry => (DateTimeOffset?)File.GetLastWriteTimeUtc(entry.Path)).Max();

    internal static void WriteScheduled(string directory, byte[] data, DateTimeOffset now)
    {
        var snapshot = Path.Combine(directory, SnapshotName(now));
        WriteAtomic(snapshot, data, overwrite: false);
        try
        {
            WriteAtomic(Path.Combine(directory, "ipreview-latest.json"), data);
        }
        catch
        {
            File.Delete(snapshot);
            throw;
        }
    }

    internal static void PruneHistory(string directory)
    {
        var oldest = Snapshots(directory).OrderByDescending(entry => entry.Instant)
            .Skip(7).Select(entry => entry.Path).ToArray();
        foreach (var old in oldest)
            File.Delete(old);
    }

    private static IEnumerable<(string Path, DateTime Instant)> Snapshots(string directory)
    {
        foreach (var path in Directory.EnumerateFiles(directory, "ipreview-*.json"))
        {
            var name = Path.GetFileName(path);
            if (DateTime.TryParseExact(name, SnapshotNameFormat, CultureInfo.InvariantCulture,
                DateTimeStyles.AssumeUniversal | DateTimeStyles.AdjustToUniversal, out var timestamp))
                yield return (path, timestamp);
            else if (DateOnly.TryParseExact(name, LegacySnapshotNameFormat, CultureInfo.InvariantCulture,
                DateTimeStyles.None, out var day))
                yield return (path, day.ToDateTime(TimeOnly.MinValue, DateTimeKind.Local).ToUniversalTime());
        }
    }
}
