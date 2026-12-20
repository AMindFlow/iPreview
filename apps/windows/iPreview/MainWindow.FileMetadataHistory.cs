using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Documents;
using Microsoft.UI.Xaml.Media;
using Windows.UI;
using Windows.UI.ViewManagement;

namespace IPreview;

public sealed partial class MainWindow
{
    private async Task ShowFileMetadataHistoryAsync(Media item)
    {
        var status = HistoryText("正在读取…");
        AutomationProperties.SetLiveSetting(status, AutomationLiveSetting.Polite);
        var list = new ListView { MaxHeight = 310, SelectionMode = ListViewSelectionMode.Single };
        var panel = new StackPanel { Spacing = 12, Children = { HistoryText(item.FileName), status, list } };
        var dialog = new ContentDialog
        {
            Title = "历史",
            XamlRoot = Root.XamlRoot,
            RequestedTheme = Root.RequestedTheme,
            Content = panel,
            PrimaryButtonText = "恢复此前版本…",
            IsPrimaryButtonEnabled = false,
            CloseButtonText = "返回",
            DefaultButton = ContentDialogButton.Close,
        };
        var closed = false;
        dialog.Closed += (_, _) => closed = true;
        list.SelectionChanged += (_, _) => dialog.IsPrimaryButtonEnabled = list.SelectedItem is ListViewItem;
        dialog.Opened += async (_, _) =>
        {
            try
            {
                var catalog = Database;
                var versions = await Task.Run(() => catalog.ReadFileMetadataHistory(item));
                if (closed)
                    return;

                status.Text = versions.Count == 0 ? "暂无历史" : "";
                status.Visibility = versions.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
                foreach (var version in versions)
                {
                    var clock = DateTimeOffset.FromUnixTimeMilliseconds(version.Timestamp).ToLocalTime();
                    var action = version.Restores is null ? "保存" : "恢复";
                    var row = new StackPanel { Spacing = 4, Padding = new Thickness(0, 6, 0, 6) };
                    if (list.Items.Count != 0)
                        row.Children.Add(HistorySeparator());
                    row.Children.Add(HistoryText($"{clock:G}  {action}", selectable: false));
                    row.Children.Add(HistoryDiff("标题", version.BeforeTitle, version.AfterTitle));
                    row.Children.Add(HistoryDiff("艺人", version.BeforeArtist, version.AfterArtist));
                    list.Items.Add(new ListViewItem
                    {
                        Content = row,
                        Tag = version,
                        HorizontalContentAlignment = HorizontalAlignment.Stretch,
                    });
                }
            }
            catch (Exception error) when (MediaFailure(error) || error is InvalidOperationException)
            {
                if (!closed)
                {
                    status.Visibility = Visibility.Visible;
                    status.Text = error.Message;
                }
            }
        };
        if (await dialog.ShowWithShortcutTipsAsync() == ContentDialogResult.Primary &&
            list.SelectedItem is ListViewItem { Tag: FileMetadataVersion version })
            await ShowFileMetadataRollbackAsync(item, version);
    }

    private async Task ShowFileMetadataRollbackAsync(Media item, FileMetadataVersion version)
    {
        var status = HistoryText("正在校验备份…");
        AutomationProperties.SetLiveSetting(status, AutomationLiveSetting.Polite);
        var details = new StackPanel { Spacing = 6 };
        var panel = new StackPanel { Spacing = 12, Children = { HistoryText(item.FileName), details, status } };
        var dialog = new ContentDialog
        {
            Title = "恢复标题和艺人",
            XamlRoot = Root.XamlRoot,
            RequestedTheme = Root.RequestedTheme,
            Content = panel,
            PrimaryButtonText = "确认恢复",
            IsPrimaryButtonEnabled = false,
            CloseButtonText = "取消",
            DefaultButton = ContentDialogButton.Close,
        };
        var closed = false;
        var saving = false;
        FileMetadataRollback? plan = null;
        dialog.Closing += (_, args) => args.Cancel = saving;
        dialog.Closed += (_, _) => closed = true;
        dialog.Opened += async (_, _) =>
        {
            try
            {
                var catalog = Database;
                var prepared = await Task.Run(() => catalog.PreviewFileMetadataRollback(item, version));
                if (closed)
                    return;
                plan = prepared;
                details.Children.Add(HistoryComparison("当前标题", plan.Edit.Title, plan.Version.BeforeTitle, previous: true));
                details.Children.Add(HistoryComparison("恢复为", plan.Version.BeforeTitle, plan.Edit.Title, previous: false, field: "标题"));
                details.Children.Add(HistoryComparison("当前艺人", plan.Edit.Artist, plan.Version.BeforeArtist, previous: true));
                details.Children.Add(HistoryComparison("恢复为", plan.Version.BeforeArtist, plan.Edit.Artist, previous: false, field: "艺人"));
                status.Text = "恢复前会保留当前完整原件。";
                panel.Children.Add(FileMetadataBackupLink(item, plan.Version, status));
                dialog.IsPrimaryButtonEnabled = true;
            }
            catch (Exception error) when (MediaFailure(error) || error is InvalidOperationException)
            {
                if (!closed)
                    status.Text = error.Message;
            }
        };
        dialog.PrimaryButtonClick += async (_, args) =>
        {
            var deferral = args.GetDeferral();
            saving = true;
            dialog.IsPrimaryButtonEnabled = false;
            status.Text = "正在恢复…";
            try
            {
                var catalog = Database;
                if (plan is { } confirmed)
                    await Task.Run(() => catalog.RollbackFileMetadata(confirmed));
            }
            catch (Exception error) when (MediaFailure(error) || error is InvalidOperationException)
            {
                args.Cancel = true;
                status.Text = error.Message;
            }
            finally
            {
                saving = false;
                deferral.Complete();
            }
        };
        await dialog.ShowWithShortcutTipsAsync();
    }

    private static TextBlock HistoryText(string text, bool selectable = true) =>
        new() { Text = text, TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = selectable };

    private static TextBlock HistoryDiff(string field, string before, string after)
    {
        var row = HistoryText("", selectable: false);
        var changed = before != after;
        row.Inlines.Add(new Run { Text = $"{field}  " });
        AddHistoryValue(row, before, changed, previous: true);
        row.Inlines.Add(new Run { Text = " → " });
        AddHistoryValue(row, after, changed, previous: false);
        AutomationProperties.SetName(row, $"{field}，原值 {HistoryValue(before)}，新值 {HistoryValue(after)}");
        return row;
    }

    private static TextBlock HistoryComparison(string label, string value, string other, bool previous, string? field = null)
    {
        var row = HistoryText("");
        row.Inlines.Add(new Run { Text = $"{label}  " });
        AddHistoryValue(row, value, value != other, previous);
        AutomationProperties.SetName(row, $"{field}{label} {HistoryValue(value)}");
        return row;
    }

    private static string HistoryValue(string value) => value.Length == 0 ? "未提供" : value;

    private static void AddHistoryValue(TextBlock row, string value, bool changed, bool previous)
    {
        var run = new Run { Text = HistoryValue(value) };
        row.Inlines.Add(run);
        if (!changed)
            return;

        if (previous)
            run.TextDecorations = Windows.UI.Text.TextDecorations.Strikethrough;
        var light = previous ? Color.FromArgb(255, 180, 35, 24) : Color.FromArgb(255, 17, 99, 41);
        var dark = previous ? Color.FromArgb(255, 252, 165, 165) : Color.FromArgb(255, 134, 239, 172);
        void ApplyContrast()
        {
            if (new AccessibilitySettings().HighContrast)
            {
                run.ClearValue(TextElement.ForegroundProperty);
                return;
            }

            run.Foreground = new SolidColorBrush(row.ActualTheme == ElementTheme.Dark ? dark : light);
        }

        row.Loaded += (_, _) => ApplyContrast();
        row.ActualThemeChanged += (_, _) => ApplyContrast();
    }

    private static Border HistorySeparator()
    {
        var separator = new Border { Height = 1, Margin = new Thickness(0, 0, 0, 4) };
        void ApplyContrast() => separator.Background = new SolidColorBrush(separator.ActualTheme == ElementTheme.Dark
            ? Color.FromArgb(255, 112, 120, 130) : Color.FromArgb(255, 128, 134, 142));
        separator.Loaded += (_, _) => ApplyContrast();
        separator.ActualThemeChanged += (_, _) => ApplyContrast();
        return separator;
    }
}
