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

        CheckWorkspaceSourceBoundaries(root);
        CheckRegistrationRemoval(root);
    }

    private static void CheckWorkspaceSourceBoundaries(string root)
    {
        var folder = Directory.CreateDirectory(Path.Combine(root, "workspace-source-boundaries")).FullName;
        string MakeFolder(string name) => Directory.CreateDirectory(Path.Combine(folder, name)).FullName;

        var defaultPath = MakeFolder("legacy-default");
        var registry = Path.Combine(folder, "registry");
        var installation = MakeFolder("installation");
        var store = new WorkspaceStore(defaultPath, registry, installation);
        var other = new WorkspaceStore(defaultPath, registry, installation);
        var legacySource = MakeFolder("legacy-media");
        using (var legacy = new Catalog(defaultPath))
            legacy.Import(legacySource, Layout.Flat, []);

        var currentPath = MakeFolder("active");
        using var current = store.Open(currentPath, allowCreation: true);
        current.Catalog.CreateAlbum("Active collection");
        store.Remember(current.Path);

        var inactivePath = MakeFolder("inactive");
        var media = MakeFolder("other-media");
        var sample = Path.Combine(media, "sample.jpg");
        File.WriteAllBytes(sample, [7, 9, 2]);
        using (var inactive = other.Open(inactivePath, allowCreation: true))
        {
            inactive.Catalog.Import(media, Layout.Flat, [new("sample.jpg", MediaKind.Image)]);
            other.Remember(inactive.Path);
        }

        var unavailable = MakeFolder("offline");
        using (var catalog = new Catalog(unavailable))
            catalog.CreateAlbum("Offline collection");
        other.Remember(unavailable);
        var offline = unavailable + "-disconnected";
        Directory.Move(unavailable, offline);

        var incompatible = MakeFolder("incompatible");
        using (var database = new Sqlite(Catalog.GetCatalogPath(incompatible)))
            database.ExecuteScript("PRAGMA user_version = 1000;");
        other.Remember(incompatible);
        store.Remember(current.Path);

        var stateBefore = File.ReadAllBytes(Path.Combine(registry, "workspaces.json"));
        var inactiveBefore = SnapshotFiles(inactivePath);
        var legacyBefore = SnapshotFiles(defaultPath);
        var offlineBefore = SnapshotFiles(offline);
        var incompatibleBefore = SnapshotFiles(incompatible);
        var mediaBefore = SnapshotFiles(media);
        foreach (var source in new[] { media, legacySource, incompatible })
        {
            var nested = Directory.CreateDirectory(Path.Combine(source, "empty")).FullName;
            Reject<IOException>(() => store.Open(nested.ToUpperInvariant(), allowCreation: true, current).Dispose());
            Reject<IOException>(() => store.Migrate(current, nested).Dispose());
            Reject<IOException>(() => store.Remember(nested));
            Require(!Directory.EnumerateFileSystemEntries(nested).Any(),
                "blocked destinations remain empty, including workspace leases and migration staging");
        }
        Require(stateBefore.SequenceEqual(File.ReadAllBytes(Path.Combine(registry, "workspaces.json"))) &&
                current.Catalog.Read().Albums.Single().Name == "Active collection",
            "both rejected operations preserve the registry and the active workspace");

        using var separate = store.Open(MakeFolder("separate"), allowCreation: true, current);
        store.Remember(separate.Path);
        using var migrated = store.Migrate(current, MakeFolder("migrated"));
        store.Remember(migrated.Path);
        Directory.Move(offline, unavailable);
        Require(migrated.Catalog.Read().Albums.Single().Name == "Active collection" &&
                inactiveBefore.SequenceEqual(SnapshotFiles(inactivePath)) &&
                legacyBefore.SequenceEqual(SnapshotFiles(defaultPath)) &&
                offlineBefore.SequenceEqual(SnapshotFiles(unavailable)) &&
                incompatibleBefore.SequenceEqual(SnapshotFiles(incompatible)) &&
                mediaBefore.SequenceEqual(SnapshotFiles(media)),
            "unrelated destinations work and probing preserves inactive, legacy, unavailable and incompatible catalogs and media");
    }

    private static IEnumerable<(string Name, DateTime LastWrite, string Hash)> SnapshotFiles(string folder) =>
        Directory.EnumerateFiles(folder).Order(StringComparer.Ordinal).Select(path => (
            Path.GetFileName(path), File.GetLastWriteTimeUtc(path), Convert.ToHexString(SHA256.HashData(File.ReadAllBytes(path)))))
            .ToArray();

    private static void CheckRegistrationRemoval(string root)
    {
        var folder = Directory.CreateDirectory(Path.Combine(root, "workspace-registrations")).FullName;
        var registry = Path.Combine(folder, "registry");
        var defaultPath = Path.Combine(folder, "default");
        var installation = Path.Combine(folder, "install");
        var store = new WorkspaceStore(defaultPath, registry, installation);
        var other = new WorkspaceStore(defaultPath, registry, installation);

        string Register(string name)
        {
            var path = Path.Combine(folder, name);
            using (var catalog = new Catalog(path))
                catalog.CreateAlbum(name);
            store.Remember(path);
            return path;
        }

        var older = Register("older");
        var single = Register("保留数据库");
        var current = Register("current");
        var stale = Register("stale");
        var recovered = Register("recovered");
        var blocked = Register("inaccessible");
        var existing = other.Read();
        Require(WorkspaceStore.IsAvailable(stale), "registration is available before a path is replaced");
        Directory.Move(stale, stale + "-disconnected");
        File.WriteAllText(stale, "replacement");
        Directory.Move(recovered, recovered + "-disconnected");
        Require(!WorkspaceStore.IsAvailable(recovered), "a disconnected directory is temporarily unavailable");
        Directory.Move(recovered + "-disconnected", recovered);
        Directory.Move(current, current + "-disconnected");

        var newest = Register("newest");
        Require(existing.Last == blocked && other.Read().Last == newest,
            "another instance added a more recent workspace after the settings snapshot");
        var catalogPath = Catalog.GetCatalogPath(single);
        var original = File.ReadAllBytes(catalogPath);
        var backup = Path.Combine(single, "retained.json");
        File.WriteAllText(backup, "backup");
        var explicitRemoval = other.RemoveRegistration(single.ToUpperInvariant() + Path.DirectorySeparatorChar, current, existing.Last);
        Require(explicitRemoval.Count == 1 && explicitRemoval.State.Last == newest &&
                explicitRemoval.State.Recent.SequenceEqual([newest, blocked, recovered, stale, current, older]) &&
                File.ReadAllBytes(catalogPath).SequenceEqual(original) && File.ReadAllText(backup) == "backup",
            "single removal preserves MRU order, concurrent registration, the original catalog and its backup");
        Require(other.RemoveRegistration(single, current, newest).Count == 0 &&
                other.RemoveRegistration(current.ToUpperInvariant() + Path.DirectorySeparatorChar, current, newest).Count == 0,
            "repeated removal is idempotent and comparison protects an unavailable current workspace");

        var blockedDatabase = Catalog.GetCatalogPath(blocked);
        using (var inaccessible = new FileStream(blockedDatabase, FileMode.Open, FileAccess.Read, FileShare.None))
        {
            Require(!WorkspaceStore.IsAvailable(blocked), "an inaccessible catalog is marked unavailable");
            var cleaned = other.CleanUnavailableRegistrations(current.ToUpperInvariant());
            Require(cleaned.Count == 2 && cleaned.State.Last == newest &&
                    cleaned.State.Recent.SequenceEqual([newest, recovered, current, older]) &&
                    File.ReadAllText(stale) == "replacement" && File.Exists(Catalog.GetCatalogPath(stale + "-disconnected")),
                "cleanup freshly checks accessibility and preserves the current, reconnected and concurrent records");
        }
        Require(other.CleanUnavailableRegistrations(current).Count == 0 &&
                store.Read().Recent.SequenceEqual([newest, recovered, current, older]),
            "cleanup persists without changing the order of survivors");
        var removedLast = other.RemoveRegistration(newest, current, newest);
        Require(removedLast.State.Last == current && removedLast.State.Recent.SequenceEqual([recovered, current, older]),
            "removing persisted Last prefers the current registration without reordering");
        var removedCurrentWithoutSession = other.RemoveRegistration(current, currentPath: null, expectedLast: current);
        Require(removedCurrentWithoutSession.State.Last == recovered &&
                removedCurrentWithoutSession.State.Recent.SequenceEqual([recovered, older]),
            "removing Last without an active session falls back to the first remaining registration");

        using var reopened = store.Open(single, allowCreation: false);
        store.Remember(reopened.Path);
        Require(store.Read().Recent.SequenceEqual([single, recovered, older]) &&
                reopened.Catalog.Read().Albums.Single().Name == "保留数据库",
            "opening a removed workspace restores its original data and registration");

        var lastAtRender = store.Read().Last;
        other.Remember(recovered);
        var blockedRemoval = store.RemoveRegistration(recovered, single, lastAtRender);
        Require(blockedRemoval.Block == WorkspaceRegistrationBlock.Promoted && blockedRemoval.Count == 0 &&
                store.Read().Last == recovered && blockedRemoval.State.Recent.SequenceEqual([recovered, single, older]),
            "a stale row cannot remove a workspace just promoted to Last by another instance");
        using (var held = other.Open(recovered, allowCreation: false))
        {
            other.Remember(older);
            var heldRemoval = store.RemoveRegistration(recovered, single, blockedRemoval.State.Last);
            Require(heldRemoval.Block == WorkspaceRegistrationBlock.InUse && heldRemoval.Count == 0 &&
                    heldRemoval.State.Last == older && heldRemoval.State.Recent.SequenceEqual([older, recovered, single]),
                "another instance's held workspace stays registered even when Last moves to a third workspace");
        }
        var refreshedRemoval = store.RemoveRegistration(recovered, single, expectedLast: older);
        Require(refreshedRemoval.Block == WorkspaceRegistrationBlock.None && refreshedRemoval.Count == 1 &&
                refreshedRemoval.State.Last == older && refreshedRemoval.State.Recent.SequenceEqual([older, single]),
            "a previously held workspace can be removed after its lease is released");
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
