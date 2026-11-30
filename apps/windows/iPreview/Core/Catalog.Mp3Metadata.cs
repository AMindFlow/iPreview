namespace IPreview;

internal sealed partial class Catalog
{
    internal Mp3MetadataEdit EditMp3Metadata(Media media)
    {
        using var reader = new Sqlite(GetCatalogPath(dataDirectory), readOnly: true);
        RequireIndexedMp3(reader, media);
        return new Mp3MetadataEdit(media);
    }

    internal string? SaveMp3Metadata(Mp3MetadataEdit edit, string title, string artist)
    {
        using var writer = new Sqlite(GetCatalogPath(dataDirectory));
        RequireIndexedMp3(writer, edit.Media);
        return edit.Save(title, artist, dataDirectory, replace => writer.InTransaction(() =>
        {
            RequireIndexedMp3(writer, edit.Media);
            replace();
        }));
    }

    internal List<Mp3MetadataVersion> ReadMp3MetadataHistory(Media media)
    {
        using var reader = new Sqlite(GetCatalogPath(dataDirectory), readOnly: true);
        RequireIndexedMp3(reader, media);
        var versions = Mp3MetadataHistory.Versions(dataDirectory, media);
        if (versions.Count == 0)
            return versions;
        var payload = Mp3MetadataEdit.HistoryPayload(media);
        var matching = versions.FindAll(version => version.AudioPayloadSHA256 == payload);
        return matching.Count > 0 ? matching : throw new IOException("当前文件的音频内容与这条历史记录不一致。");
    }

    internal Mp3MetadataRollback PreviewMp3MetadataRollback(Media media, Mp3MetadataVersion version)
    {
        var edit = EditMp3Metadata(media);
        var history = Mp3MetadataHistory.Versions(dataDirectory, media);
        if (!history.Contains(version))
            throw new IOException("编辑历史已变化。请重新选择要恢复的版本。");
        edit.ValidateOriginal(version, dataDirectory);
        return new(edit, version, history, Mp3MetadataHistory.Bundle(dataDirectory, media, version.Id));
    }

    internal string? RollbackMp3Metadata(Mp3MetadataRollback plan)
    {
        using var writer = new Sqlite(GetCatalogPath(dataDirectory));
        var (edit, version, _, _) = plan;
        RequireIndexedMp3(writer, edit.Media);
        ValidateMp3Rollback(plan);
        return edit.Save(version.BeforeTitle, version.BeforeArtist, dataDirectory, replace => writer.InTransaction(() =>
        {
            RequireIndexedMp3(writer, edit.Media);
            ValidateMp3Rollback(plan);
            replace();
        }), restores: version.Id);
    }

    private void ValidateMp3Rollback(Mp3MetadataRollback plan)
    {
        var history = Mp3MetadataHistory.Versions(dataDirectory, plan.Edit.Media);
        if (!history.SequenceEqual(plan.History))
            throw new IOException("编辑历史已变化。请重新选择要恢复的版本。");
        plan.Edit.ValidateOriginal(plan.Version, dataDirectory);
    }

    private static void RequireIndexedMp3(Sqlite db, Media media)
    {
        if (db.Query("""
            SELECT 1 FROM media
            JOIN sources ON sources.id = media.source_id
            WHERE media.id = ? AND media.source_id = ? AND media.relative_path COLLATE BINARY = ?
              AND sources.path COLLATE BINARY = ? AND media.kind = 'audio'
              AND media.available = 1 AND sources.available = 1;
            """, _ => true, media.Id, media.Source.Id, media.RelativePath, media.Source.Path).Count == 0)
            throw new IOException("源文件已离线、移动或无法安全读取。");
        if (db.Query("SELECT 1 FROM pending_rename WHERE source_id = ?;", _ => true, media.Source.Id).Count != 0)
            throw new IOException("来源有待恢复的重命名。");
        var path = MediaFiles.OpenPath(media);
        var roots = db.Query("SELECT path FROM sources WHERE id <> ?;", row => row.Text(0), media.Source.Id);
        if (roots.Any(root => Contains(root, path)))
            throw new IOException("此项与另一个已导入的媒体源重叠。");
    }
}
