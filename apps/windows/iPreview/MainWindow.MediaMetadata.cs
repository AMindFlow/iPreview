using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Windows.Storage;
using Windows.System;

namespace IPreview;

public sealed partial class MainWindow
{
    private bool CanShowMediaMetadata => !busy && !SelectingAlbumMembers;

    private void MediaMetadataContainerChanging(ListViewBase sender, ContainerContentChangingEventArgs args)
    {
        var container = args.ItemContainer;
        if (args.InRecycleQueue || args.Item is not Tile tile)
        {
            container.ContextFlyout = null;
            return;
        }

        var menu = new MenuFlyout();
        if (!tile.Media.IsImage)
        {
            var metadata = new MenuFlyoutItem { Text = "媒体元信息" };
            menu.Items.Add(metadata);
            menu.Opening += (_, _) => metadata.IsEnabled = CanShowMediaMetadata;
            metadata.Click += async (_, _) => await ShowMediaMetadataAsync(tile.Media);
        }
        if (tile.Media.Available)
        {
            var trash = new MenuFlyoutItem { Text = "将原文件移到回收站…" };
            menu.Items.Add(trash);
            menu.Opening += (_, _) => trash.IsEnabled = !busy && !SelectingAlbumMembers;
            trash.Click += async (_, _) => await ConfirmMediaTrashAsync(tile.Media);
        }
        container.ContextFlyout = menu.Items.Count > 0 ? menu : null;
    }

    private async Task ShowMediaMetadataAsync(Media item)
    {
        if (!CanShowMediaMetadata)
            return;

        string? backup = null;
        while (true)
        {
            var action = await ShowMediaMetadataPanel(item, backup);
            switch (action)
            {
                case MediaMetadataAction.Edit:
                    backup = await EditMp3Metadata(item) ?? backup;
                    break;
                case MediaMetadataAction.History:
                    backup = await ShowMp3HistoryAsync(item) ?? backup;
                    break;
                default:
                    return;
            }
        }
    }

    private static HyperlinkButton Mp3BackupLink(string backup, TextBlock status)
    {
        var link = new HyperlinkButton { Content = "查看原件备份" };
        link.Click += async (_, _) =>
        {
            try
            {
                if (!await Launcher.LaunchFolderAsync(await StorageFolder.GetFolderFromPathAsync(backup)))
                    status.Text = $"无法打开备份文件夹。备份位置：{backup}";
            }
            catch (Exception error) when (MediaFailure(error))
            {
                status.Text = $"备份位置：{backup}。{error.Message}";
            }
        };
        return link;
    }

    private enum MediaMetadataAction { Close, Edit, History }

    private async Task<MediaMetadataAction> ShowMediaMetadataPanel(Media item, string? backup)
    {
        var values = new TextBlock { Text = "正在读取…", TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true };
        AutomationProperties.SetLiveSetting(values, AutomationLiveSetting.Polite);
        var panel = new StackPanel { Spacing = 12 };
        panel.Children.Add(new TextBlock { Text = item.FileName, TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true });
        panel.Children.Add(values);
        if (backup is not null)
            panel.Children.Add(Mp3BackupLink(backup, values));
        var dialog = new ContentDialog
        {
            XamlRoot = Root.XamlRoot,
            RequestedTheme = Root.RequestedTheme,
            Title = "媒体元信息",
            Content = panel,
            CloseButtonText = "关闭",
            DefaultButton = ContentDialogButton.Close,
        };
        HyperlinkButton? openHistory = null;
        var showingHistory = false;
        if (item.IsAudio && Path.GetExtension(item.FileName).Equals(".mp3", StringComparison.OrdinalIgnoreCase))
        {
            dialog.SecondaryButtonText = "编辑";
            dialog.IsSecondaryButtonEnabled = false;
            openHistory = new HyperlinkButton { Content = "编辑历史", IsEnabled = false };
            openHistory.Click += (_, _) =>
            {
                showingHistory = true;
                dialog.Hide();
            };
            panel.Children.Add(openHistory);
        }

        using var cancellation = new CancellationTokenSource();
        var token = cancellation.Token;
        dialog.Opened += async (_, _) =>
        {
            if (await PopulateMediaMetadataAsync(item, values, token) && !token.IsCancellationRequested &&
                openHistory is not null)
            {
                dialog.IsSecondaryButtonEnabled = true;
                openHistory.IsEnabled = true;
            }
        };
        try
        {
            var result = await dialog.ShowAsync();
            if (showingHistory)
                return MediaMetadataAction.History;
            return result == ContentDialogResult.Secondary ? MediaMetadataAction.Edit : MediaMetadataAction.Close;
        }
        finally
        {
            cancellation.Cancel();
        }
    }

    private async Task<string?> EditMp3Metadata(Media item)
    {
        var status = new TextBlock { Text = "正在读取…", TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true };
        AutomationProperties.SetLiveSetting(status, AutomationLiveSetting.Polite);
        var title = new TextBox { Header = "标题", IsEnabled = false };
        var artist = new TextBox { Header = "艺人", IsEnabled = false };
        var panel = new StackPanel { Spacing = 12, Children = { title, artist, status } };
        var dialog = new ContentDialog
        {
            Title = item.FileName,
            XamlRoot = Root.XamlRoot,
            RequestedTheme = Root.RequestedTheme,
            Content = panel,
            PrimaryButtonText = "保存到源文件",
            IsPrimaryButtonEnabled = false,
            CloseButtonText = "取消",
            DefaultButton = ContentDialogButton.Close,
        };

        Mp3MetadataEdit? edit = null;
        string? backup = null;
        var saving = false;
        var closed = false;
        dialog.Opened += async (_, _) =>
        {
            try
            {
                var catalog = Database;
                var opened = await Task.Run(() => catalog.EditMp3Metadata(item));
                if (closed)
                    return;
                edit = opened;
                title.Text = opened.Title;
                artist.Text = opened.Artist;
                title.IsEnabled = artist.IsEnabled = dialog.IsPrimaryButtonEnabled = true;
                status.Text = "保存前会保留可恢复的原件。";
            }
            catch (Exception error) when (MediaFailure(error) || error is InvalidOperationException)
            {
                if (!closed)
                    status.Text = error.Message;
            }
        };
        dialog.Closing += (_, args) => args.Cancel = saving;
        dialog.Closed += (_, _) => closed = true;
        dialog.PrimaryButtonClick += async (_, args) =>
        {
            var deferral = args.GetDeferral();
            saving = true;
            dialog.IsPrimaryButtonEnabled = false;
            title.IsEnabled = artist.IsEnabled = false;
            var newTitle = title.Text;
            var newArtist = artist.Text;
            try
            {
                var catalog = Database;
                if (edit is { } editing)
                    backup = await Task.Run(() => catalog.SaveMp3Metadata(editing, newTitle, newArtist));
            }
            catch (Exception error) when (MediaFailure(error) || error is InvalidOperationException)
            {
                args.Cancel = true;
                status.Text = error.Message;
                title.IsEnabled = artist.IsEnabled = dialog.IsPrimaryButtonEnabled = true;
            }
            finally
            {
                saving = false;
                deferral.Complete();
            }
        };
        return await dialog.ShowAsync() == ContentDialogResult.Primary ? backup : null;
    }

    private static async Task<bool> PopulateMediaMetadataAsync(Media item, TextBlock values, CancellationToken token)
    {
        StorageFile file;
        try
        {
            file = await OpenMediaFile(item, token);
            if (item.IsAudio)
            {
                using var readable = await file.OpenReadAsync().AsTask(token);
            }
        }
        catch (OperationCanceledException) when (token.IsCancellationRequested)
        {
            return false;
        }
        catch (Exception error) when (MediaFailure(error))
        {
            if (!token.IsCancellationRequested)
                values.Text = "源文件已离线、移动或无法安全读取。";
            return false;
        }

        try
        {
            var metadata = await MediaMetadata.ReadAsync(file, item.Kind, token);
            if (token.IsCancellationRequested)
                return false;

            const string missing = "未提供";
            var size = metadata.Width > 0 && metadata.Height > 0 ? $"{metadata.Width} × {metadata.Height}" : missing;
            var duration = metadata.Duration > TimeSpan.Zero ? FormatTime(metadata.Duration) : missing;
            var details = $"时长  {duration}\n标题  {metadata.Title ?? missing}\n作者  {metadata.Author ?? missing}";
            values.Text = item.IsVideo ? $"分辨率（像素）  {size}\n{details}" : details;
            return true;
        }
        catch (OperationCanceledException) when (token.IsCancellationRequested)
        {
        }
        catch (Exception error) when (error is InvalidDataException || MediaFailure(error))
        {
            if (!token.IsCancellationRequested)
                values.Text = item.IsAudio ? "无法识别音频元信息。" : "无法识别视频元信息。";
        }
        return false;
    }
}
