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
        {
            var metadata = new MenuFlyoutItem { Text = "媒体元信息" };
            menu.Items.Add(metadata);
            menu.Opening += (_, _) =>
            {
                metadata.KeyboardAcceleratorTextOverride = shortcuts[Shortcut.Metadata];
                metadata.IsEnabled = CanShowMediaMetadata && CanEditSelection(tile.Media);
            };
            metadata.Click += async (_, _) => await ShowMediaMetadataAsync(tile.Media);
        }
        if (current.Album is long album)
        {
            var remove = new MenuFlyoutItem { Text = "从合集移除" };
            menu.Items.Add(remove);
            menu.Opening += (_, _) =>
            {
                remove.IsEnabled = CanRemoveAlbumMember(album) && ActiveMediaBrowser.SelectedItems.Count < 2;
                remove.KeyboardAcceleratorTextOverride = shortcuts[Shortcut.Remove];
            };
            remove.Click += (_, _) => RemoveAlbumMember(album, tile.Media.Id);
        }
        else if (tile.Media.Available)
        {
            var trash = new MenuFlyoutItem { Text = "将原文件移到回收站…" };
            menu.Items.Add(trash);
            menu.Opening += (_, _) => trash.IsEnabled = !busy && !SelectingAlbumMembers && ActiveMediaBrowser.SelectedItems.Count < 2;
            trash.Click += async (_, _) => await ConfirmMediaTrashAsync(tile.Media);
        }
        container.ContextFlyout = menu.Items.Count > 0 ? menu : null;
    }

    private List<Media> InformationSelection(Media item)
    {
        if (previewIndex >= 0 || ActiveMediaBrowser.SelectedItems.Count < 2) return [item];
        var items = ActiveMediaBrowser.SelectedItems.Cast<Tile>().Select(t => t.Media).ToList();
        return items.Any(m => m.Id == item.Id) ? items : [item];
    }

    private bool CanEditSelection(Media item)
    {
        var items = InformationSelection(item);
        return items.Count == 1 || items.All(m => m.IsImage);
    }

    private async Task ShowMediaMetadataAsync(Media item)
    {
        if (!CanShowMediaMetadata)
            return;

        if (!CanEditSelection(item))
        {
            ShowNotice("媒体元信息", "批量编辑时请只选择照片。");
            return;
        }
        if (item.IsImage)
        {
            await ShowPhotos(null, InformationSelection(item));
            return;
        }
        while (true)
        {
            var action = await ShowMediaMetadataPanel(item);
            switch (action)
            {
                case MediaMetadataAction.Edit:
                    await EditFileMetadata(item);
                    break;
                case MediaMetadataAction.History:
                    await ShowFileMetadataHistoryAsync(item);
                    break;
                default:
                    return;
            }
        }
    }

    private HyperlinkButton FileMetadataBackupLink(Media item, FileMetadataVersion version, TextBlock status,
        Func<Task>? refresh = null)
    {
        var link = new HyperlinkButton { Content = "查看原件备份" };
        link.Click += async (_, _) =>
        {
            link.IsEnabled = false;
            try
            {
                string backup;
                try
                {
                    var catalog = Database;
                    backup = await Task.Run(() => catalog.FileMetadataBackup(item, version));
                }
                catch (Exception error) when (MediaFailure(error) || error is InvalidOperationException)
                {
                    status.Visibility = Visibility.Visible;
                    status.Text = error.Message;
                    if (refresh is not null)
                        await refresh();
                    return;
                }

                try
                {
                    if (!await Launcher.LaunchFolderAsync(await StorageFolder.GetFolderFromPathAsync(backup)))
                    {
                        status.Visibility = Visibility.Visible;
                        status.Text = $"无法打开备份文件夹。备份位置：{backup}";
                    }
                }
                catch (Exception error) when (MediaFailure(error))
                {
                    status.Visibility = Visibility.Visible;
                    status.Text = $"备份位置：{backup}。{error.Message}";
                }
            }
            finally
            {
                link.IsEnabled = true;
            }
        };
        return link;
    }

    private enum MediaMetadataAction { Close, Edit, History }

    private async Task<MediaMetadataAction> ShowMediaMetadataPanel(Media item)
    {
        var values = new TextBlock { Text = "正在读取…", TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true };
        AutomationProperties.SetLiveSetting(values, AutomationLiveSetting.Polite);
        var panel = new StackPanel { Spacing = 12 };
        panel.Children.Add(new TextBlock { Text = item.FileName, TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true });
        panel.Children.Add(values);
        var dialog = new ContentDialog
        {
            XamlRoot = Root.XamlRoot,
            RequestedTheme = Root.RequestedTheme,
            Title = "媒体元信息",
            Content = panel,
            CloseButtonText = "关闭",
            DefaultButton = ContentDialogButton.Close,
        };
        var showingHistory = false;
        var editable = FileMetadataEdit.EditableExtension(item) is not null;
        var historyStatus = HistoryText("");
        historyStatus.Visibility = Visibility.Collapsed;
        AutomationProperties.SetLiveSetting(historyStatus, AutomationLiveSetting.Polite);
        var historyActions = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 6,
            Visibility = Visibility.Collapsed,
        };
        var openHistory = new HyperlinkButton { Content = "历史" };
        if (editable)
        {
            dialog.SecondaryButtonText = "编辑";
            dialog.IsSecondaryButtonEnabled = false;
            openHistory.Click += (_, _) =>
            {
                showingHistory = true;
                dialog.Hide();
            };
            panel.Children.Add(historyActions);
            panel.Children.Add(historyStatus);
        }

        using var cancellation = new CancellationTokenSource();
        var token = cancellation.Token;

        async Task RefreshHistoryLinks()
        {
            if (token.IsCancellationRequested)
                return;

            historyActions.Visibility = Visibility.Collapsed;
            historyActions.Children.Clear();
            try
            {
                var catalog = Database;
                var latest = await Task.Run(() => catalog.LatestUsableFileMetadataVersion(item));
                if (latest is null || token.IsCancellationRequested)
                    return;
                historyActions.Children.Add(openHistory);
                historyActions.Children.Add(FileMetadataBackupLink(item, latest, historyStatus, RefreshHistoryLinks));
                historyActions.Visibility = Visibility.Visible;
            }
            catch (Exception error) when (MediaFailure(error) || error is InvalidOperationException)
            {
                // The metadata remains available when the history cannot be opened.
            }
        }

        dialog.Opened += async (_, _) =>
        {
            if (await PopulateMediaMetadataAsync(item, values, token) && !token.IsCancellationRequested && editable)
            {
                dialog.IsSecondaryButtonEnabled = true;
                await RefreshHistoryLinks();
            }
        };
        try
        {
            var result = await dialog.ShowWithShortcutTipsAsync();
            if (showingHistory)
                return MediaMetadataAction.History;
            return result == ContentDialogResult.Secondary ? MediaMetadataAction.Edit : MediaMetadataAction.Close;
        }
        finally
        {
            cancellation.Cancel();
        }
    }

    private async Task EditFileMetadata(Media item)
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

        FileMetadataEdit? edit = null;
        var saving = false;
        var closed = false;
        dialog.Opened += async (_, _) =>
        {
            try
            {
                var catalog = Database;
                var opened = await Task.Run(() => catalog.EditFileMetadata(item));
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
                    await Task.Run(() => catalog.SaveFileMetadata(editing, newTitle, newArtist));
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
        await dialog.ShowWithShortcutTipsAsync();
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

        (string Title, string Artist)? writable = null;
        try
        {
            if (FileMetadataEdit.EditableExtension(item) is { } extension && extension != ".mp3")
            {
                try
                {
                    writable = await Task.Run(() => FileMetadataEdit.ReadContainerFields(item, extension), token);
                }
                catch (Exception error) when (MediaFailure(error))
                {
                    // The system reader also recognizes files with containers outside the write-back contract.
                }
            }
            var metadata = await MediaMetadata.ReadAsync(file, item.Kind, token);
            if (token.IsCancellationRequested)
                return false;

            const string missing = "未提供";
            var size = metadata.Width > 0 && metadata.Height > 0 ? $"{metadata.Width} × {metadata.Height}" : missing;
            var duration = metadata.Duration > TimeSpan.Zero ? FormatTime(metadata.Duration) : missing;
            var title = writable is { } fields ? HistoryValue(fields.Title) : metadata.Title ?? missing;
            var details = $"时长  {duration}\n标题  {title}\n作者  {metadata.Author ?? missing}";
            if (writable is { } tags)
                details += $"\n艺人  {HistoryValue(tags.Artist)}";
            values.Text = item.IsVideo ? $"分辨率（像素）  {size}\n{details}" : details;
            return true;
        }
        catch (OperationCanceledException) when (token.IsCancellationRequested)
        {
        }
        catch (Exception error) when (error is InvalidDataException || MediaFailure(error))
        {
            if (!token.IsCancellationRequested)
            {
                values.Text = item.IsAudio ? "无法识别音频元信息。" : "无法识别视频元信息。";
                if (writable is { } tags)
                {
                    values.Text += $"\n标题  {HistoryValue(tags.Title)}\n艺人  {HistoryValue(tags.Artist)}";
                    return true;
                }
            }
        }
        return false;
    }
}
