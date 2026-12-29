using System.Text.Json;

namespace IPreview;

internal sealed partial class Catalog
{
    internal static string? PhotoStamp(Media media)
    {
        try
        {
            using var file = File.OpenRead(MediaFiles.OpenPath(media));
            return $"{SourceRename.Identity(file.SafeFileHandle)}:{file.Length}:{File.GetLastWriteTimeUtc(file.SafeFileHandle).Ticks}";
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return null; }
    }

    private Dictionary<long, (string? Cache, string? Saved)> PhotoRows() =>
        database.Query("SELECT media_id,metadata,corrections FROM photo_index",
            row => (Id: row.Number(0), Cache: row.NullableText(1), Saved: row.NullableText(2)))
            .ToDictionary(r => r.Id, r => (r.Cache, r.Saved));

    internal Task<List<PhotoRecommendation>> Recommendations(List<Media> images, HashSet<long> managed,
        Func<Media, PhotoFields> read, CancellationToken token,
        Func<List<Photo>, Task>? classify = null, IProgress<List<PhotoRecommendation>>? initial = null)
    {
        // Snapshot SQLite on the owning thread. Hover work neither holds the database nor writes to it.
        var rows = PhotoRows();
        var people = People();
        var scans = ScannedFaces();
        return Task.Run(async () =>
        {
            var districts = ActiveDistricts();
            var photos = ReadPhotos(images.Where(m => m.Available && !managed.Contains(m.Id)), read, token, rows, null);
            if (classify != null && photos.Any(p => p.Cache is { Analyzed: false }))
            {
                initial?.Report(PhotoRecommendation.Groups(photos, managed, people, scans, districts));
                await classify(photos);
            }
            return PhotoRecommendation.Groups(photos, managed, people, scans, districts);
        }, token);
    }

    internal List<Photo> IndexPhotos(IEnumerable<Media> images, Func<Media, PhotoFields> read,
        CancellationToken token) => ReadPhotos(images, read, token, PhotoRows(), CachePhoto);

    private void CachePhoto(long id, string stamp, PhotoCache? cache) => database.InTransaction(() =>
    {
        database.Execute("DELETE FROM photo_face_scans WHERE media_id=? AND stamp<>?", id, stamp);
        database.Execute("""
            INSERT INTO photo_index(media_id,metadata) VALUES(?,?)
            ON CONFLICT(media_id) DO UPDATE SET metadata=excluded.metadata
            """, id, cache == null ? null : JsonSerializer.Serialize(cache));
    });

    private static List<Photo> ReadPhotos(IEnumerable<Media> images, Func<Media, PhotoFields> read,
        CancellationToken token, Dictionary<long, (string? Cache, string? Saved)> rows,
        Action<long, string, PhotoCache?>? store)
    {
        List<Photo> result = [];
        foreach (var media in images.Where(m => m.IsImage))
        {
            token.ThrowIfCancellationRequested();
            var row = rows.GetValueOrDefault(media.Id);
            var stamp = PhotoStamp(media);
            PhotoCache? cache = null;
            if (row.Cache != null)
            {
                try { cache = JsonSerializer.Deserialize<PhotoCache>(row.Cache); }
                catch (JsonException) { /* Rebuild automatic metadata without losing corrections. */ }
                if (cache?.Original is not { Taken: not null, Location: not null, Tags: not null, Source: not null })
                    cache = null;
            }
            if (stamp != null && stamp != cache?.Stamp)
            {
                try
                {
                    var original = read(media);
                    if (PhotoStamp(media) != stamp) throw new IOException("照片已变化。");
                    cache = new(stamp, original, false);
                }
                catch (Exception e) when (e is IOException or UnauthorizedAccessException or InvalidDataException)
                {
                    cache = null;
                }
                store?.Invoke(media.Id, stamp, cache);
            }
            result.Add(new(media, stamp, cache, row.Saved));
        }
        return result;
    }

    private void CheckPhoto(Photo photo)
    {
        var m = photo.Media;
        if (PhotoStamp(m) != photo.Stamp || database.Query("""
            SELECT 1 FROM media m JOIN sources s ON s.id=m.source_id LEFT JOIN photo_index i ON i.media_id=m.id
            WHERE m.id=? AND m.source_id=? AND m.relative_path COLLATE BINARY=? AND s.path COLLATE BINARY=?
            AND m.kind='image' AND i.corrections IS ?
            """, _ => true, m.Id, m.Source.Id, m.RelativePath, m.Source.Path, photo.Saved).Count != 1)
            throw new IOException($"{m.FileName} 已变化，请重新打开照片信息。");
    }

    internal void SavePhotos(List<PhotoChange> changes) => database.InTransaction(() =>
    {
        foreach (var change in changes)
        {
            CheckPhoto(change.Before);
            database.Execute("""
                INSERT INTO photo_index(media_id,corrections) VALUES(?,?)
                ON CONFLICT(media_id) DO UPDATE SET corrections=excluded.corrections
                """, change.Id, change.Next);
        }
    });

    internal long PhotoAlbum(string name, List<Photo> results) => database.InTransaction(() =>
    {
        if (string.IsNullOrWhiteSpace(name) || results.Count == 0) throw new IOException("请填写合集名称并选择非空结果。");
        database.Execute("INSERT INTO albums(name) VALUES(?)", name.Trim());
        long id = database.Query("SELECT last_insert_rowid()", r => r.Number(0)).Single();
        for (int i = 0; i < results.Count; i++) InsertAlbumMember(id, results[i].Media.Id, i);
        return id;
    });
}
