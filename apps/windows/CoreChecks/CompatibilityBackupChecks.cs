using IPreview;

internal static class CompatibilityBackupChecks
{
    public static void Run(string work)
    {
        var directory = Directory.CreateDirectory(Path.Combine(work, "compatibility-backup")).FullName;
        var file = Catalog.GetCatalogPath(directory);
        using var old = new Sqlite(file);
        foreach (var version in new[] { 0, 5, 7, 99 })
        {
            old.ExecuteScript($"CREATE TABLE IF NOT EXISTS old_schema (name TEXT); PRAGMA user_version = {version};");
            var before = ReadOpenDatabase(file);
            var mtime = File.GetLastWriteTimeUtc(file);
            Reject<CatalogCompatibilityException>(() => new Catalog(directory).Dispose());
            Require(ReadOpenDatabase(file).SequenceEqual(before) && File.GetLastWriteTimeUtc(file) == mtime,
                "incompatible startup does not change old bytes or modification time");
        }

        old.ExecuteScript("""
            PRAGMA journal_mode = WAL;
            PRAGMA wal_autocheckpoint = 0;
            INSERT INTO old_schema VALUES ('WAL-only record');
            """);
        var original = ReadOpenDatabase(file);
        var target = Path.Combine(work, "sqlite-backup.sqlite3");
        Catalog.SaveCompatibilityBackup(file, target);
        using var snapshot = new Sqlite(target, readOnly: true);
        Require(snapshot.Query("SELECT name FROM old_schema;", row => row.Text(0)).SequenceEqual(["WAL-only record"]),
            "the read-only copy includes committed WAL data");
        Require(ReadOpenDatabase(file).SequenceEqual(original), "SQLite backup leaves the original unchanged");
        Reject<IOException>(() => Catalog.SaveCompatibilityBackup(file, target));

        var broken = Path.Combine(work, "broken.sqlite3");
        File.WriteAllText(broken, "not SQLite");
        var failed = Path.Combine(work, "failed-backup.sqlite3");
        Reject<InvalidOperationException>(() => Catalog.SaveCompatibilityBackup(broken, failed));
        Require(!File.Exists(failed), "a corrupt source does not leave a published backup");
    }

    private static byte[] ReadOpenDatabase(string path)
    {
        using var source = File.Open(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite);
        using var bytes = new MemoryStream();
        source.CopyTo(bytes);
        return bytes.ToArray();
    }

    private static void Reject<T>(Action operation) where T : Exception
    {
        try
        {
            operation();
        }
        catch (T)
        {
            return;
        }
        throw new InvalidOperationException($"Expected {typeof(T).Name}.");
    }

    private static void Require(bool condition, string message)
    {
        if (!condition)
            throw new InvalidOperationException("Compatibility backup check: " + message);
    }
}
