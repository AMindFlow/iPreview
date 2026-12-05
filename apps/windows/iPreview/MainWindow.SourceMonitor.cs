using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;

namespace IPreview;

public sealed partial class MainWindow
{
    private const int SourceChangeQuietMilliseconds = 650;
    private const int SourceAvailabilityCheckMilliseconds = 5000;
    private readonly DispatcherTimer sourceWatchTimer = new() { Interval = TimeSpan.FromMilliseconds(350) };
    private CancellationTokenSource sourceMonitorLifetime = new();
    private readonly Dictionary<long, SourceWatch> sourceWatches = [];
    private readonly HashSet<long> pendingSourceScans = [];
    private long nextSourceAvailabilityCheck;
    private long sourceOperationRevision;
    private bool sourceMonitorScanning;
    private bool sourceMonitorReloadPending;

    private sealed class SourceWatch : IDisposable
    {
        private readonly FileSystemWatcher watcher;
        private long changedAt = Environment.TickCount64;
        private int failed;

        public SourceWatch(Source source)
        {
            // Capture the named directory before the watcher opens its handle.
            RootIdentity = TryWatchRootIdentity(source);
            watcher = new FileSystemWatcher(source.Path)
            {
                IncludeSubdirectories = true,
                NotifyFilter = NotifyFilters.FileName | NotifyFilters.DirectoryName | NotifyFilters.LastWrite |
                    NotifyFilters.Size | NotifyFilters.Attributes
            };
            watcher.Created += RecordChange;
            watcher.Deleted += RecordChange;
            watcher.Changed += RecordChange;
            watcher.Renamed += RecordChange;
            watcher.Error += (_, _) => Volatile.Write(ref failed, 1);
            try { watcher.EnableRaisingEvents = true; }
            catch
            {
                watcher.Dispose();
                throw;
            }
        }

        public string Path => watcher.Path;
        public string? RootIdentity { get; }
        public bool Failed => Volatile.Read(ref failed) != 0;

        public bool TakeChange(long now)
        {
            var change = Interlocked.Read(ref changedAt);
            return change >= 0 && now - change >= SourceChangeQuietMilliseconds &&
                Interlocked.CompareExchange(ref changedAt, -1, change) == change;
        }

        private void RecordChange(object sender, FileSystemEventArgs args) =>
            Interlocked.Exchange(ref changedAt, Environment.TickCount64);

        public void Dispose() => watcher.Dispose();
    }

    private void StartSourceMonitoring()
    {
        sourceWatchTimer.Tick += CheckWatchedSources;
        sourceWatchTimer.Start();
        SyncSourceWatches();
    }

    private void StopSourceMonitoring()
    {
        sourceWatchTimer.Stop();
        sourceWatchTimer.Tick -= CheckWatchedSources;
        sourceMonitorLifetime.Cancel();
        foreach (var watch in sourceWatches.Values)
            watch.Dispose();
        sourceWatches.Clear();
        pendingSourceScans.Clear();
        sourceMonitorReloadPending = sourceMonitorScanning = false;
        nextSourceAvailabilityCheck = 0;
        sourceMonitorLifetime.Dispose();
    }

    private void SyncSourceWatches()
    {
        if (!sourceWatchTimer.IsEnabled)
            return;
        foreach (var (id, watch) in sourceWatches.ToArray())
        {
            if (sources.TryGetValue(id, out var source) && source.Available && !watch.Failed && watch.Path == source.Path)
                continue;
            watch.Dispose();
            sourceWatches.Remove(id);
        }
        pendingSourceScans.RemoveWhere(id => !sources.ContainsKey(id));
        foreach (var source in sources.Values)
        {
            if (!source.Available || sourceWatches.ContainsKey(source.Id))
                continue;
            try { sourceWatches.Add(source.Id, new SourceWatch(source)); }
            catch (Exception error) when (error is IOException or UnauthorizedAccessException or ArgumentException)
            {
                // The next root check also covers roots removed before the watcher could open them.
            }
        }
    }

    private bool CanApplyWatchedScan() => sourceWatchTimer.IsEnabled && catalog is not null && !busy &&
        previewIndex < 0 && videoWorkSession is null && !searchOpen && !SelectingAlbumMembers && titleEdit is null &&
        Root.XamlRoot is { } root && VisualTreeHelper.GetOpenPopupsForXamlRoot(root).Count == 0;

    private async void CheckWatchedSources(object? sender, object args)
    {
        if (sourceMonitorScanning || !sourceWatchTimer.IsEnabled || catalog is null)
            return;
        var now = Environment.TickCount64;
        var checkAvailability = now >= nextSourceAvailabilityCheck;
        foreach (var (id, watch) in sourceWatches.ToArray())
        {
            if (watch.Failed)
            {
                watch.Dispose();
                sourceWatches.Remove(id);
                pendingSourceScans.Add(id);
            }
            else if (watch.TakeChange(now))
                pendingSourceScans.Add(id);
        }
        if (!checkAvailability && (!CanApplyWatchedScan() || pendingSourceScans.Count == 0 && !sourceMonitorReloadPending))
            return;

        sourceMonitorScanning = true;
        var token = sourceMonitorLifetime.Token;
        try
        {
            if (sourceMonitorReloadPending && CanApplyWatchedScan())
            {
                Reload(Selection?.Media.Id);
                sourceMonitorReloadPending = false;
            }
            if (checkAvailability)
            {
                var roots = sources.Values.ToArray();
                var checks = await Task.Run(() => roots.Select(source =>
                {
                    var available = CanScanRoot(source.Path);
                    return (source, available, identity: available ? TryWatchRootIdentity(source) : null);
                }).ToArray(), token);
                if (token.IsCancellationRequested)
                    return;
                nextSourceAvailabilityCheck = Environment.TickCount64 + SourceAvailabilityCheckMilliseconds;
                foreach (var (source, available, identity) in checks)
                {
                    if (!sources.TryGetValue(source.Id, out var current) || current != source)
                        continue;
                    if (sourceWatches.TryGetValue(source.Id, out var watch) &&
                        (!available || identity is not null && identity != watch.RootIdentity))
                    {
                        sourceWatches.Remove(source.Id);
                        watch.Dispose();
                    }
                    if (source.Available != available || available && !sourceWatches.ContainsKey(source.Id))
                        pendingSourceScans.Add(source.Id);
                }
            }

            foreach (var id in pendingSourceScans.ToArray())
            {
                if (!CanApplyWatchedScan())
                    break;
                pendingSourceScans.Remove(id);
                if (!sources.TryGetValue(id, out var source) || Database.HasPendingRename(id))
                    continue;
                var version = libraryDataVersion;
                var operation = sourceOperationRevision;
                var scan = await ReadSourceScanAsync(source, token);
                if (token.IsCancellationRequested)
                    return;
                if (!sources.TryGetValue(id, out var current) || current != source)
                    continue;
                if (!CanApplyWatchedScan() || operation != sourceOperationRevision)
                {
                    pendingSourceScans.Add(id);
                    break;
                }
                if (version != Database.DataVersion)
                {
                    pendingSourceScans.Add(id);
                    sourceMonitorReloadPending = true;
                    break;
                }
                ApplySourceScan(source, scan, version);
                sourceMonitorReloadPending = true;
            }
            if (sourceMonitorReloadPending && CanApplyWatchedScan())
            {
                Reload(Selection?.Media.Id);
                sourceMonitorReloadPending = false;
            }
        }
        catch (OperationCanceledException) when (token.IsCancellationRequested) { }
        catch (InvalidOperationException error)
        {
            if (!token.IsCancellationRequested)
            {
                sourceMonitorReloadPending = true;
                ShowNotice("自动扫描失败", error.Message, InfoBarSeverity.Warning);
            }
        }
        finally
        {
            if (!token.IsCancellationRequested)
                sourceMonitorScanning = false;
        }
    }

    private static string? TryWatchRootIdentity(Source source)
    {
        try { return SourceRename.Identity(source, "", isDirectory: true); }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException)
        {
            // A readable local root may be monitored without a stable identity API.
            return null;
        }
    }

    private static bool CanScanRoot(string path)
    {
        if (!MediaFiles.IsLocalRootAvailable(path))
            return false;
        try
        {
            using var entries = Directory.EnumerateFileSystemEntries(path).GetEnumerator();
            _ = entries.MoveNext();
            return true;
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException)
        {
            return false;
        }
    }

    private static async Task<SourceScan?> ReadSourceScanAsync(Source source, CancellationToken token)
    {
        try { return await Task.Run(() => MediaFiles.ScanSource(source.Path, source.Layout), token); }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { return null; }
    }

    private void ApplySourceScan(Source source, SourceScan? scan, long version)
    {
        Database.Rescan(source.Id, scan?.Entries, version, scan?.Summary.Issues);
        if (scan is not null)
            scanSummaries[source.Id] = scan.Summary;
        else
            scanSummaries.Remove(source.Id);
    }
}
