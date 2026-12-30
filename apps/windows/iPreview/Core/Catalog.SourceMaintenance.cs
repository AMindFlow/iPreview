namespace IPreview;

internal sealed record SourceReconnectPlan(Source Source, string Directory, int MatchingCount,
    IReadOnlyList<string> MissingPaths, HashSet<string> ScannedPaths, string RootIdentity, long Version);

internal sealed record PhotoReferences(int Corrections,int Faces,int Originals)
{
    public override string ToString() => $"同时移除 {Corrections} 条照片修正、{Faces} 项人脸归属和 {Originals} 条原件恢复记录。已备份的原件文件保留。";
}

internal sealed record SourceCleanupPlan(Source Source, IReadOnlyList<string> Paths, int CollectionReferences,
    int CoverReferences, int VideoWorkReferences, PhotoReferences Photos, IReadOnlyList<long> MediaIds, string RootIdentity, long Version);

internal sealed class SourceMaintenanceChangedException() :
    InvalidOperationException("媒体源或索引在确认期间已发生变化。请重新检查目标和受影响的条目。");

internal sealed partial class Catalog
{
    public async Task<SourceReconnectPlan> PreviewReconnectAsync(Source source, string selected, CancellationToken token)
    {
        var version = DataVersion;
        var directory = Path.TrimEndingDirectorySeparator(Path.GetFullPath(selected));
        var target = source with { Path = directory, Available = true };
        CheckReconnectRoot(source, target);
        var (scan, identity) = await Task.Run(() => InspectCompleteDirectory(target), token);
        token.ThrowIfCancellationRequested();
        EnsureCurrentScan(version);
        CheckReconnectRoot(source, target);
        var paths = scan.Entries.Select(item => item.RelativePath).ToHashSet(StringComparer.Ordinal);
        var indexed = IndexedPaths(source.Id);
        var missing = indexed.Where(item => !paths.Contains(item.Path)).Select(item => item.Path).ToArray();
        return new(source, directory, indexed.Count - missing.Length, missing, paths, identity, version);
    }

    public async Task<SourceScanSummary> ReconnectAsync(SourceReconnectPlan plan, CancellationToken token)
    {
        var target = plan.Source with { Path = plan.Directory, Available = true };
        var (scan, identity) = await Task.Run(() => InspectCompleteDirectory(target), token);
        token.ThrowIfCancellationRequested();
        if (identity != plan.RootIdentity || !plan.ScannedPaths.SetEquals(scan.Entries.Select(entry => entry.RelativePath)))
            throw new SourceMaintenanceChangedException();
        database.InTransaction(() =>
        {
            EnsureCurrentScan(plan.Version);
            CheckReconnectRoot(plan.Source, target);
            using var root = SourceRename.Open(target, "", isDirectory: true, forRename: false, pinDirectory: true);
            var indexed = IndexedPaths(plan.Source.Id);
            var missing = indexed.Where(item => !plan.ScannedPaths.Contains(item.Path)).Select(item => item.Path).ToArray();
            if (SourceRename.Identity(root) != plan.RootIdentity || indexed.Count - missing.Length != plan.MatchingCount ||
                !missing.SequenceEqual(plan.MissingPaths))
                throw new SourceMaintenanceChangedException();
            database.Execute("UPDATE sources SET path = ? WHERE id = ?;", plan.Directory, plan.Source.Id);
            ReplaceScan(plan.Source.Id, scan.Entries);
        });
        return scan.Summary;
    }

    internal PhotoReferences CountPhotoReferences(long source, HashSet<long>? ids = null)
    {
        int Count(string sql) => database.Query(sql, r => r.Number(0), source).Count(id => ids == null || ids.Contains(id));
        return new(Count("SELECT media_id FROM photo_index JOIN media ON media.id=media_id WHERE source_id=? AND corrections IS NOT NULL"),
            Count("SELECT media_id FROM photo_faces JOIN media ON media.id=media_id WHERE source_id=?"),
            Count("SELECT media_id FROM photo_originals JOIN media ON media.id=media_id WHERE source_id=?"));
    }

    public async Task<SourceCleanupPlan> PreviewCleanupAsync(Source source, CancellationToken token) =>
        (await InspectCleanupAsync(source, token)).Plan;

    private async Task<(SourceCleanupPlan Plan, SourceScan Scan)> InspectCleanupAsync(Source source, CancellationToken token)
    {
        var version = DataVersion;
        if (!source.Available)
            throw new IOException("媒体源当前离线。请重连后再清理失效索引。");
        CheckRegisteredSource(source);
        var indexed = IndexedPaths(source.Id);
        var (missing, identity, scan) = await Task.Run(() =>
        {
            var (scan, identity) = InspectCompleteDirectory(source);
            var scanned = scan.Entries.Select(entry => entry.RelativePath).ToHashSet(StringComparer.Ordinal);
            var missing = indexed.Where(item => !scanned.Contains(item.Path) && IsMissing(source, item.Path)).ToArray();
            if (RootIdentity(source) != identity)
                throw new SourceMaintenanceChangedException();
            return (missing, identity, scan);
        }, token);
        token.ThrowIfCancellationRequested();
        EnsureCurrentScan(version);
        CheckRegisteredSource(source);
        var ids = missing.Select(item => item.Id).ToHashSet();
        var collectionReferences = ReferenceCount("""
            SELECT album_media.media_id FROM album_media JOIN media ON media.id = album_media.media_id
            WHERE media.source_id = ?;
            """, source.Id, ids);
        var coverReferences = ReferenceCount("""
            SELECT cover.media_id FROM source_album_cover_media AS cover JOIN media ON media.id = cover.media_id
            WHERE media.source_id = ?;
            """, source.Id, ids);
        var retainedWorkImages = new HashSet<(string Video, string Photo, VideoWorkImageRole Role)>();
        foreach (var entry in scan.Entries)
            if (entry.VideoWork is VideoWorkMembership.Image image)
                retainedWorkImages.Add((image.VideoPath, entry.RelativePath, image.Role));
        var workReferences = database.Query("""
            SELECT video.relative_path, photo.relative_path, image.role FROM video_work_images AS image
            JOIN media AS video ON video.id = image.video_id JOIN media AS photo ON photo.id = image.media_id
            WHERE video.source_id = ?;
            """, row => (row.Text(0), row.Text(1), Enum.Parse<VideoWorkImageRole>(row.Text(2), ignoreCase: true)), source.Id)
            .Count(reference => !retainedWorkImages.Contains(reference));
        return (new(source, missing.Select(item => item.Path).ToArray(), collectionReferences, coverReferences, workReferences, CountPhotoReferences(source.Id, ids),
            missing.Select(item => item.Id).ToArray(), identity, version), scan);
    }

    public async Task CleanMissingAsync(SourceCleanupPlan plan, CancellationToken token)
    {
        var (latest, scan) = await InspectCleanupAsync(plan.Source, token);
        token.ThrowIfCancellationRequested();
        if (plan.Version != latest.Version || plan.RootIdentity != latest.RootIdentity ||
            plan.CollectionReferences != latest.CollectionReferences || plan.CoverReferences != latest.CoverReferences ||
            plan.VideoWorkReferences != latest.VideoWorkReferences || plan.Photos != latest.Photos ||
            !plan.MediaIds.SequenceEqual(latest.MediaIds) || !plan.Paths.SequenceEqual(latest.Paths))
            throw new SourceMaintenanceChangedException();
        database.InTransaction(() =>
        {
            EnsureCurrentScan(plan.Version);
            CheckRegisteredSource(plan.Source);
            using var root = SourceRename.Open(plan.Source, "", isDirectory: true, forRename: false, pinDirectory: true);
            if (SourceRename.Identity(root) != plan.RootIdentity)
                throw new SourceMaintenanceChangedException();
            foreach (var path in plan.Paths)
                if (!IsMissing(plan.Source, path))
                    throw new SourceMaintenanceChangedException();
            ReplaceScan(plan.Source.Id, scan.Entries);
            foreach (var id in plan.MediaIds)
            {
                database.Execute("DELETE FROM album_media WHERE media_id = ?;", id);
                database.Execute("DELETE FROM source_album_cover_media WHERE media_id = ?;", id);
                database.Execute("DELETE FROM media WHERE id = ?;", id);
            }
        });
    }

    private List<(long Id, string Path)> IndexedPaths(long source) => database.Query(
        "SELECT id, relative_path FROM media WHERE source_id = ? ORDER BY relative_path;",
        row => (row.Number(0), row.Text(1)), source);

    private int ReferenceCount(string query, long source, HashSet<long> ids) =>
        database.Query(query, row => row.Number(0), source).Count(ids.Contains);

    private void CheckRegisteredSource(Source source)
    {
        if (HasPendingRename(source.Id))
            throw new InvalidOperationException("此媒体源有待恢复的重命名。");
        var row = database.Query("SELECT path, layout FROM sources WHERE id = ?;",
            row => (Path: row.Text(0), Layout: row.Text(1)), source.Id).SingleOrDefault();
        if (row.Path != source.Path || row.Layout != MediaFiles.Store(source.Layout))
            throw new SourceMaintenanceChangedException();
    }

    private void CheckReconnectRoot(Source source, Source target)
    {
        CheckRegisteredSource(source);
        CheckSourcePath(target.Path);
        EnsureImportOutsidePendingRename(target.Path);
        var otherPaths = database.Query("SELECT path FROM sources WHERE id != ?;", row => row.Text(0), source.Id);
        if (otherPaths.Contains(target.Path, StringComparer.OrdinalIgnoreCase))
            throw new InvalidOperationException("这个目录已登记为另一个媒体源。");
    }

    private static (SourceScan Scan, string Identity) InspectCompleteDirectory(Source source)
    {
        var identity = RootIdentity(source);
        var scanned = MediaFiles.ScanSource(source.Path, source.Layout);
        if (scanned.Summary.Issues.FirstOrDefault() is { } issue)
            throw new IOException($"未能完成扫描：{issue.Path}。{issue.Reason}");
        if (RootIdentity(source) != identity)
            throw new SourceMaintenanceChangedException();
        return (scanned, identity);
    }

    private static string RootIdentity(Source source) => SourceRename.Identity(source, "", isDirectory: true);

    private static bool IsMissing(Source source, string relativePath)
    {
        var path = source.Path;
        foreach (var component in relativePath.Split('/'))
        {
            if (component.Length == 0 || component is "." or ".." ||
                component.IndexOfAny(Path.GetInvalidFileNameChars()) >= 0)
                throw new IOException("媒体路径无效。");
            path = Path.Combine(path, component);
            try
            {
                var attributes = File.GetAttributes(path);
                if (component.StartsWith('.') || (attributes & (FileAttributes.ReparsePoint | FileAttributes.Hidden)) != 0)
                    return false;
            }
            catch (Exception error) when (error is FileNotFoundException or DirectoryNotFoundException)
            {
                return true;
            }
        }
        return false;
    }
}
