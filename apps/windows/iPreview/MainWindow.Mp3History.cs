using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;

namespace IPreview;

public sealed partial class MainWindow
{
    private async Task<string?> ShowMp3HistoryAsync(Media item)
    {
        var status = HistoryText("正在读取…");
        AutomationProperties.SetLiveSetting(status, AutomationLiveSetting.Polite);
        var list = new ListView { MaxHeight = 310, SelectionMode = ListViewSelectionMode.Single };
        var panel = new StackPanel { Spacing = 12, Children = { HistoryText(item.FileName), status, list } };
        var dialog = new ContentDialog
        {
            Title = "编辑历史",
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
                var versions = await Task.Run(() => catalog.ReadMp3MetadataHistory(item));
                if (closed)
                    return;

                status.Text = versions.Count == 0 ? "暂无编辑历史" : "";
                status.Visibility = versions.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
                foreach (var version in versions)
                {
                    var clock = DateTimeOffset.FromUnixTimeMilliseconds(version.Timestamp).ToLocalTime();
                    var action = version.Restores is null ? "保存" : "恢复";
                    var row = new StackPanel
                    {
                        Spacing = 4,
                        Children =
                        {
                            HistoryText($"{clock:G}  {action}", selectable: false),
                            HistoryText($"标题  {HistoryValue(version.BeforeTitle)} → {HistoryValue(version.AfterTitle)}", selectable: false),
                            HistoryText($"艺人  {HistoryValue(version.BeforeArtist)} → {HistoryValue(version.AfterArtist)}", selectable: false),
                        },
                    };
                    list.Items.Add(new ListViewItem { Content = row, Tag = version });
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
        return await dialog.ShowAsync() == ContentDialogResult.Primary &&
            list.SelectedItem is ListViewItem { Tag: Mp3MetadataVersion version }
            ? await ShowMp3RollbackAsync(item, version) : null;
    }

    private async Task<string?> ShowMp3RollbackAsync(Media item, Mp3MetadataVersion version)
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
        Mp3MetadataRollback? plan = null;
        string? backup = null;
        dialog.Closing += (_, args) => args.Cancel = saving;
        dialog.Closed += (_, _) => closed = true;
        dialog.Opened += async (_, _) =>
        {
            try
            {
                var catalog = Database;
                var prepared = await Task.Run(() => catalog.PreviewMp3MetadataRollback(item, version));
                if (closed)
                    return;
                plan = prepared;
                details.Children.Add(HistoryText($"当前标题  {HistoryValue(plan.Edit.Title)}"));
                details.Children.Add(HistoryText($"恢复为  {HistoryValue(plan.Version.BeforeTitle)}"));
                details.Children.Add(HistoryText($"当前艺人  {HistoryValue(plan.Edit.Artist)}"));
                details.Children.Add(HistoryText($"恢复为  {HistoryValue(plan.Version.BeforeArtist)}"));
                status.Text = "恢复前会保留当前完整原件。";
                panel.Children.Add(Mp3BackupLink(plan.OriginalBackup, status));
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
                    backup = await Task.Run(() => catalog.RollbackMp3Metadata(confirmed));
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
        return await dialog.ShowAsync() == ContentDialogResult.Primary ? backup : null;
    }

    private static TextBlock HistoryText(string text, bool selectable = true) =>
        new() { Text = text, TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = selectable };

    private static string HistoryValue(string value) => string.IsNullOrEmpty(value) ? "未提供" : value;
}
