namespace IPreview;

internal sealed partial class Catalog
{
    private List<IndexedVideoWork> ReadVideoWorks(List<Media> media)
    {
        var works = database.Query("SELECT video_id, structure FROM video_works ORDER BY video_id;",
            row => (Id: row.Number(0), Structure: DecodeStructure(row.Text(1))));
        if (works.Count == 0)
            return [];

        var byVideoId = works.ToDictionary(work => work.Id, work => work.Structure);
        var roots = media.Where(item => byVideoId.ContainsKey(item.Id)).Select(item =>
            new SourceAlbumKey(item.Source.Id, IndexedVideoWork.AlbumPath(item.RelativePath, byVideoId[item.Id]))).ToHashSet();
        for (var i = 0; i < media.Count; i++)
        {
            var item = media[i];
            var work = new SourceAlbumKey(item.Source.Id, item.RelativePath).ContainingWork(roots);
            if (work is { } root)
                media[i] = item with { WorkAlbumPath = root.RelativePath };
        }

        var mediaById = media.ToDictionary(item => item.Id);
        var images = database.Query("""
            SELECT video_id, media_id, role, set_position
            FROM video_work_images ORDER BY set_position, position;
            """, row => (Video: row.Number(0), Media: mediaById[row.Number(1)], Role: row.Text(2), Set: row.Number(3)))
            .ToLookup(image => image.Video);
        return works.Select(work =>
        {
            var video = mediaById[work.Id];
            var root = IndexedVideoWork.AlbumPath(video.RelativePath, work.Structure);
            var entries = images[work.Id];
            var samples = entries.Where(image => image.Role == "sample").Select(image => image.Media).ToArray();
            var books = entries.Where(image => image.Role != "sample").GroupBy(image => image.Set).ToArray();
            // Older compact works recorded their one root image as a sample.
            var legacyCover = work.Structure == VideoWorkStructure.Compact && books.Length == 1 &&
                samples.Length == 1 && samples[0].ParentRelativePath == root ? samples[0] : null;
            var photoSets = books.Select(book =>
            {
                var photos = book.Where(image => image.Role == "photo").Select(image => image.Media).ToArray();
                var parent = photos[0].ParentRelativePath;
                var title = parent == root ? "同层图片" : SourceRename.SplitPath(parent).Leaf;
                return new IndexedVideoPhotoSet(title, book.FirstOrDefault(image => image.Role == "cover").Media ?? legacyCover,
                    photos);
            }).ToArray();
            return new IndexedVideoWork(video, work.Structure, samples, photoSets);
        }).ToList();
    }

    private HashSet<SourceAlbumKey> ReadWorkAlbumRoots(long source) => ReadIndexedWorkRoots(source)
        .Select(work => new SourceAlbumKey(source, work.Root)).ToHashSet();

    private List<(long Video, string Root)> ReadIndexedWorkRoots(long source) => database.Query("""
        SELECT video_works.video_id, media.relative_path, video_works.structure FROM video_works
        JOIN media ON media.id = video_works.video_id WHERE media.source_id = ?;
        """, row => (row.Number(0), IndexedVideoWork.AlbumPath(row.Text(1), DecodeStructure(row.Text(2)))), source);

    private static VideoWorkStructure DecodeStructure(string value) => value switch
    {
        "complete" => VideoWorkStructure.Complete,
        "compact" => VideoWorkStructure.Compact,
        _ => throw new InvalidDataException("无法识别视频作品结构。")
    };

    private static bool WorkHasScanIssue(string root, IReadOnlyList<SourceScanIssue> issues) =>
        issues.Any(issue => InScanSubtree(root, issue.Path) || InScanSubtree(issue.Path, root));

    private void ReplaceVideoWorks(long source, List<ScannedMedia> files, IReadOnlyList<SourceScanIssue>? issues,
        IReadOnlyList<(long Video, string Root)> previousWorks)
    {
        var retainedRoots = new List<string>();
        if (issues is not { Count: > 0 })
            database.Execute("DELETE FROM video_works WHERE video_id IN (SELECT id FROM media WHERE source_id = ?);", source);
        else
        {
            foreach (var work in previousWorks)
            {
                if (WorkHasScanIssue(work.Root, issues))
                    retainedRoots.Add(work.Root);
                else
                    database.Execute("DELETE FROM video_works WHERE video_id = ?;", work.Video);
            }
        }

        var refreshedVideos = new HashSet<string>(StringComparer.Ordinal);
        foreach (var file in files.Where(file => file.VideoWork is VideoWorkMembership.Video))
        {
            var work = (VideoWorkMembership.Video)file.VideoWork!;
            if (issues is { Count: > 0 })
            {
                var root = IndexedVideoWork.AlbumPath(file.RelativePath, work.Structure);
                if (WorkHasScanIssue(root, issues) || retainedRoots.Any(retained => InScanSubtree(root, retained)))
                    continue;
                refreshedVideos.Add(file.RelativePath);
            }
            database.Execute("""
                INSERT INTO video_works (video_id, structure)
                SELECT id, ? FROM media WHERE source_id = ? AND relative_path = ?;
                """, work.Structure == VideoWorkStructure.Complete ? "complete" : "compact", source, file.RelativePath);
        }
        foreach (var file in files.Where(file => file.VideoWork is VideoWorkMembership.Image))
        {
            var image = (VideoWorkMembership.Image)file.VideoWork!;
            if (issues is { Count: > 0 } && !refreshedVideos.Contains(image.VideoPath))
                continue;
            database.Execute("""
                INSERT INTO video_work_images (video_id, media_id, role, set_position, position)
                SELECT video.id, image.id, ?, ?, ? FROM media AS video JOIN media AS image USING (source_id)
                WHERE video.source_id = ? AND video.relative_path = ? AND image.relative_path = ?;
                """, image.Role.ToString().ToLowerInvariant(), image.Set, image.Position, source, image.VideoPath, file.RelativePath);
        }
    }
}
