namespace IPreview;

internal sealed partial class Catalog
{
    internal static IReadOnlyList<string> ReadWorkspaceSourcePaths(string file)
    {
        var schema = ReadSchemaResource("verify-catalog.sql");
        try
        {
            using var existing = new Sqlite(file, readOnly: true);
            return existing.InTransaction(() =>
            {
                if (ReadCatalogVersion(existing, file, schema) == 0 ||
                    !existing.Query("PRAGMA quick_check;", row => row.Text(0)).SequenceEqual(["ok"]))
                    throw new CatalogCompatibilityException(file, "此文件不是完整的 iPreview 资料库。");
                return (IReadOnlyList<string>)existing.Query("SELECT path FROM sources;", row => row.Text(0));
            }, write: false);
        }
        catch (Sqlite.Failure error) when (error.IsIncompatible)
        {
            throw new CatalogCompatibilityException(file, error.Message);
        }
    }

    internal IReadOnlyList<string> WorkspaceSourcePaths() =>
        database.Query("SELECT path FROM sources;", row => row.Text(0));

    internal void CopyWorkspaceTo(string destination, CancellationToken cancellation)
    {
        if (ReadPendingRename() is not null)
            throw new IOException("请先处理待恢复的媒体重命名，再迁移工作区。");
        var settings = new[] { BackupSettingsFile, LegacyBackupSettingsFile, DistrictFileName, DisabledDistrictFileName };
        foreach (var name in settings)
            WorkspaceStore.CopyOwnedEntry(Path.Combine(dataDirectory, name), Path.Combine(destination, name), directory: false, cancellation);
        foreach (var name in new[] { FileMetadataHistory.Mp3OriginalsDirectory, FileMetadataHistory.MediaOriginalsDirectory, "Photo Originals" })
            WorkspaceStore.CopyOwnedEntry(Path.Combine(dataDirectory, name), Path.Combine(destination, name), directory: true, cancellation);

        cancellation.ThrowIfCancellationRequested();
        SaveCompatibilityBackup(GetCatalogPath(dataDirectory), GetCatalogPath(destination));
    }
}
