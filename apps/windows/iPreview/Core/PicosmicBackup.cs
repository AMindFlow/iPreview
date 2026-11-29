using System.Globalization;
using System.Text.Json;

namespace IPreview;

internal static class PicosmicBackup
{
    public static string? FindDefaultDatabase(string localAppData)
    {
        if (!Path.IsPathFullyQualified(localAppData) || localAppData.StartsWith(@"\\", StringComparison.Ordinal))
            return null;

        foreach (var folder in new[] { "picosmic-user-data", "picosmic" })
        {
            var directory = Path.Combine(localAppData, folder, "data");
            if (!MediaFiles.IsLocalRootAvailable(directory))
                continue;
            var file = Path.Combine(directory, "picosmic.sqlite");
            try
            {
                var attributes = File.GetAttributes(file);
                if ((attributes & (FileAttributes.Directory | FileAttributes.ReparsePoint)) == 0)
                    return file;
            }
            catch (IOException) { }
            catch (UnauthorizedAccessException) { }
        }
        return null;
    }

    public static byte[] NormalizeV1(byte[] data)
    {
        try
        {
            using var parsed = JsonDocument.Parse(data);
            return NormalizeV1(parsed.RootElement);
        }
        catch (JsonException error)
        {
            throw new InvalidDataException("picosmic 备份无效：JSON 无法解析。", error);
        }
    }

    private static byte[] NormalizeV1(JsonElement value)
    {
        var document = Object(value, "schemaVersion", "exportedAt", "artists", "collections");
        if (Number(document.GetProperty("schemaVersion")) != 1)
            throw Invalid("仅支持 picosmic 备份 V1");
        var exported = Date(document.GetProperty("exportedAt"));
        var tables = new Dictionary<string, List<object?[]>>
        {
            ["sources"] = [], ["media"] = [], ["albums"] = [], ["album_media"] = [],
            ["source_album_organization"] = [], ["tags"] = [], ["source_album_tags"] = [],
            ["source_album_cover_media"] = [], ["video_works"] = [], ["video_work_images"] = []
        };
        var sourceIds = new HashSet<string>(StringComparer.Ordinal);
        var tagIds = new Dictionary<string, long>(StringComparer.Ordinal);
        var mediaIds = new Dictionary<(string Source, string Album, string Image), long>();

        foreach (var artistValue in List(document.GetProperty("artists")))
        {
            var artist = Object(artistValue, "sourceId", "displayName", "rootBasename", "albums");
            var legacySource = Identifier(artist.GetProperty("sourceId"));
            if (!sourceIds.Add(legacySource))
                throw Invalid("来源 ID 重复");
            var basename = RelativePath(artist.GetProperty("rootBasename"));
            if (basename.Contains('/'))
                throw Invalid("来源应仅含根目录名称");
            var sourceId = (long)tables["sources"].Count + 1;
            tables["sources"].Add([sourceId, basename, "creator", 1, Text(artist.GetProperty("displayName"))]);
            var albums = new HashSet<string>(StringComparer.Ordinal);
            var sourcePaths = new HashSet<string>(StringComparer.Ordinal);

            foreach (var albumValue in List(artist.GetProperty("albums")))
            {
                var album = Object(albumValue, "relativePath", "name", "rating", "favorite", "imageRelativePaths",
                    "tags", "cover");
                var albumPath = RelativePath(album.GetProperty("relativePath"));
                if (!albums.Add(albumPath))
                    throw Invalid("来源专辑路径重复");
                var favorite = album.GetProperty("favorite").ValueKind switch
                {
                    JsonValueKind.True => 1,
                    JsonValueKind.False => 0,
                    _ => throw Invalid("收藏状态无效")
                };
                var albumId = (long)tables["source_album_organization"].Count + 1;
                tables["source_album_organization"].Add([
                    albumId, sourceId, albumPath, favorite, Rating(album.GetProperty("rating")), Text(album.GetProperty("name"))
                ]);
                var albumPrefix = albumPath + "/";
                foreach (var path in Paths(album.GetProperty("imageRelativePaths"), 100_000))
                {
                    if (!path.StartsWith(albumPrefix, StringComparison.Ordinal) || !sourcePaths.Add(path))
                        throw Invalid("图片路径与专辑归属不符或重复");
                    var mediaId = (long)tables["media"].Count + 1;
                    tables["media"].Add([mediaId, sourceId, path, "image", 1]);
                    mediaIds.Add((legacySource, albumPath, path), mediaId);
                }
                var coverPaths = CoverPaths(album.GetProperty("cover"));
                for (var position = 0; position < coverPaths.Length; position++)
                {
                    if (!mediaIds.TryGetValue((legacySource, albumPath, coverPaths[position]), out var mediaId))
                        throw Invalid("封面引用未知图片");
                    tables["source_album_cover_media"].Add([albumId, mediaId, position]);
                }

                var seenTags = new HashSet<long>();
                foreach (var tag in List(album.GetProperty("tags")))
                {
                    var (display, normalized) = SourceAlbumTag.NamesFrom(Text(tag));
                    if (normalized.Length == 0)
                        throw Invalid("标签名称无效");
                    if (!tagIds.TryGetValue(normalized, out var tagId))
                    {
                        tagId = (long)tagIds.Count + 1;
                        tagIds.Add(normalized, tagId);
                        tables["tags"].Add([tagId, display, normalized]);
                    }
                    if (!seenTags.Add(tagId))
                        throw Invalid("专辑标签重复");
                    tables["source_album_tags"].Add([albumId, tagId]);
                }
            }
        }

        var collections = new HashSet<string>(StringComparer.Ordinal);
        foreach (var collectionValue in List(document.GetProperty("collections")))
        {
            var collection = Object(collectionValue, "id", "name", "items");
            if (!collections.Add(Identifier(collection.GetProperty("id"))))
                throw Invalid("合集 ID 重复");
            var collectionId = (long)collections.Count;
            tables["albums"].Add([collectionId, Text(collection.GetProperty("name"))]);
            var seen = new HashSet<long>();
            var position = 0;
            foreach (var itemValue in List(collection.GetProperty("items")))
            {
                var item = Object(itemValue, "sourceId", "albumRelativePath", "imageRelativePath", "position");
                var reference = (Identifier(item.GetProperty("sourceId")), RelativePath(item.GetProperty("albumRelativePath")),
                    RelativePath(item.GetProperty("imageRelativePath")));
                if (Number(item.GetProperty("position")) != position || !mediaIds.TryGetValue(reference, out var mediaId) ||
                    !seen.Add(mediaId))
                    throw Invalid("合集条目顺序或图片引用无效");
                tables["album_media"].Add([collectionId, mediaId, position++]);
            }
        }
        tables["catalog_identity_sequence"] = [["source", (long)sourceIds.Count], ["media", (long)mediaIds.Count]];
        return JsonSerializer.SerializeToUtf8Bytes(new { format = "ipreview-library", schemaVersion = 1, exportedAt = exported, tables });
    }

    private static JsonElement Object(JsonElement value, params string[] required)
    {
        if (value.ValueKind != JsonValueKind.Object)
            throw Invalid("对象字段无效");
        var fields = value.EnumerateObject().Select(property => property.Name).ToArray();
        if (fields.Length != required.Length || !fields.ToHashSet(StringComparer.Ordinal).SetEquals(required))
            throw Invalid("字段缺失或包含未知字段");
        return value;
    }

    private static JsonElement.ArrayEnumerator List(JsonElement value) => value.ValueKind == JsonValueKind.Array
        ? value.EnumerateArray() : throw Invalid("条目列表无效");

    private static string Text(JsonElement value)
    {
        if (value.ValueKind != JsonValueKind.String || value.GetString() is not { } result ||
            string.IsNullOrWhiteSpace(result) || result.Contains('\0'))
            throw Invalid("文本字段无效");
        return result;
    }

    private static string Identifier(JsonElement value)
    {
        var text = Text(value);
        return text.Length <= 200 ? text : throw Invalid("标识过长");
    }

    private static double Number(JsonElement value) => value.ValueKind == JsonValueKind.Number &&
        value.TryGetDouble(out var result) && double.IsFinite(result) ? result : throw Invalid("数字字段无效");

    private static int? Rating(JsonElement value)
    {
        if (value.ValueKind == JsonValueKind.Null)
            return null;
        var stars = Number(value);
        var half = stars * 2;
        if (stars is < 0 or > 5 || half != Math.Truncate(half))
            throw Invalid("评分须为 0 至 5 星、以半星递增");
        return (int)half;
    }

    private static string Date(JsonElement value)
    {
        if (value.ValueKind != JsonValueKind.String || !value.TryGetDateTimeOffset(out var date))
            throw Invalid("导出日期无效");
        return date.UtcDateTime.ToString("yyyy-MM-dd'T'HH:mm:ss.fff'Z'", CultureInfo.InvariantCulture);
    }

    private static string RelativePath(JsonElement value)
    {
        var path = Text(value);
        var drivePrefix = path.Length >= 2 && char.IsAsciiLetter(path[0]) && path[1] == ':';
        if (path.Contains('\\') || drivePrefix || path.Split('/').Any(part => part is "" or "." or ".."))
            throw Invalid("路径必须为安全的相对路径");
        return path;
    }

    private static string[] Paths(JsonElement value, int maximum)
    {
        if (value.ValueKind != JsonValueKind.Array || value.GetArrayLength() > maximum)
            throw Invalid("图片列表无效或数量超过限制");
        var paths = value.EnumerateArray().Select(RelativePath).ToArray();
        if (paths.ToHashSet(StringComparer.Ordinal).Count != paths.Length)
            throw Invalid("图片路径重复");
        return paths;
    }

    private static string[] CoverPaths(JsonElement value)
    {
        var cover = Object(value, "mode", "imageRelativePaths");
        var paths = Paths(cover.GetProperty("imageRelativePaths"), 4);
        return (Text(cover.GetProperty("mode")), paths.Length) switch
        {
            ("natural", 0) or ("single", 1) or ("collage", >= 2 and <= 4) => paths,
            _ => throw Invalid("封面模式与图片数量不符")
        };
    }

    private static InvalidDataException Invalid(string reason) => new($"picosmic 备份无效：{reason}。");
}
