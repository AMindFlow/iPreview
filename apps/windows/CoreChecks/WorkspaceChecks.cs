using System.Security.Cryptography;
using IPreview;

internal static class WorkspaceChecks
{
    internal static void Run(string root)
    {
        var work = Directory.CreateDirectory(Path.Combine(root, "workspaces")).FullName;
        string Folder(string name) => Directory.CreateDirectory(Path.Combine(work, name)).FullName;

        var defaultFolder = Path.Combine(work, "default");
        var registry = Path.Combine(work, "registry");
        var installation = Folder("install");
        var store = new WorkspaceStore(defaultFolder, registry, installation);
        Require(store.Read().Last is null && !store.HasDefaultCatalog() && !Directory.Exists(defaultFolder),
            "first launch does not create the default folder before selection");

        using (var legacy = new Catalog(defaultFolder))
            legacy.CreateAlbum("Before 0.4.2");
        Require(store.HasDefaultCatalog(), "an existing default catalog is detected for adoption");
        using var first = store.Open(defaultFolder, allowCreation: false);
        store.Remember(first.Path);
        Require(first.Catalog.Read().Albums.Single().Name == "Before 0.4.2",
            "adoption preserves the old catalog");
        Reject<IOException>(() => store.Open(defaultFolder, allowCreation: false).Dispose());

        var media = Folder("media");
        var sourceFile = Path.Combine(media, "sample.jpg");
        File.WriteAllBytes(sourceFile, [13, 74, 19, 40]);
        var original = SHA256.HashData(File.ReadAllBytes(sourceFile));
        first.Catalog.Import(media, Layout.Flat, [new("sample.jpg", MediaKind.Image)],
            displayName: "First workspace");

        var next = Folder("next");
        using (var second = store.Open(next, allowCreation: true, first))
        {
            second.Catalog.Import(media, Layout.Flat, [new("sample.jpg", MediaKind.Image)],
                displayName: "Second workspace");
            second.Catalog.CreateAlbum("Second catalog");
            store.Remember(second.Path);
            Require(first.Catalog.Read().Albums.Select(album => album.Name).SequenceEqual(["Before 0.4.2"]) &&
                    second.Catalog.Read().Albums.Select(album => album.Name).SequenceEqual(["Second catalog"]),
                "distinct locked workspaces can reference the same source independently");
        }

        var reopenedStore = new WorkspaceStore(defaultFolder, registry, installation);
        Require(reopenedStore.Read().Last == next, "a new session reads the last choice");
        Directory.Move(next, next + "-offline");
        Reject<IOException>(() => reopenedStore.Open(next, allowCreation: false).Dispose());
        Require(reopenedStore.Read().Last == next && !Directory.Exists(next),
            "an unavailable registered workspace stays available for explicit recovery, without an empty replacement");

        var nested = Directory.CreateDirectory(Path.Combine(media, "empty")).FullName;
        Reject<IOException>(() => store.Open(nested, allowCreation: true, first).Dispose());
        Reject<IOException>(() => store.Open(installation, allowCreation: true, first).Dispose());
        Require(!Directory.EnumerateFileSystemEntries(nested).Any() &&
                !Directory.EnumerateFileSystemEntries(installation).Any(),
            "rejected source and installation paths stay untouched");

        var nonempty = Folder("nonempty");
        var sentinel = Path.Combine(nonempty, "sentinel.txt");
        File.WriteAllText(sentinel, "untouched");
        Reject<IOException>(() => store.Migrate(first, nonempty).Dispose());
        Require(Directory.EnumerateFileSystemEntries(nonempty).SequenceEqual([sentinel]),
            "a nonempty migration destination is left untouched");

        var backupFolder = Folder("scheduled-backup");
        first.Catalog.SaveBackupSettings(new LibraryBackupSettings(backupFolder));
        foreach (var name in new[] { "MP3 Originals", "Media Originals" })
        {
            var history = Directory.CreateDirectory(Path.Combine(defaultFolder, name, "entry")).FullName;
            File.WriteAllBytes(Path.Combine(history, "original.bin"), [57, 2, 11, 18]);
        }

        var cancelledTo = Folder("cancelled");
        Reject<OperationCanceledException>(() =>
            store.Migrate(first, cancelledTo, cancellation: new CancellationToken(true)).Dispose());
        Require(reopenedStore.Read().Last == next && !File.Exists(Catalog.GetCatalogPath(cancelledTo)),
            "cancel leaves the prior selection and no migrated catalog");

        var destination = Folder("migrated");
        using var copied = store.Migrate(first, destination);
        Require(store.Read().Last == next, "migration is prepared before activation");
        store.Remember(copied.Path);
        Require(reopenedStore.Read().Last == destination &&
                copied.Catalog.Read().Albums.Single().Name == "Before 0.4.2" &&
                copied.Catalog.ReadBackupSettings().Directory == backupFolder &&
                copied.Catalog.Read().Sources.Values.Single().Path == media,
            "successful migration preserves catalog and settings, and restarts at the destination");
        foreach (var name in new[] { "MP3 Originals", "Media Originals" })
        {
            var relative = Path.Combine(name, "entry", "original.bin");
            Require(File.ReadAllBytes(Path.Combine(defaultFolder, relative))
                        .SequenceEqual(File.ReadAllBytes(Path.Combine(destination, relative))),
                "migration verifies each original backup and keeps the rollback copy");
        }

        Require(first.Catalog.Read().Albums.Single().Name == "Before 0.4.2" &&
                SHA256.HashData(File.ReadAllBytes(sourceFile)).SequenceEqual(original),
            "migration preserves the previous catalog and the source path and bytes");
    }

    private static void Require(bool condition, string message)
    {
        if (!condition)
            throw new InvalidOperationException("Workspace check: " + message);
    }

    private static void Reject<T>(Action operation) where T : Exception
    {
        try { operation(); }
        catch (T) { return; }
        throw new InvalidOperationException($"Expected {typeof(T).Name}.");
    }
}
