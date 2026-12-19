using System.Runtime.InteropServices;
using System.Text.Json;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Automation;
using Pickers = Microsoft.Windows.Storage.Pickers;

namespace IPreview;

public sealed partial class MainWindow
{
    private readonly DispatcherTimer backupTimer = new() { Interval = TimeSpan.FromMinutes(1) };
    private LibraryBackupSettings backupSettings = new();
    private string? automaticBackupError;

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

    private async Task ExportLibraryBackup()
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

    private async Task RecoverLibraryBackup()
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
        return await dialog.ShowWithShortcutTipsAsync() == ContentDialogResult.Primary ? preview : null;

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
        backupSettings = new();
        automaticBackupError = null;
        try
        {
            backupSettings = Database.ReadBackupSettings();
        }
        catch (Exception error) when (LibraryBackupFailure(error))
        {
            ShowNotice("无法读取自动备份设置", error.Message);
        }
        if (backupSettings.Directory is not null)
            backupTimer.Start();
        CheckAutomaticBackup();
    }

    private void FinishLibraryBackup()
    {
        backupTimer.Stop();
        CheckAutomaticBackup();
    }

    private void CheckAutomaticBackup()
    {
        if (busy || catalog is null || backupSettings.Directory is null)
            return;
        try
        {
            ApplyAutomaticBackupResult(Database.SaveAutomaticBackupIfDue(backupSettings, DateTimeOffset.Now, TimeZoneInfo.Local));
        }
        catch (Exception error) when (LibraryBackupFailure(error))
        {
            if (error.Message != automaticBackupError)
                ShowNotice("自动备份失败", error.Message);
            automaticBackupError = error.Message;
        }
    }

    private void ApplyAutomaticBackupResult((LibraryBackupSettings Settings, string? PruningWarning) result)
    {
        if (result.Settings == backupSettings)
            return;
        backupSettings = result.Settings;
        automaticBackupError = result.PruningWarning;
        if (result.PruningWarning is { } warning)
            ShowNotice("无法清理旧备份", warning, InfoBarSeverity.Warning);
    }

    private async void ShowSettings(object sender, RoutedEventArgs args)
    {
        if (busy || catalog is null)
            return;
        HideTemporarySidebar();
        var panel = new StackPanel { Spacing = 14 };
        var categories = new ListView
        {
            SelectionMode = ListViewSelectionMode.Single,
            Margin = new Thickness(0, 0, 16, 0)
        };
        AutomationProperties.SetName(categories, "设置分类");
        var generalCategory = new ListViewItem { Content = "常规" };
        categories.Items.Add(generalCategory);
        var shortcutCategory = new ListViewItem { Content = "快捷键" };
        categories.Items.Add(shortcutCategory);
        var backupCategory = new ListViewItem { Content = "备份" };
        categories.Items.Add(backupCategory);
        var workspaceCategory = new ListViewItem { Content = "工作区" };
        if (workspaceSession is not null)
            categories.Items.Add(workspaceCategory);
        categories.SelectedItem = generalCategory;
        var general = GeneralSettingsPage();
        var details = new ScrollViewer
        {
            Content = general,
            HorizontalScrollMode = ScrollMode.Disabled,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            MaxHeight = Math.Max(160, Root.ActualHeight - 205),
            Padding = new Thickness(8, 0, 8, 0)
        };
        var settings = new Grid { Width = Math.Clamp(Root.ActualWidth - 85, 340, 635) };
        settings.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(125) });
        settings.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        settings.Children.Add(categories);
        Grid.SetColumn(details, 1);
        settings.Children.Add(details);
        var dialog = new ContentDialog
        {
            XamlRoot = Root.XamlRoot,
            RequestedTheme = Root.RequestedTheme,
            Title = "设置",
            Content = settings,
            CloseButtonText = "完成",
            DefaultButton = ContentDialogButton.Close
        };
        dialog.Resources["ContentDialogMaxWidth"] = 720d;
        dialog.Closing += (_, args) => args.Cancel = workspaceChangePending;
        Func<Task>? manualAction = null;
        var export = new Button { Content = "导出资料库…" };
        var restore = new Button { Content = "恢复资料库…" };
        export.Click += (_, _) => OpenBackupAction(ExportLibraryBackup);
        restore.Click += (_, _) => OpenBackupAction(RecoverLibraryBackup);
        var manual = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        manual.Children.Add(export);
        manual.Children.Add(restore);
        panel.Children.Add(new TextBlock
        {
            Text = "资料库备份", FontWeight = Microsoft.UI.Text.FontWeights.SemiBold
        });
        panel.Children.Add(manual);
        var frequency = new ComboBox
        {
            Header = "备份频率",
            ItemsSource = BackupInterval.Options,
            DisplayMemberPath = nameof(BackupInterval.Code),
            SelectedItem = BackupInterval.ForCode(backupSettings.Frequency)
        };
        ToolTipService.SetToolTip(frequency, "h 按经过时长，d 和 mo 按本地日历。");
        panel.Children.Add(frequency);
        var location = new TextBlock { TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true };
        panel.Children.Add(location);
        var choose = new Button { Content = "选择自动备份目录…" };
        var stop = new Button { Content = "关闭自动备份" };
        var automatic = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        automatic.Children.Add(choose);
        automatic.Children.Add(stop);
        panel.Children.Add(automatic);
        details.SizeChanged += (_, size) =>
        {
            var direction = size.NewSize.Width < 320 ? Orientation.Vertical : Orientation.Horizontal;
            manual.Orientation = automatic.Orientation = direction;
        };
        var feedback = new InfoBar { IsClosable = false };
        panel.Children.Add(feedback);
        RenderBackupSettings();

        choose.Click += async (_, _) =>
        {
            panel.IsHitTestVisible = false;
            try
            {
                var picker = new Pickers.FolderPicker(AppWindow.Id);
                if (await picker.PickSingleFolderAsync() is { } selected &&
                    !string.Equals(selected.Path, backupSettings.Directory, StringComparison.OrdinalIgnoreCase))
                {
                    var newDirectory = backupSettings with { Directory = selected.Path, LastSuccess = null, MonthlyAnchorDay = null };
                    ApplyAutomaticBackupResult(Database.SaveAutomaticBackupIfDue(newDirectory, DateTimeOffset.Now, TimeZoneInfo.Local));
                    backupTimer.Start();
                    RenderBackupSettings();
                }
            }
            catch (Exception error) when (LibraryBackupFailure(error))
            {
                ShowBackupError(error.Message);
            }
            finally
            {
                panel.IsHitTestVisible = true;
            }
        };

        stop.Click += (_, _) =>
        {
            try
            {
                var disabled = backupSettings with { Directory = null, LastSuccess = null, MonthlyAnchorDay = null };
                Database.SaveBackupSettings(disabled);
                backupSettings = disabled;
                backupTimer.Stop();
                automaticBackupError = null;
                RenderBackupSettings();
            }
            catch (Exception error) when (LibraryBackupFailure(error))
            {
                ShowBackupError(error.Message);
            }
        };

        frequency.SelectionChanged += (_, _) =>
        {
            if (frequency.SelectedItem is not BackupInterval interval || interval.Code == backupSettings.Frequency)
                return;
            try
            {
                var updated = backupSettings.ChangeFrequency(interval.Code, TimeZoneInfo.Local);
                Database.SaveBackupSettings(updated);
                backupSettings = updated;
                CheckAutomaticBackup();
                RenderBackupSettings();
            }
            catch (Exception error) when (LibraryBackupFailure(error))
            {
                frequency.SelectedItem = BackupInterval.ForCode(backupSettings.Frequency);
                ShowBackupError(error.Message);
            }
        };

        categories.SelectionChanged += (_, _) =>
        {
            if (ReferenceEquals(categories.SelectedItem, generalCategory))
            {
                details.Content = general;
            }
            else if (ReferenceEquals(categories.SelectedItem, shortcutCategory))
            {
                details.Content = ShortcutSettingsPage();
            }
            else if (ReferenceEquals(categories.SelectedItem, workspaceCategory))
            {
                details.Content = WorkspaceSettingsPage(categories);
            }
            else
            {
                frequency.SelectedItem = BackupInterval.ForCode(backupSettings.Frequency);
                RenderBackupSettings();
                details.Content = panel;
            }
        };

        await dialog.ShowWithShortcutTipsAsync();
        if (manualAction is not null)
            await manualAction();

        void OpenBackupAction(Func<Task> action)
        {
            manualAction = action;
            dialog.Hide();
        }

        void RenderBackupSettings()
        {
            location.Text = backupSettings.Directory ?? "自动备份未启用";
            stop.IsEnabled = backupSettings.Directory is not null;
            ShowBackupError(automaticBackupError);
        }

        void ShowBackupError(string? message)
        {
            feedback.Title = "自动备份";
            feedback.Message = message ?? "";
            feedback.Severity = InfoBarSeverity.Error;
            feedback.IsOpen = message is not null;
        }
    }

    private const string CompatibilityBackupInstructions =
        "若能打开旧库的原版应用支持导出 JSON，可在导出后使用空的 iPreview 资料库恢复。";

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
                    : CompatibilityBackupInstructions),
            TextWrapping = TextWrapping.Wrap
        });
        var feedback = new InfoBar { IsClosable = false };
        message.Children.Add(feedback);
        var dialog = OrganizationDialog("旧资料库需要迁移", message);
        dialog.PrimaryButtonText = "备份旧库…";
        dialog.CloseButtonText = "关闭";
        while (await dialog.ShowWithShortcutTipsAsync() == ContentDialogResult.Primary)
        {
            try
            {
                var destination = await PickAndSaveCompatibilityBackup(original);
                if (destination is null)
                    continue;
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

    private async Task<string?> PickAndSaveCompatibilityBackup(string original)
    {
        var folder = await PickLocalFolderAsync();
        if (folder is null)
            return null;
        var unique = Guid.NewGuid().ToString("N")[..8];
        var destination = Path.Combine(folder, $"iPreview-旧库快照-{DateTime.Now:yyyy-MM-dd-HHmmss}-{unique}.sqlite3");
        await Task.Run(() => Catalog.SaveCompatibilityBackup(original, destination));
        return destination;
    }

    private static bool LibraryBackupFailure(Exception error) =>
        error is IOException or InvalidDataException or UnauthorizedAccessException or InvalidOperationException or
            ArgumentException or JsonException or COMException;
}
