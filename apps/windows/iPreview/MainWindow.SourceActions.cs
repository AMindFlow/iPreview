using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;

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
        var delete = new MenuFlyoutItem { Text = "删除媒体源" };
        scan.Click += async (_, _) => await RescanSidebarSourceAsync(row);
        report.Click += async (_, _) => await ShowScanDetailsAsync(row);
        delete.Click += async (_, _) => await DeleteSidebarSourceAsync(row);
        menu.Items.Add(scan);
        menu.Items.Add(report);
        menu.Items.Add(delete);
        menu.Opening += (_, _) =>
        {
            scan.IsEnabled = delete.IsEnabled = !busy;
            report.IsEnabled = row.DataContext is Navigation { Source: long source } && scanSummaries.ContainsKey(source);
        };
        row.ContextFlyout = menu;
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
