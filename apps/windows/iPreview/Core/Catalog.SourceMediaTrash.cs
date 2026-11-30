namespace IPreview;

internal sealed record SourceMediaTrashTarget(Media Media, string Path, string Identity);

internal sealed partial class Catalog
{
    public SourceMediaTrashTarget PrepareMediaTrash(Media item) =>
        database.InTransaction(() => CheckMediaTrashTarget(item), write: false);

    public void TrashMedia(SourceMediaTrashTarget target, nint owner)
    {
        var recycled = false;
        try
        {
            database.InTransaction(() =>
            {
                var item = target.Media;
                var current = CheckMediaTrashTarget(item);
                if (current.Identity != target.Identity)
                    throw new IOException("所选文件已发生变化，请核对后重试。");

                using var parent = SourceRename.OpenParent(item.Source, item.RelativePath);
                using var file = SourceRename.Open(item.Source, item.RelativePath, isDirectory: false, forRename: false);
                if (SourceRename.Identity(file) != target.Identity)
                    throw new IOException("所选文件已发生变化，请核对后重试。");

                MediaRecycleBin.Recycle(current.Path, owner, () =>
                {
                    SourceRename.AssertPath(parent, item.Source, item.ParentRelativePath, isDirectory: true);
                    SourceRename.AssertPath(file, item.Source, item.RelativePath, isDirectory: false);
                    return SourceRename.Identity(item.Source, item.RelativePath, isDirectory: false) == target.Identity;
                });
                recycled = true;
                database.Execute("UPDATE media SET available = 0 WHERE id = ?;", item.Id);
            });
        }
        catch (Sqlite.Failure error) when (recycled)
        {
            throw new IOException($"文件已移到回收站，索引更新失败。可将文件恢复到「{target.Path}」后重新扫描。", error);
        }
    }

    private SourceMediaTrashTarget CheckMediaTrashTarget(Media item)
    {
        if (HasPendingRename(item.Source.Id))
            throw new InvalidOperationException("此媒体源有待恢复的重命名。");
        if (database.Query("""
            SELECT 1 FROM media JOIN sources ON sources.id = media.source_id
            WHERE media.id = ? AND media.source_id = ? AND media.relative_path = ? AND sources.path = ?
            AND media.available = 1 AND sources.available = 1;
            """, _ => true, item.Id, item.Source.Id, item.RelativePath, item.Source.Path).Count == 0)
            throw new IOException("所选文件已发生变化，请核对后重试。");

        var path = MediaFiles.OpenPath(item);
        if (database.Query("SELECT path FROM sources WHERE id <> ?;", row => row.Text(0), item.Source.Id)
            .Any(root => PathsOverlap(root, path)))
            throw new IOException("所选文件也属于另一个已登记来源。");
        if (new DriveInfo(System.IO.Path.GetPathRoot(path)!).DriveType != DriveType.Fixed)
            throw new IOException("此磁盘无法安全使用系统回收站。");
        SourceRename.RequireStableIdentity(item.Source);
        return new(item, path, SourceRename.Identity(item.Source, item.RelativePath, isDirectory: false));
    }
}
