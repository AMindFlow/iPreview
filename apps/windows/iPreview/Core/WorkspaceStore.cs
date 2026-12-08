using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using Microsoft.Win32.SafeHandles;

namespace IPreview;

internal sealed record WorkspaceState(string? Last, string[] Recent)
{
    internal static readonly WorkspaceState Empty = new(null, []);
}

internal sealed class WorkspaceSession(string path, Catalog catalog, WorkspaceLease lease) : IDisposable
{
    internal string Path { get; } = path;
    internal Catalog Catalog { get; } = catalog;

    public void Dispose()
    {
        Catalog.Dispose();
        lease.Dispose();
    }
}

internal enum WorkspaceMigrationStage { Copying, Verifying, Activating }

internal enum WorkspaceRegistrationBlock { None, Promoted, InUse }

internal sealed class WorkspaceStore(string defaultPath, string registryDirectory, string installationDirectory)
{
    private static readonly StringComparer Paths = StringComparer.OrdinalIgnoreCase;
    private readonly string installationPath = Normalize(installationDirectory);
    private readonly string registryPath = Normalize(registryDirectory);
    internal string DefaultPath { get; } = Normalize(defaultPath);

    internal WorkspaceState Read()
    {
        var file = Path.Combine(registryPath, "workspaces.json");
        try
        {
            using var input = File.Open(file, FileMode.Open, FileAccess.Read, FileShare.Read | FileShare.Delete);
            var state = JsonSerializer.Deserialize<WorkspaceState>(input);
            if (state?.Recent is null || state.Recent.Any(path => !Path.IsPathFullyQualified(path)) ||
                state.Last is not null && !state.Recent.Contains(state.Last, Paths))
                throw new InvalidDataException("工作区记录无效。");
            return state;
        }
        catch (DirectoryNotFoundException) { return WorkspaceState.Empty; }
        catch (FileNotFoundException) { return WorkspaceState.Empty; }
        catch (JsonException error) { throw new InvalidDataException("无法读取工作区记录。", error); }
    }

    internal bool HasDefaultCatalog() => OrdinaryEntry(Catalog.GetCatalogPath(DefaultPath), directory: false);

    internal static bool IsAvailable(string path)
    {
        try
        {
            path = Normalize(path);
            using var directory = SourceRename.PinLocalDirectory(path);
            var file = Catalog.GetCatalogPath(path);
            if (!OrdinaryEntry(file, directory: false))
                return false;
            using var catalog = File.OpenHandle(file, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            return true;
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException)
        {
            return false;
        }
    }

    internal static bool SamePath(string first, string second) => Paths.Equals(Normalize(first), Normalize(second));

    internal void Remember(string path)
    {
        var normalized = Normalize(path);
        UpdateRegistry(state =>
        {
            ValidateDestination(normalized, null, state);
            return new WorkspaceState(normalized, [normalized, .. state.Recent.Where(item => !SamePath(item, normalized))]);
        });
    }

    internal (WorkspaceState State, int Count, WorkspaceRegistrationBlock Block) RemoveRegistration(
        string path, string? currentPath, string? expectedLast) =>
        RemoveRegistrations(currentPath, path, expectedLast);

    internal (WorkspaceState State, int Count, WorkspaceRegistrationBlock Block) CleanUnavailableRegistrations(string? currentPath) =>
        RemoveRegistrations(currentPath, null, null);

    private (WorkspaceState State, int Count, WorkspaceRegistrationBlock Block) RemoveRegistrations(
        string? currentPath, string? target, string? expectedLast)
    {
        var removed = 0;
        var block = WorkspaceRegistrationBlock.None;
        var updated = UpdateRegistry(state =>
        {
            bool IsCurrent(string path) => currentPath is not null && SamePath(path, currentPath);
            var last = state.Last;
            if (target is not null && last is not null && SamePath(target, last) && !IsCurrent(target) &&
                (expectedLast is null || !SamePath(last, expectedLast)))
            {
                block = WorkspaceRegistrationBlock.Promoted;
                return state;
            }

            var recent = state.Recent.Where(Keep).ToArray();
            removed = state.Recent.Length - recent.Length;
            if (removed == 0)
                return state;

            if (last is not null && !recent.Contains(last, Paths))
                last = recent.FirstOrDefault(IsCurrent) ?? recent.FirstOrDefault();
            return new WorkspaceState(last, recent);

            bool Keep(string path)
            {
                if (IsCurrent(path) || (target is null ? IsAvailable(path) : !SamePath(path, target)))
                    return true;
                if (!WorkspaceLease.IsHeld(path))
                    return false;
                block = WorkspaceRegistrationBlock.InUse;
                return true;
            }
        });
        return (updated, removed, block);
    }

    private WorkspaceState UpdateRegistry(Func<WorkspaceState, WorkspaceState> change)
    {
        var mutexKey = Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(registryPath.ToUpperInvariant())));
        using var mutex = new Mutex(false, $"Global\\iPreview-workspaces-{mutexKey}");
        bool entered;
        try { entered = mutex.WaitOne(TimeSpan.FromSeconds(5)); }
        catch (AbandonedMutexException) { entered = true; }
        if (!entered)
            throw new IOException("无法更新最近打开的工作区。请重试。");
        try
        {
            var state = Read();
            var updated = change(state);
            if (!ReferenceEquals(updated, state))
            {
                Directory.CreateDirectory(registryPath);
                PortableLibrary.WriteAtomic(Path.Combine(registryPath, "workspaces.json"),
                    JsonSerializer.SerializeToUtf8Bytes(updated));
            }
            return updated;
        }
        finally
        {
            mutex.ReleaseMutex();
        }
    }

    internal WorkspaceSession Open(string directory, bool allowCreation, WorkspaceSession? current = null)
    {
        var path = Normalize(directory);
        var state = Read();
        ValidateDestination(path, current, state);
        var known = state.Recent.Contains(path, Paths);
        if (allowCreation && !known && Paths.Equals(path, DefaultPath) && !Directory.Exists(path))
        {
            MediaFiles.EnsureReadableLocalRoot(Path.GetDirectoryName(path)!);
            Directory.CreateDirectory(path);
        }

        var file = Catalog.GetCatalogPath(path);
        var exists = OrdinaryEntry(file, directory: false);
        if (!exists)
        {
            if (!allowCreation || known)
                throw new IOException("工作区数据库缺失。请重新连接或选择其他工作区。");
            RequireEmpty(path);
        }
        else
        {
            CheckCatalogEntries(file);
            ValidateCatalog(file, path, state);
        }

        var lease = WorkspaceLease.Acquire(path);
        try
        {
            exists = OrdinaryEntry(file, directory: false);
            if (exists)
            {
                CheckCatalogEntries(file);
                ValidateCatalog(file, path, state);
            }
            else
            {
                if (!allowCreation || known)
                    throw new IOException("工作区数据库缺失。请重新连接或选择其他工作区。");
                RequireEmpty(path);
            }
            return Load(path, lease);
        }
        catch
        {
            lease.Dispose();
            throw;
        }
    }

    internal WorkspaceSession Migrate(WorkspaceSession current, string directory,
        CancellationToken cancellation = default, IProgress<WorkspaceMigrationStage>? progress = null)
    {
        var path = Normalize(directory);
        var state = Read();
        ValidateDestination(path, current, state);
        if (state.Recent.Contains(path, Paths))
            throw new IOException("迁移目标已登记为工作区。请选择空文件夹。");
        RequireEmpty(path);
        var lease = WorkspaceLease.Acquire(path);
        var stage = Path.Combine(path, $".ipreview-migration-{Guid.NewGuid():N}");
        var published = new List<(string Path, bool Directory)>();
        try
        {
            RequireEmpty(path);
            cancellation.ThrowIfCancellationRequested();
            Directory.CreateDirectory(stage);
            progress?.Report(WorkspaceMigrationStage.Copying);
            current.Catalog.CopyWorkspaceTo(stage, cancellation);
            var stagedCatalog = Catalog.GetCatalogPath(stage);
            progress?.Report(WorkspaceMigrationStage.Verifying);
            ValidateCatalog(stagedCatalog, path, state);
            RequireEmpty(path, stage);
            cancellation.ThrowIfCancellationRequested();
            progress?.Report(WorkspaceMigrationStage.Activating);

            foreach (var entry in new DirectoryInfo(stage).EnumerateFileSystemInfos()
                         .OrderBy(entry => Paths.Equals(entry.FullName, stagedCatalog)))
            {
                var target = Path.Combine(path, entry.Name);
                var isDirectory = entry is DirectoryInfo;
                if (isDirectory)
                    Directory.Move(entry.FullName, target);
                else
                    File.Move(entry.FullName, target);
                published.Add((target, isDirectory));
            }
            Directory.Delete(stage);
            return Load(path, lease);
        }
        catch
        {
            try
            {
                if (Directory.Exists(stage))
                    Directory.Delete(stage, recursive: true);
                foreach (var entry in published)
                {
                    if (entry.Directory)
                        Directory.Delete(entry.Path, recursive: true);
                    else
                        File.Delete(entry.Path);
                }
            }
            catch (Exception error) when (error is IOException or UnauthorizedAccessException)
            {
                throw new IOException($"迁移未完成，请检查目标文件夹「{path}」。", error);
            }
            finally
            {
                lease.Dispose();
            }
            throw;
        }
    }

    private void ValidateCatalog(string file, string proposedWorkspace, WorkspaceState state)
    {
        foreach (var source in Catalog.ReadWorkspaceSourcePaths(file))
            CheckSourcePath(source, proposedWorkspace, state);
    }

    private WorkspaceSession Load(string directory, WorkspaceLease lease)
    {
        var catalog = new Catalog(directory, this);
        try
        {
            _ = catalog.Read();
            return new WorkspaceSession(directory, catalog, lease);
        }
        catch
        {
            catalog.Dispose();
            throw;
        }
    }

    internal void CheckSourcePath(string source)
    {
        CheckSourcePath(source, null, Read());
        if (MediaFiles.IsLocalRootAvailable(source))
            SourceRename.PinLocalDirectory(source).Dispose();
    }

    private void CheckSourcePath(string source, string? proposedWorkspace, WorkspaceState state)
    {
        if (CatalogOverlap(source, installationPath) || CatalogOverlap(source, registryPath) ||
            CatalogOverlap(source, DefaultPath) ||
            proposedWorkspace is not null && CatalogOverlap(source, proposedWorkspace) ||
            state.Recent.Any(path => CatalogOverlap(source, path)))
            throw new IOException("媒体源与工作区或应用目录重叠。");
    }

    private void ValidateDestination(string path, WorkspaceSession? current, WorkspaceState state)
    {
        if (CatalogOverlap(path, installationPath) || CatalogOverlap(path, registryPath) ||
            !Paths.Equals(path, DefaultPath) && CatalogOverlap(path, DefaultPath) ||
            state.Recent.Any(other => !Paths.Equals(path, other) && CatalogOverlap(path, other)) ||
            current is not null && (Paths.Equals(path, current.Path) || CatalogOverlap(path, current.Path) ||
                                   current.Catalog.WorkspaceSourcePaths().Any(source => CatalogOverlap(path, source))) ||
            state.Recent.Append(DefaultPath).Distinct(Paths)
                .Where(other => !Paths.Equals(path, other) && !Paths.Equals(current?.Path, other))
                .SelectMany(ReadRegisteredSourcePaths).Any(source => CatalogOverlap(path, source)))
            throw new IOException("所选目录与现有工作区、应用目录或媒体源重叠。");
    }

    private static IReadOnlyList<string> ReadRegisteredSourcePaths(string path)
    {
        try
        {
            using var directory = SourceRename.PinLocalDirectory(path);
            var file = Catalog.GetCatalogPath(path);
            if (!OrdinaryEntry(file, directory: false))
                return [];
            CheckCatalogEntries(file);
            return Catalog.ReadWorkspaceSourcePaths(file);
        }
        // Unreadable catalogs still reserve their workspace directories. They cannot supply media roots.
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or Sqlite.Failure)
        {
            return [];
        }
    }

    private static bool CatalogOverlap(string first, string second) =>
        Catalog.Contains(first, second) || Catalog.Contains(second, first);

    private static string Normalize(string path) => Path.TrimEndingDirectorySeparator(Path.GetFullPath(path));

    private static void RequireEmpty(string path, string? permittedStage = null)
    {
        MediaFiles.EnsureReadableLocalRoot(path);
        if (Directory.EnumerateFileSystemEntries(path)
            .Any(entry => !Paths.Equals(entry, permittedStage) && !Paths.Equals(Path.GetFileName(entry), WorkspaceLease.LockName)))
            throw new IOException("请选择空文件夹，或打开已有的 iPreview 工作区。");
    }

    private static void CheckCatalogEntries(string file)
    {
        foreach (var suffix in new[] { "", "-wal", "-shm", "-journal" })
        {
            var path = file + suffix;
            if (!OrdinaryEntry(path, directory: false))
                continue;
            using var handle = File.OpenHandle(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            SourceRename.RequireSingleFileLink(handle);
        }
    }

    internal static bool OrdinaryEntry(string path, bool directory)
    {
        FileAttributes attributes;
        try { attributes = File.GetAttributes(path); }
        catch (DirectoryNotFoundException) { return false; }
        catch (FileNotFoundException) { return false; }
        if ((attributes & FileAttributes.ReparsePoint) != 0 ||
            ((attributes & FileAttributes.Directory) != 0) != directory)
            throw new IOException($"工作区含有类型无效或重定向的项目「{path}」。");
        return true;
    }

    internal static void CopyOwnedEntry(string source, string destination, bool directory, CancellationToken cancellation)
    {
        cancellation.ThrowIfCancellationRequested();
        if (!OrdinaryEntry(source, directory))
            return;
        if (directory)
        {
            Directory.CreateDirectory(destination);
            foreach (var entry in new DirectoryInfo(source).EnumerateFileSystemInfos())
                CopyOwnedEntry(entry.FullName, Path.Combine(destination, entry.Name), entry is DirectoryInfo, cancellation);
            return;
        }

        using var input = File.Open(source, FileMode.Open, FileAccess.Read, FileShare.Read);
        SourceRename.RequireSingleFileLink(input.SafeFileHandle);
        using (var output = new FileStream(destination, FileMode.CreateNew, FileAccess.Write, FileShare.None))
        {
            input.CopyToAsync(output, cancellation).GetAwaiter().GetResult();
            output.Flush(flushToDisk: true);
        }
        input.Position = 0;
        using var result = File.OpenRead(destination);
        if (!SHA256.HashData(input).AsSpan().SequenceEqual(SHA256.HashData(result)))
            throw new IOException($"无法核对迁移文件「{source}」。");
    }
}

internal sealed class WorkspaceLease(SafeFileHandle directory, FileStream file) : IDisposable
{
    internal const string LockName = ".ipreview-workspace.lock";

    internal static bool IsHeld(string directory)
    {
        var path = Path.Combine(directory, LockName);
        try
        {
            if (!WorkspaceStore.OrdinaryEntry(path, directory: false))
                return false;
            using var handle = File.OpenHandle(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            return false;
        }
        catch (IOException error) when (IsSharingViolation(error))
        {
            return true;
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException)
        {
            return false;
        }
    }

    internal static WorkspaceLease Acquire(string path)
    {
        var directory = SourceRename.PinLocalDirectory(path);
        try
        {
            var lockPath = Path.Combine(path, LockName);
            _ = WorkspaceStore.OrdinaryEntry(lockPath, directory: false);
            try
            {
                var file = new FileStream(lockPath, FileMode.OpenOrCreate, FileAccess.ReadWrite, FileShare.None);
                try
                {
                    SourceRename.RequireSingleFileLink(file.SafeFileHandle);
                    return new WorkspaceLease(directory, file);
                }
                catch
                {
                    file.Dispose();
                    throw;
                }
            }
            catch (IOException error) when (IsSharingViolation(error))
            {
                throw new IOException("此工作区正在另一个 iPreview 窗口使用。", error);
            }
        }
        catch
        {
            directory.Dispose();
            throw;
        }
    }

    private static bool IsSharingViolation(IOException error) => (error.HResult & 0xffff) is 32 or 33;

    public void Dispose()
    {
        file.Dispose();
        directory.Dispose();
    }
}
