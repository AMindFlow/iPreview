namespace IPreview;

internal sealed partial class Catalog
{
    internal FileMetadataEdit EditFileMetadata(Media media)
    {
        using var reader = new Sqlite(GetCatalogPath(dataDirectory), readOnly: true);
        RequireIndexedMetadata(reader, media);
        return new FileMetadataEdit(media);
    }

    internal string? SaveFileMetadata(FileMetadataEdit edit, string title, string artist)
    {
        using var writer = new Sqlite(GetCatalogPath(dataDirectory));
        RequireIndexedMetadata(writer, edit.Media);
        return edit.Save(title, artist, dataDirectory, replace => writer.InTransaction(() =>
        {
            RequireIndexedMetadata(writer, edit.Media);
            replace();
        }));
    }

    internal List<FileMetadataVersion> ReadFileMetadataHistory(Media media)
    {
        using var reader = new Sqlite(GetCatalogPath(dataDirectory), readOnly: true);
        RequireIndexedMetadata(reader, media);
        var versions = FileMetadataHistory.Versions(dataDirectory, media);
        if (versions.Count == 0)
            return versions;
        var payload = FileMetadataEdit.HistoryPayload(media);
        var matching = versions.FindAll(version => version.AudioPayloadSHA256 == payload);
        return matching.Count > 0 ? matching : throw new IOException("当前媒体内容与这条历史记录不一致。");
    }

    internal FileMetadataRollback PreviewFileMetadataRollback(Media media, FileMetadataVersion version)
    {
        var edit = EditFileMetadata(media);
        var history = FileMetadataHistory.Versions(dataDirectory, media);
        if (!history.Contains(version))
            throw new IOException("编辑历史已变化。请重新选择要恢复的版本。");
        edit.ValidateOriginal(version, dataDirectory);
        return new(edit, version, history, FileMetadataHistory.Bundle(dataDirectory, media, version.Id));
    }

    internal string? RollbackFileMetadata(FileMetadataRollback plan)
    {
        using var writer = new Sqlite(GetCatalogPath(dataDirectory));
        var (edit, version, _, _) = plan;
        RequireIndexedMetadata(writer, edit.Media);
        ValidateFileMetadataRollback(plan);
        return edit.Save(version.BeforeTitle, version.BeforeArtist, dataDirectory, replace => writer.InTransaction(() =>
        {
            RequireIndexedMetadata(writer, edit.Media);
            ValidateFileMetadataRollback(plan);
            replace();
        }), restores: version.Id);
    }

    private void ValidateFileMetadataRollback(FileMetadataRollback plan)
    {
        var history = FileMetadataHistory.Versions(dataDirectory, plan.Edit.Media);
        if (!history.SequenceEqual(plan.History))
            throw new IOException("编辑历史已变化。请重新选择要恢复的版本。");
        plan.Edit.ValidateOriginal(plan.Version, dataDirectory);
    }

    private static void RequireIndexedMetadata(Sqlite db, Media media)
    {
        if (!media.IsImage && FileMetadataEdit.EditableExtension(media) is null)
            throw new IOException("此文件格式不支持写回元信息。");
        if (db.Query("""
            SELECT 1 FROM media
            JOIN sources ON sources.id = media.source_id
            WHERE media.id = ? AND media.source_id = ? AND media.relative_path COLLATE BINARY = ?
              AND sources.path COLLATE BINARY = ? AND media.kind = ?
              AND media.available = 1 AND sources.available = 1;
            """, _ => true, media.Id, media.Source.Id, media.RelativePath, media.Source.Path,
            media.IsImage ? "image" : media.IsAudio ? "audio" : "video").Count == 0)
            throw new IOException("源文件已离线、移动或无法安全读取。");
        if (db.Query("SELECT 1 FROM pending_rename WHERE source_id = ?;", _ => true, media.Source.Id).Count != 0)
            throw new IOException("来源有待恢复的重命名。");
        var path = MediaFiles.OpenPath(media);
        var roots = db.Query("SELECT path FROM sources WHERE id <> ?;", row => row.Text(0), media.Source.Id);
        if (roots.Any(root => Contains(root, path)))
            throw new IOException("此项与另一个已导入的媒体源重叠。");
    }
}
