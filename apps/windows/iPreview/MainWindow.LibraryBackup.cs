using System.Runtime.InteropServices;
using System.Text.Json;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Automation;
using Pickers = Microsoft.Windows.Storage.Pickers;

namespace IPreview;

public sealed partial class MainWindow
{
    private readonly DispatcherTimer backupCalendar = new() { Interval = TimeSpan.FromMinutes(1) };
    private string? automaticBackupFolder;
    private DateOnly? lastBackupAttemptDay;

    private async Task<string?> PickBackupDestination(string name, string extension, string category)
    {
        var picker = new Pickers.FileSavePicker(AppWindow.Id)
        {
            SuggestedFileName = name,
            DefaultFileExtension = extension,
            SuggestedStartLocation = Pickers.PickerLocationId.DocumentsLibrary
        };
        picker.FileTypeChoices.Add(category, [extension]);
        return (await picker.PickSaveFileAsync())?.Path;
    }

    private async void ExportLibraryBackup(object sender, RoutedEventArgs args)
    {
        if (busy || catalog is null)
            return;
        SetBusy(true);
        try
        {
            var path = await PickBackupDestination($"iPreview-资料库-{DateTime.Now:yyyy-MM-dd-HHmmss}", ".json", "iPreview 备份");
            if (path is null)
                return;
            Database.ExportPortableLibrary(path);
            ShowNotice("资料库已导出", path, InfoBarSeverity.Success);
        }
        catch (Exception error) when (LibraryBackupFailure(error))
        {
            ShowNotice("无法导出资料库", error.Message);
        }
        finally
        {
            SetBusy(false);
        }
    }

    private async void RecoverLibraryBackup(object sender, RoutedEventArgs args)
    {
        if (busy || catalog is null)
            return;
        SetBusy(true);
        try
        {
            if (!Database.CanRestorePortableLibrary)
            {
                ShowNotice("仅可恢复到空资料库", "请在空的 iPreview 资料库中打开备份。", InfoBarSeverity.Warning);
                return;
            }

            var picker = new Pickers.FileOpenPicker(AppWindow.Id)
            {
                SuggestedStartLocation = Pickers.PickerLocationId.DocumentsLibrary
            };
            picker.FileTypeFilter.Add(".json");
            var file = await picker.PickSingleFileAsync();
            if (file is null)
                return;
            var document = await Task.Run(() => PortableLibrary.Read(file.Path));
            var preview = await AskPortableRestore(document);
            if (preview is null)
                return;
            Database.RestorePortableLibrary(preview);
            Reload(destination: Library);
            var missing = preview.Sources.Sum(source => source.Missing.Count);
            ShowNotice("资料库已恢复", missing > 0 ? $"保留了 {missing} 项离线媒体引用。" : "全部媒体已匹配。",
                InfoBarSeverity.Success);
        }
        catch (Exception error) when (LibraryBackupFailure(error))
        {
            ShowNotice("无法恢复资料库", error.Message);
        }
        finally
        {
            SetBusy(false);
        }
    }

    private async Task<PortableRestorePreview?> AskPortableRestore(PortableLibrary document)
    {
        var database = Database;
        var mappings = new Dictionary<long, string>();
        var preview = database.PreviewPortableRestore(document, mappings);
        var choosing = false;
        var form = new StackPanel { Spacing = 12 };
        var error = new InfoBar { IsClosable = true, Severity = InfoBarSeverity.Error };
        var content = new StackPanel { Spacing = 8 };
        content.Children.Add(new TextBlock
        {
            Text = "为每个来源选择媒体目录。缺失的媒体保留原有引用，之后可重新扫描。",
            TextWrapping = TextWrapping.Wrap
        });
        content.Children.Add(error);
        content.Children.Add(form);
        var dialog = OrganizationDialog("恢复预览", content);
        dialog.CloseButtonText = "取消";
        dialog.PrimaryButtonText = "恢复";
        Render();
        return await dialog.ShowAsync() == ContentDialogResult.Primary ? preview : null;

        void Render()
        {
            dialog.IsPrimaryButtonEnabled = preview.Ready;
            form.Children.Clear();
            foreach (var source in preview.Sources)
            {
                var title = source.Source.DisplayName ?? source.Source.RootName;
                var entry = new StackPanel { Spacing = 5 };
                entry.Children.Add(new TextBlock { Text = title, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold });
                var choose = new Button { Content = source.RootPath is null ? "选择目录…" : "更改目录…" };
                AutomationProperties.SetName(choose, $"选择「{title}」的媒体目录");
                choose.Click += async (_, _) => await MapSource(source.Source.Id);
                entry.Children.Add(choose);
                if (source.RootPath is { } folder)
                    entry.Children.Add(new TextBlock { Text = folder, TextWrapping = TextWrapping.Wrap });
                if (source.RootPath is not null)
                {
                    var details = new StackPanel { Spacing = 5 };
                    if (source.Found.Count > 0)
                        details.Children.Add(BackupPathList("已匹配", source.Found));
                    if (source.Missing.Count > 0)
                        details.Children.Add(BackupPathList("缺失", source.Missing));
                    entry.Children.Add(new Expander
                    {
                        Header = $"已匹配 {source.Found.Count} 项，缺失 {source.Missing.Count} 项",
                        Content = details
                    });
                }
                form.Children.Add(entry);
            }
            foreach (var collection in preview.Collections)
                form.Children.Add(new TextBlock
                {
                    Text = $"{collection.Name} · {collection.Found} 项匹配，{collection.Missing} 项待匹配",
                    TextWrapping = TextWrapping.Wrap
                });
        }

        async Task MapSource(long id)
        {
            if (choosing)
                return;
            choosing = true;
            form.IsHitTestVisible = false;
            dialog.IsPrimaryButtonEnabled = false;
            error.IsOpen = false;
            try
            {
                var picker = new Pickers.FolderPicker(AppWindow.Id);
                var selected = await picker.PickSingleFolderAsync();
                if (selected is null)
                    return;
                var proposed = new Dictionary<long, string>(mappings) { [id] = selected.Path };
                var next = await Task.Run(() => database.PreviewPortableRestore(document, proposed));
                mappings = proposed;
                preview = next;
                Render();
            }
            catch (Exception exception) when (LibraryBackupFailure(exception))
            {
                error.Title = "无法映射媒体来源";
                error.Message = exception.Message;
                error.IsOpen = true;
            }
            finally
            {
                choosing = false;
                form.IsHitTestVisible = true;
                dialog.IsPrimaryButtonEnabled = preview.Ready;
            }
        }
    }

    private static TextBlock BackupPathList(string title, IReadOnlyList<string> paths) => new()
    {
        Text = title + Environment.NewLine + string.Join(Environment.NewLine, paths),
        TextWrapping = TextWrapping.Wrap
    };

    private void StartLibraryBackupUpdates()
    {
        Database.LibraryWriteCompleted += SaveLibraryAfterWrite;
        backupCalendar.Tick += (_, _) =>
        {
            if (lastBackupAttemptDay != DateOnly.FromDateTime(DateTime.Now))
                SaveLibraryAfterWrite();
        };
        Closed += (_, _) => backupCalendar.Stop();
        try
        {
            automaticBackupFolder = Database.AutomaticBackupFolder;
        }
        catch (Exception error) when (LibraryBackupFailure(error))
        {
            ShowNotice("无法读取自动备份设置", error.Message);
        }
        EndAutomaticBackup.Visibility = automaticBackupFolder is null ? Visibility.Collapsed : Visibility.Visible;
        if (automaticBackupFolder is not null)
        {
            SaveLibraryAfterWrite();
            backupCalendar.Start();
        }
    }

    private void SaveLibraryAfterWrite()
    {
        if (automaticBackupFolder is not { } directory || catalog is null)
            return;
        var day = DateOnly.FromDateTime(DateTime.Now);
        lastBackupAttemptDay = day;
        try
        {
            Database.SaveAutomaticBackup(directory, day);
            ToolTipService.SetToolTip(LibraryBackupButton, "资料库备份");
        }
        catch (Exception error) when (LibraryBackupFailure(error))
        {
            ToolTipService.SetToolTip(LibraryBackupButton, $"自动备份失败。{error.Message}");
            ShowNotice("自动备份失败", error.Message);
        }
    }

    private async void ChooseAutomaticBackupFolder(object sender, RoutedEventArgs args)
    {
        if (busy || catalog is null)
            return;
        SetBusy(true);
        try
        {
            var picker = new Pickers.FolderPicker(AppWindow.Id);
            var selected = await picker.PickSingleFolderAsync();
            if (selected is null)
                return;
            var day = DateOnly.FromDateTime(DateTime.Now);
            Database.SaveAutomaticBackup(selected.Path, day);
            Database.SetAutomaticBackupFolder(selected.Path);
            automaticBackupFolder = selected.Path;
            lastBackupAttemptDay = day;
            backupCalendar.Start();
            EndAutomaticBackup.Visibility = Visibility.Visible;
            ToolTipService.SetToolTip(LibraryBackupButton, "资料库备份");
            ShowNotice("已启用自动备份", selected.Path, InfoBarSeverity.Success);
        }
        catch (Exception error) when (LibraryBackupFailure(error))
        {
            ShowNotice("无法启用自动备份", error.Message);
        }
        finally
        {
            SetBusy(false);
        }
    }

    private void DisableAutomaticBackup(object sender, RoutedEventArgs args)
    {
        if (busy || catalog is null)
            return;
        try
        {
            Database.SetAutomaticBackupFolder(null);
            automaticBackupFolder = null;
            backupCalendar.Stop();
            EndAutomaticBackup.Visibility = Visibility.Collapsed;
            ToolTipService.SetToolTip(LibraryBackupButton, "资料库备份");
            ShowNotice("自动备份已关闭", "已有备份仍保留。", InfoBarSeverity.Informational);
        }
        catch (Exception error) when (LibraryBackupFailure(error))
        {
            ShowNotice("无法关闭自动备份", error.Message);
        }
    }

    private Task BeginCompatibilityRecovery(CatalogCompatibilityException failure)
    {
        var backup = new Button { Content = "备份旧库…" };
        backup.Click += async (_, _) => await ShowCompatibilityBackup(failure.DatabasePath, failure.Message, picosmic: false);
        Notice.ActionButton = backup;
        ShowNotice("旧资料库需要迁移", failure.Message, InfoBarSeverity.Warning);
        return ShowCompatibilityBackup(failure.DatabasePath, failure.Message, picosmic: false);
    }

    private async Task ShowCompatibilityBackup(string original, string reason, bool picosmic)
    {
        var message = new StackPanel { Spacing = 8 };
        message.Children.Add(new TextBlock { Text = reason, TextWrapping = TextWrapping.Wrap });
        message.Children.Add(new TextBlock { Text = original, TextWrapping = TextWrapping.Wrap });
        message.Children.Add(new TextBlock
        {
            Text = "可先保全 SQLite 快照。" +
                (picosmic ? "请用旧版 picosmic 导出 JSON，再在空的 iPreview 资料库中恢复。"
                    : "若能打开旧库的原版应用支持导出 JSON，可在导出后使用空的 iPreview 资料库恢复。"),
            TextWrapping = TextWrapping.Wrap
        });
        var feedback = new InfoBar { IsClosable = false };
        message.Children.Add(feedback);
        var dialog = OrganizationDialog("旧资料库需要迁移", message);
        dialog.PrimaryButtonText = "备份旧库…";
        dialog.CloseButtonText = "关闭";
        while (await dialog.ShowAsync() == ContentDialogResult.Primary)
        {
            try
            {
                var picker = new Pickers.FolderPicker(AppWindow.Id);
                var folder = await picker.PickSingleFolderAsync();
                if (folder is null)
                    continue;
                var unique = Guid.NewGuid().ToString("N")[..8];
                var destination = Path.Combine(folder.Path, $"iPreview-旧库快照-{DateTime.Now:yyyy-MM-dd-HHmmss}-{unique}.sqlite3");
                await Task.Run(() => Catalog.SaveCompatibilityBackup(original, destination));
                feedback.Title = "旧资料库快照已保全";
                feedback.Message = destination;
                feedback.Severity = InfoBarSeverity.Success;
            }
            catch (Exception error) when (LibraryBackupFailure(error))
            {
                feedback.Title = "无法保全旧资料库快照";
                feedback.Message = error.Message;
                feedback.Severity = InfoBarSeverity.Error;
            }
            feedback.IsOpen = true;
        }
    }

    private static bool LibraryBackupFailure(Exception error) =>
        error is IOException or InvalidDataException or UnauthorizedAccessException or InvalidOperationException or
            ArgumentException or JsonException or COMException;
}
