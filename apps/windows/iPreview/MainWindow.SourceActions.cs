using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using System.Runtime.InteropServices;
using Windows.Storage.Pickers;

namespace IPreview;

public sealed partial class MainWindow
{
    private Grid? revealedSourceRow;
    private readonly Dictionary<long, SourceScanSummary> scanSummaries = [];

    private static FrameworkElement ScanDetails(SourceScanSummary summary)
    {
        var details = new StackPanel { Spacing = 6 };
        details.Children.Add(new TextBlock
        {
            Text = $"忽略 {summary.IgnoredCount} 项，扫描问题 {summary.Issues.Count} 项"
        });
        if (summary.Issues.Count > 0)
        {
            var issues = new StackPanel { Spacing = 4 };
            foreach (var issue in summary.Issues)
                issues.Children.Add(new TextBlock { Text = $"{issue.Path}：{issue.Reason}", TextWrapping = TextWrapping.Wrap });
            details.Children.Add(new ScrollViewer { MaxHeight = 140, Content = issues });
        }
        return details;
    }

    private async Task ShowScanDetailsAsync(FrameworkElement row)
    {
        if (row.DataContext is not Navigation { Source: long id } ||
            !scanSummaries.TryGetValue(id, out var summary) || !sources.TryGetValue(id, out var source))
            return;
        await new ContentDialog
        {
            XamlRoot = Root.XamlRoot,
            RequestedTheme = Root.RequestedTheme,
            Title = $"{source.Name} · 扫描结果",
            Content = ScanDetails(summary),
            CloseButtonText = "完成"
        }.ShowAsync();
    }

    private void SourceRowLoaded(object sender, RoutedEventArgs args) => UpdateSourceRowMenu((Grid)sender);

    private void SourceRowDataChanged(FrameworkElement sender, DataContextChangedEventArgs args)
    {
        if (sender.IsLoaded)
            UpdateSourceRowMenu((Grid)sender);
    }

    private void UpdateSourceRowMenu(Grid row)
    {
        if (ReferenceEquals(revealedSourceRow, row))
            RevealSourceActions(null);
        if (row.DataContext is not Navigation { Source: not null, Folder: null })
        {
            row.ContextFlyout = null;
            return;
        }
        var menu = new MenuFlyout();
        var scan = new MenuFlyoutItem { Text = "重新扫描" };
        var report = new MenuFlyoutItem { Text = "扫描结果" };
        var reconnect = new MenuFlyoutItem { Text = "重连媒体源" };
        var cleanup = new MenuFlyoutItem { Text = "清理失效索引" };
        var delete = new MenuFlyoutItem { Text = "删除媒体源" };
        scan.Click += async (_, _) => await RescanSidebarSourceAsync(row);
        report.Click += async (_, _) => await ShowScanDetailsAsync(row);
        reconnect.Click += async (_, _) => await RunSourceMaintenance(row, "无法重连媒体源", ReconnectSourceAsync);
        cleanup.Click += async (_, _) => await RunSourceMaintenance(row, "无法清理失效索引", CleanSourceAsync);
        delete.Click += async (_, _) => await DeleteSidebarSourceAsync(row);
        menu.Items.Add(scan);
        menu.Items.Add(report);
        menu.Items.Add(reconnect);
        menu.Items.Add(cleanup);
        menu.Items.Add(delete);
        menu.Opening += (_, _) =>
        {
            scan.IsEnabled = reconnect.IsEnabled = delete.IsEnabled = !busy;
            report.IsEnabled = row.DataContext is Navigation { Source: long source } && scanSummaries.ContainsKey(source);
            cleanup.IsEnabled = !busy && row.DataContext is Navigation { Source: long id } &&
                sources.TryGetValue(id, out var candidate) && candidate.Available;
        };
        row.ContextFlyout = menu;
    }

    private async Task<string?> PickSourceDirectoryAsync()
    {
        var picker = new FolderPicker { SuggestedStartLocation = PickerLocationId.PicturesLibrary };
        picker.FileTypeFilter.Add("*");
        WinRT.Interop.InitializeWithWindow.Initialize(picker, WinRT.Interop.WindowNative.GetWindowHandle(this));
        return (await picker.PickSingleFolderAsync())?.Path;
    }

    private async Task RunSourceMaintenance(FrameworkElement row, string failure, Func<Source, CancellationToken, Task> run)
    {
        if (busy || row.DataContext is not Navigation { Source: long id, Folder: null } || !sources.TryGetValue(id, out var source))
            return;
        RevealSourceActions(null);
        SetBusy(true);
        var token = sourceMonitorLifetime.Token;
        try
        {
            await run(source, token);
        }
        catch (OperationCanceledException) when (token.IsCancellationRequested) { }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or InvalidOperationException or COMException)
        {
            if (!token.IsCancellationRequested)
            {
                if (libraryDataVersion != Database.DataVersion)
                    Reload(Selection?.Media.Id);
                ShowNotice(failure, error.Message, InfoBarSeverity.Warning);
            }
        }
        finally
        {
            if (!token.IsCancellationRequested)
                SetBusy(false);
        }
    }

    private async Task ReconnectSourceAsync(Source source, CancellationToken token)
    {
        var path = await PickSourceDirectoryAsync();
        if (path is null)
            return;
        token.ThrowIfCancellationRequested();
        var plan = await Database.PreviewReconnectAsync(source, path, token);
        var newCount = plan.ScannedPaths.Count - plan.MatchingCount;
        var summary = $"「{source.Name}」将连接到：\n{plan.Directory}\n\n匹配 {plan.MatchingCount} 项，新增 {newCount} 项，失联 {plan.MissingPaths.Count} 项。失联条目及其引用会保留。";
        if (!await ConfirmSourceMaintenanceAsync("重连媒体源", "重连", summary, plan.MissingPaths))
            return;
        token.ThrowIfCancellationRequested();
        scanSummaries[source.Id] = await Database.ReconnectAsync(plan, token);
        Reload(Selection?.Media.Id);
        ShowNotice("已重连媒体源", plan.Directory, InfoBarSeverity.Success);
    }

    private async Task CleanSourceAsync(Source source, CancellationToken token)
    {
        var plan = await Database.PreviewCleanupAsync(source, token);
        if (plan.Paths.Count == 0)
        {
            ShowNotice("没有可清理的失效索引", $"「{source.Name}」没有经完整扫描确认缺失的媒体。", InfoBarSeverity.Informational);
            return;
        }
        var summary = $"将清理「{source.Name}」中的 {plan.Paths.Count} 项失效索引。\n{source.Path}\n\n影响 {plan.CollectionReferences} 项合集引用、{plan.CoverReferences} 项专辑封面引用和 {plan.VideoWorkReferences} 项视频作品图片引用。原始文件会保留。";
        if (!await ConfirmSourceMaintenanceAsync("清理失效索引", "清理索引", summary, plan.Paths))
            return;
        token.ThrowIfCancellationRequested();
        await Database.CleanMissingAsync(plan, token);
        Reload(Selection?.Media.Id);
        ShowNotice("已清理失效索引", $"已从「{source.Name}」移除 {plan.Paths.Count} 项失效索引。", InfoBarSeverity.Success);
    }

    private async Task<bool> ConfirmSourceMaintenanceAsync(string title, string primary, string summary, IReadOnlyList<string> paths)
    {
        var content = new StackPanel { Spacing = 10 };
        content.Children.Add(new TextBlock { Text = summary, TextWrapping = TextWrapping.Wrap });
        if (paths.Count > 0)
            content.Children.Add(new ScrollViewer
            {
                MaxHeight = 150,
                Content = new TextBlock { Text = string.Join("\n", paths), TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true }
            });
        var dialog = new ContentDialog
        {
            XamlRoot = Root.XamlRoot,
            RequestedTheme = Root.RequestedTheme,
            Title = title,
            Content = content,
            PrimaryButtonText = primary,
            CloseButtonText = "取消",
            DefaultButton = ContentDialogButton.Close
        };
        return await dialog.ShowAsync() == ContentDialogResult.Primary;
    }

    private void SourceRowUnloaded(object sender, RoutedEventArgs args)
    {
        if (ReferenceEquals(revealedSourceRow, sender))
            RevealSourceActions(null);
    }

    private void SourceRowWheelChanged(object sender, PointerRoutedEventArgs args)
    {
        var row = (Grid)sender;
        var pointer = args.GetCurrentPoint(row).Properties;
        if (!pointer.IsHorizontalMouseWheel || pointer.MouseWheelDelta == 0 || busy ||
            row.DataContext is not Navigation { Source: not null, Folder: null })
            return;
        if (pointer.MouseWheelDelta > 0)
            RevealSourceActions(row);
        else if (revealedSourceRow == row)
            RevealSourceActions(null);
        args.Handled = true;
    }

    private void DismissSourceActionsOnOutsideClick(object sender, PointerRoutedEventArgs args)
    {
        if (revealedSourceRow is not { } row)
            return;
        for (var target = args.OriginalSource as DependencyObject; target is not null;
             target = VisualTreeHelper.GetParent(target))
        {
            if (ReferenceEquals(target, row))
                return;
        }
        RevealSourceActions(null);
    }

    private void RevealSourceActions(Grid? row)
    {
        if (revealedSourceRow == row)
            return;
        if (revealedSourceRow is { } previous)
            SetSourceActionsVisible(previous, false);
        revealedSourceRow = row;
        if (row is not null)
            SetSourceActionsVisible(row, true);
    }

    private static void SetSourceActionsVisible(Grid row, bool visible)
    {
        ((FrameworkElement)row.FindName("SourceActions")).Visibility = visible ? Visibility.Visible : Visibility.Collapsed;
        ((FrameworkElement)row.FindName("SourceDescription")).Margin = visible ? new Thickness(0, 0, 66, 0) : new Thickness();
    }

    private async void RescanSidebarSource(object sender, RoutedEventArgs args) =>
        await RescanSidebarSourceAsync((FrameworkElement)sender);

    private async Task RescanSidebarSourceAsync(FrameworkElement row)
    {
        if (busy || row.DataContext is not Navigation { Source: long id, Folder: null } || !sources.TryGetValue(id, out var source))
            return;
        RevealSourceActions(null);
        await RescanSourcesAsync([source]);
    }

    private async void DeleteSidebarSource(object sender, RoutedEventArgs args) =>
        await DeleteSidebarSourceAsync((FrameworkElement)sender);

    private async Task DeleteSidebarSourceAsync(FrameworkElement row)
    {
        if (busy || row.DataContext is not Navigation { Source: long id, Folder: null } || !sources.TryGetValue(id, out var source))
            return;
        RevealSourceActions(null);
        var version = libraryDataVersion;
        SetBusy(true);
        try
        {
            var dialog = new ContentDialog
            {
                XamlRoot = Root.XamlRoot,
                RequestedTheme = Root.RequestedTheme,
                Title = "删除媒体源",
                Content = $"将删除「{source.Name}」的索引、专辑组织设置及其在合集中的媒体引用。原始文件会保留。",
                PrimaryButtonText = "删除媒体源",
                CloseButtonText = "取消",
                DefaultButton = ContentDialogButton.Close
            };
            if (await dialog.ShowAsync() != ContentDialogResult.Primary)
                return;
            Database.DeleteSource(id, version);
            var wasCurrentSource = current.Source == id;
            Notice.IsOpen = false;
            Reload(Selection?.Media.Id);
            if (wasCurrentSource)
                LibraryHomeButton.Focus(FocusState.Programmatic);
        }
        catch (SourceDeletionChangedException error)
        {
            Reload(Selection?.Media.Id);
            ShowNotice("无法删除媒体源", error.Message, InfoBarSeverity.Warning);
        }
        catch (InvalidOperationException error)
        {
            ShowNotice("无法删除媒体源", error.Message);
        }
        finally
        {
            SetBusy(false);
        }
    }
}
