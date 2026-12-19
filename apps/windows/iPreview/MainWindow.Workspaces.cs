using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Markup;
using Pickers = Microsoft.Windows.Storage.Pickers;

namespace IPreview;

public sealed partial class MainWindow
{
    private WorkspaceStore? workspaceStore;
    private WorkspaceSession? workspaceSession;
    private WorkspaceLease? isolatedWorkspaceLease;
    private bool workspaceChangePending;

    private async void OpenCatalog(object sender, RoutedEventArgs args)
    {
        Root.Loaded -= OpenCatalog;
        SetBusy(false);
        var localAppData = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
        var isolated = Environment.GetEnvironmentVariable("IPREVIEW_DATA_DIR");
        if (!string.IsNullOrEmpty(isolated))
        {
            try
            {
                var directory = Directory.CreateDirectory(isolated).FullName;
                isolatedWorkspaceLease = WorkspaceLease.Acquire(directory);
                try { ActivateCatalog(new Catalog(directory), null); }
                catch
                {
                    isolatedWorkspaceLease.Dispose();
                    isolatedWorkspaceLease = null;
                    throw;
                }
            }
            catch (CatalogCompatibilityException error) { await BeginCompatibilityRecovery(error); }
            catch (Exception error) when (WorkspaceFailure(error)) { ShowNotice("无法打开媒体库", error.Message); }
            return;
        }

        workspaceStore = new WorkspaceStore(Path.Combine(localAppData, "iPreview"),
            Path.Combine(localAppData, "iPreview.Workspaces"), AppContext.BaseDirectory);
        var state = WorkspaceState.Empty;
        string? errorMessage = null;
        CatalogCompatibilityException? compatibilityFailure = null;
        try
        {
            state = workspaceStore.Read();
            var last = state.Last ?? (workspaceStore.HasDefaultCatalog() ? workspaceStore.DefaultPath : null);
            if (last is not null)
                await ChangeWorkspace(last, allowCreation: false);
        }
        catch (CatalogCompatibilityException error)
        {
            compatibilityFailure = error;
        }
        catch (Exception error) when (WorkspaceFailure(error))
        {
            errorMessage = state.Last is { } unavailable ? $"{unavailable}\n{error.Message}" : error.Message;
        }

        if (workspaceSession is null)
            await ChooseStartupWorkspace(state, errorMessage, compatibilityFailure);
        if (workspaceSession is not null && Database.CanRestorePortableLibrary &&
            PicosmicBackup.FindDefaultDatabase(localAppData) is { } oldLibrary)
            await ShowCompatibilityBackup(oldLibrary, "发现旧版 picosmic 资料库。", picosmic: true);
    }

    private async Task ChangeWorkspace(string path, bool allowCreation, bool migrate = false,
        CancellationToken cancellation = default, IProgress<WorkspaceMigrationStage>? progress = null)
    {
        var store = workspaceStore ?? throw new InvalidOperationException("工作区尚未就绪。");
        var previous = workspaceSession;
        workspaceChangePending = true;
        SetBusy(true);
        try
        {
            var opened = await Task.Run(() =>
            {
                var session = migrate
                    ? store.Migrate(previous ?? throw new InvalidOperationException("当前工作区尚未就绪。"),
                        path, cancellation, progress)
                    : store.Open(path, allowCreation, previous);
                try
                {
                    store.Remember(session.Path);
                    return session;
                }
                catch
                {
                    session.Dispose();
                    throw;
                }
            });
            ActivateCatalog(opened.Catalog, opened);
        }
        finally
        {
            workspaceChangePending = false;
            SetBusy(false);
        }
    }

    private void ActivateCatalog(Catalog next, WorkspaceSession? session)
    {
        Notice.IsOpen = false;
        Notice.ActionButton = null;
        if (workspaceSession is not null)
        {
            backupTimer.Stop();
            StopSourceMonitoring();
            sourceMonitorLifetime = new();
            searchTagIds.Clear();
            CloseSearch(restoreFocus: false);
            ClearAlbumSelection();
            titleEdit = null;
            SourceNavigation.ItemsSource = null;
            EndMusicSession();
            scanSummaries.Clear();
            workspaceSession.Dispose();
        }

        catalog = next;
        workspaceSession = session;
        Reload(destination: Library);
        StartSourceMonitoring();
        SetBusy(false);
        LibraryHomeButton.Focus(FocusState.Programmatic);
        if (catalog.RenameRecoveryNotice is { } warning)
            ShowNotice("有待恢复的重命名", warning, InfoBarSeverity.Warning);
        StartLibraryBackupUpdates();
    }

    private async Task ChooseStartupWorkspace(WorkspaceState state, string? error,
        CatalogCompatibilityException? compatibilityFailure)
    {
        var store = workspaceStore!;
        var recent = new ListView { SelectionMode = ListViewSelectionMode.Single, MaxHeight = 168 };
        AutomationProperties.SetName(recent, "最近打开");
        foreach (var path in state.Recent)
        {
            var item = new ListViewItem { Tag = path, Content = WorkspaceEntry(path,
                WorkspaceStore.IsAvailable(path) ? null : "不可访问") };
            recent.Items.Add(item);
        }

        var open = new Button { Content = "打开所选", IsEnabled = false };
        ToolTipService.SetToolTip(open, $"打开所选（{shortcuts[Shortcut.OpenRecent]}，最近打开列表）");
        var useDefault = WorkspaceXaml<Button>("Button Style=\"{StaticResource AccentButtonStyle}\"");
        useDefault.Content = "使用默认位置";
        var choose = new Button { Content = "选择目录…" };
        var recentPanel = new StackPanel { Spacing = 8, Padding = new Thickness(16) };
        recentPanel.Children.Add(WorkspaceHeading("最近打开"));
        recentPanel.Children.Add(recent.Items.Count == 0 ? WorkspaceSecondary("暂无历史工作区") : recent);
        recentPanel.Children.Add(open);

        var feedback = new InfoBar { IsClosable = false };
        AutomationProperties.SetLiveSetting(feedback, AutomationLiveSetting.Polite);
        var progress = new ProgressBar { IsIndeterminate = true, Visibility = Visibility.Collapsed };
        var actions = new StackPanel { Spacing = 10, Padding = new Thickness(20, 16, 20, 16) };
        actions.Children.Add(WorkspaceSecondary("工作区保存 iPreview 的目录索引与记录。"));
        actions.Children.Add(feedback);
        actions.Children.Add(WorkspaceAction("默认工作区", WorkspacePath(store.DefaultPath), useDefault));
        actions.Children.Add(WorkspaceAction("选择目录", WorkspaceSecondary("打开已有工作区，或选择空文件夹新建。"), choose));
        actions.Children.Add(progress);

        var divider = WorkspaceXaml<Border>("Border Background=\"{ThemeResource DividerStrokeColorDefaultBrush}\"");
        var content = new Grid();
        content.ColumnDefinitions.Add(new ColumnDefinition());
        content.ColumnDefinitions.Add(new ColumnDefinition());
        content.ColumnDefinitions.Add(new ColumnDefinition());
        content.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        content.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        content.Children.Add(recentPanel);
        content.Children.Add(divider);
        content.Children.Add(actions);
        var scroller = new ScrollViewer
        {
            Content = content, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled,
            MaxHeight = Math.Max(220, Root.ActualHeight - 120)
        };
        var dialog = new ContentDialog
        {
            XamlRoot = Root.XamlRoot, RequestedTheme = Root.RequestedTheme, Title = "选择工作区", Content = scroller,
        };
        dialog.Resources["ContentDialogMaxWidth"] = 740d;
        dialog.Closing += (_, args) => args.Cancel = workspaceSession is null;
        dialog.Opened += (_, _) => useDefault.Focus(FocusState.Programmatic);
        var picking = false;
        if (compatibilityFailure is not null)
            OfferWorkspaceCompatibilityBackup(feedback, compatibilityFailure, SetChoosing);
        else
            SetWorkspaceFeedback(feedback, "无法打开工作区", error, InfoBarSeverity.Warning);
        recent.SelectionChanged += (_, _) => UpdateRecentAction();
        recent.PreviewKeyDown += (_, args) =>
        {
            if (Resolve(args, ShortcutScene.Recent) == Shortcut.OpenRecent && open.IsEnabled)
            {
                args.Handled = true;
                _ = PickOrOpen(open, SelectedRecent(), allowCreation: false);
            }
        };
        open.Click += async (_, _) => await PickOrOpen(open, SelectedRecent(), allowCreation: false);
        useDefault.Click += async (_, _) => await PickOrOpen(useDefault, store.DefaultPath);
        choose.Click += async (_, _) => await PickOrOpen(choose, null);
        Root.SizeChanged += Resize;
        Resize(this, null);
        try { await dialog.ShowWithShortcutTipsAsync(); }
        finally { Root.SizeChanged -= Resize; }

        string? SelectedRecent() => (recent.SelectedItem as ListViewItem)?.Tag as string;

        void UpdateRecentAction()
        {
            open.IsEnabled = !picking && SelectedRecent() is { } path && WorkspaceStore.IsAvailable(path);
        }

        void SetChoosing(bool busy)
        {
            picking = busy;
            recent.IsEnabled = useDefault.IsEnabled = choose.IsEnabled = !busy;
            if (feedback.ActionButton is Control action)
                action.IsEnabled = !busy;
            UpdateRecentAction();
        }

        void Resize(object sender, SizeChangedEventArgs? args)
        {
            var width = Math.Clamp(Root.ActualWidth - 72, 260, 680);
            content.Width = width;
            var split = width >= 600;
            content.ColumnDefinitions[0].Width = split ? new GridLength(232) : new GridLength(1, GridUnitType.Star);
            content.ColumnDefinitions[1].Width = new GridLength(split ? 1 : 0);
            content.ColumnDefinitions[2].Width = split ? new GridLength(1, GridUnitType.Star) : new GridLength(0);
            divider.Visibility = split ? Visibility.Visible : Visibility.Collapsed;
            Grid.SetColumn(divider, 1);
            Grid.SetColumn(actions, split ? 2 : 0);
            Grid.SetRow(recentPanel, split ? 0 : 1);
        }

        async Task PickOrOpen(Button trigger, string? path, bool allowCreation = true)
        {
            if (picking)
                return;
            var focus = trigger;
            SetChoosing(true);
            try
            {
                path ??= await PickLocalFolderAsync();
                if (path is null)
                    return;
                progress.Visibility = Visibility.Visible;
                await ChangeWorkspace(path, allowCreation);
                dialog.Hide();
            }
            catch (CatalogCompatibilityException failure)
            {
                focus = OfferWorkspaceCompatibilityBackup(feedback, failure, SetChoosing);
            }
            catch (Exception failure) when (WorkspaceFailure(failure))
            {
                SetWorkspaceFeedback(feedback, "无法打开工作区", failure.Message, InfoBarSeverity.Error);
            }
            finally
            {
                SetChoosing(false);
                progress.Visibility = Visibility.Collapsed;
                if (workspaceSession is null)
                    focus.Focus(FocusState.Programmatic);
            }
        }
    }

    private FrameworkElement WorkspaceSettingsPage(ListView categories)
    {
        var body = new StackPanel { Spacing = 14, Padding = new Thickness(4, 0, 4, 0) };
        var details = new StackPanel { Spacing = 10 };
        var controls = new ContentControl
        {
            Content = details, IsTabStop = false, HorizontalContentAlignment = HorizontalAlignment.Stretch
        };
        var status = new InfoBar { IsClosable = false };
        AutomationProperties.SetLiveSetting(status, AutomationLiveSetting.Polite);
        var progress = new ProgressBar { IsIndeterminate = true, Visibility = Visibility.Collapsed };
        var cancel = new Button { Content = "取消迁移", Visibility = Visibility.Collapsed };
        ToolTipService.SetToolTip(cancel, $"取消迁移（{shortcuts[Shortcut.CancelMigration]}）");
        CancellationTokenSource? cancellation = null;
        cancel.Click += (_, _) => cancellation?.Cancel();
        body.Children.Add(status);
        body.Children.Add(controls);
        body.Children.Add(progress);
        body.Children.Add(cancel);
        body.KeyDown += (_, args) =>
        {
            if (Resolve(args, ShortcutScene.Migration) != Shortcut.CancelMigration || cancellation is null || !cancel.IsEnabled)
                return;
            args.Handled = true;
            cancellation.Cancel();
        };
        Render();
        return body;

        void SetSettingsBusy(bool busy)
        {
            controls.IsEnabled = categories.IsEnabled = !busy;
            if (status.ActionButton is Control action)
                action.IsEnabled = !busy;
        }

        Button Render(WorkspaceState? updated = null, int? removedIndex = null)
        {
            var store = workspaceStore!;
            var current = workspaceSession!;
            details.Children.Clear();
            details.Children.Add(WorkspaceHeading("当前工作区"));
            details.Children.Add(WorkspaceEntry(current.Path, null));

            var activeAvailable = WorkspaceStore.IsAvailable(current.Path);
            if (!activeAvailable)
                details.Children.Add(new InfoBar { IsOpen = true, IsClosable = false,
                    Title = "当前工作区不可访问", Message = "请重新连接目录或切换到其他工作区。",
                    Severity = InfoBarSeverity.Warning });

            var clean = WorkspaceXaml<Button>("Button Style=\"{StaticResource SubtleButtonStyle}\"");
            clean.Content = "清理失效登记";
            clean.Click += async (_, _) => await RemoveRegistrations(clean);
            Button focusAfterRemoval = clean;
            WorkspaceState? displayed;
            string[] recent;
            try
            {
                displayed = updated ?? store.Read();
                recent = displayed.Recent
                    .Where(path => !WorkspaceStore.SamePath(path, current.Path)).ToArray();
            }
            catch (Exception error) when (WorkspaceFailure(error))
            {
                displayed = null;
                recent = [];
                SetWorkspaceFeedback(status, "无法读取工作区记录", error.Message, InfoBarSeverity.Error);
            }
            clean.IsEnabled = recent.Length > 0;
            details.Children.Add(WorkspaceAction(null, WorkspaceHeading("已有工作区"), clean));
            details.Children.Add(WorkspaceSecondary("只移除登记。暂时断开的工作区也会被清理。"));
            if (recent.Length == 0 && displayed is not null)
                details.Children.Add(WorkspaceSecondary("暂无其他工作区"));
            var expectedLast = displayed?.Last;
            for (var index = 0; index < recent.Length; index++)
            {
                var path = recent[index];
                var position = index;
                var name = MediaFiles.FolderName(path);
                var available = WorkspaceStore.IsAvailable(path);
                var change = new Button { Content = "切换", IsEnabled = available };
                AutomationProperties.SetName(change, $"切换到工作区 {name}");
                change.Click += async (_, _) => await Execute(change, path, migrate: false, allowCreation: false);
                var remove = WorkspaceXaml<Button>("Button Style=\"{StaticResource SubtleButtonStyle}\"");
                remove.Content = "移除登记";
                AutomationProperties.SetName(remove, $"移除工作区登记 {name}");
                AutomationProperties.SetHelpText(remove, path);
                remove.Click += async (_, _) => await RemoveRegistrations(remove, path, expectedLast, position);
                var actions = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
                actions.Children.Add(change);
                actions.Children.Add(remove);
                details.Children.Add(WorkspaceAction(null, WorkspaceEntry(path, available ? null : "不可访问"), actions));
                if (removedIndex is int target && index <= target)
                    focusAfterRemoval = remove;
            }

            var choose = new Button { Content = "选择目录…" };
            choose.Click += async (_, _) => await SelectFolder(choose, migrate: false);
            details.Children.Add(WorkspaceAction("选择其他目录",
                WorkspaceSecondary("打开已有工作区，或选择空文件夹新建并切换。"), choose));

            details.Children.Add(WorkspaceHeading("迁移工作区"));
            var move = new Button { Content = "迁移工作区…", IsEnabled = activeAvailable };
            move.Click += async (_, _) => await SelectFolder(move, migrate: true);
            details.Children.Add(WorkspaceAction(null, WorkspaceSecondary("将工作区数据复制到空文件夹，校验后切换。原工作区保留，媒体源文件保持原位置。"), move));
            return recent.Length == 0 ? choose : focusAfterRemoval;
        }

        async Task RemoveRegistrations(Button trigger, string? path = null, string? expectedLast = null, int? position = null)
        {
            if (workspaceChangePending)
                return;
            var current = workspaceSession!.Path;
            var store = workspaceStore!;
            var focus = trigger;
            workspaceChangePending = true;
            SetSettingsBusy(true);
            try
            {
                var (updated, count, block) = await Task.Run(() => path is null
                    ? store.CleanUnavailableRegistrations(current)
                    : store.RemoveRegistration(path, current, expectedLast));
                focus = Render(updated, position);
                var title = path is null ? "清理失效登记" : "移除工作区登记";
                string message;
                if (path is null)
                {
                    message = count == 0 ? "暂无可清理的失效登记。" : $"已清理 {count} 条失效登记。";
                    if (block == WorkspaceRegistrationBlock.InUse)
                        message += "已保留另一实例正在使用的工作区登记。";
                }
                else
                {
                    message = block switch
                    {
                        WorkspaceRegistrationBlock.Promoted => "此工作区刚在另一实例打开，已刷新登记。",
                        WorkspaceRegistrationBlock.InUse => "此工作区正在另一实例使用，登记已保留。",
                        _ => count == 0 ? "此登记已不存在。" : $"已移除「{MediaFiles.FolderName(path)}」的登记。"
                    };
                }
                SetWorkspaceFeedback(status, title, message,
                    count > 0 ? InfoBarSeverity.Success : InfoBarSeverity.Informational);
            }
            catch (Exception error) when (WorkspaceFailure(error))
            {
                SetWorkspaceFeedback(status, path is null ? "无法清理失效登记" : "无法移除工作区登记",
                    error.Message, InfoBarSeverity.Error);
            }
            finally
            {
                workspaceChangePending = false;
                SetSettingsBusy(false);
                if (!focus.Focus(FocusState.Programmatic))
                    categories.Focus(FocusState.Programmatic);
            }
        }

        async Task SelectFolder(Button trigger, bool migrate)
        {
            string? path;
            try
            {
                SetSettingsBusy(true);
                path = await PickLocalFolderAsync();
            }
            catch (Exception error) when (WorkspaceFailure(error))
            {
                SetWorkspaceFeedback(status, "无法选择目录", error.Message, InfoBarSeverity.Error);
                return;
            }
            finally
            {
                SetSettingsBusy(false);
                trigger.Focus(FocusState.Programmatic);
            }

            if (path is null)
                return;
            if (!migrate)
            {
                await Execute(trigger, path, migrate: false, allowCreation: true);
                return;
            }

            var confirm = new Button { Content = "确认迁移" };
            var dismiss = new Button { Content = "取消" };
            var confirmation = new StackPanel { Spacing = 8 };
            confirmation.Children.Add(WorkspaceHeading("迁移到此目录"));
            confirmation.Children.Add(WorkspacePath(path));
            var buttons = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
            buttons.Children.Add(confirm);
            buttons.Children.Add(dismiss);
            confirmation.Children.Add(buttons);
            if (details.Children.LastOrDefault() is StackPanel previous)
                details.Children.Remove(previous);
            details.Children.Add(confirmation);
            dismiss.Click += (_, _) =>
            {
                details.Children.Remove(confirmation);
                trigger.Focus(FocusState.Programmatic);
            };
            confirm.Click += async (_, _) =>
            {
                details.Children.Remove(confirmation);
                await Execute(trigger, path, migrate: true, allowCreation: false);
            };
            confirm.Focus(FocusState.Programmatic);
        }

        async Task Execute(Button trigger, string path, bool migrate, bool allowCreation)
        {
            if (!migrate && string.Equals(workspaceSession?.Path, path, StringComparison.OrdinalIgnoreCase))
                return;
            var focus = trigger;
            SetSettingsBusy(true);
            progress.Visibility = Visibility.Visible;
            cancellation = migrate ? new CancellationTokenSource() : null;
            cancel.IsEnabled = migrate;
            cancel.Visibility = migrate ? Visibility.Visible : Visibility.Collapsed;
            if (migrate)
                cancel.Focus(FocusState.Programmatic);
            var title = migrate ? "正在准备迁移…" : "正在打开工作区…";
            SetWorkspaceFeedback(status, title, path, InfoBarSeverity.Informational);
            try
            {
                var report = new Progress<WorkspaceMigrationStage>(phase =>
                {
                    if (!workspaceChangePending)
                        return;
                    cancel.IsEnabled = phase != WorkspaceMigrationStage.Activating;
                    var message = phase switch
                    {
                        WorkspaceMigrationStage.Copying => "正在复制工作区…",
                        WorkspaceMigrationStage.Verifying => "正在校验工作区…",
                        WorkspaceMigrationStage.Activating => "正在切换工作区…",
                        _ => throw new ArgumentOutOfRangeException(nameof(phase))
                    };
                    SetWorkspaceFeedback(status, message, path, InfoBarSeverity.Informational);
                });
                await ChangeWorkspace(path, allowCreation, migrate, cancellation?.Token ?? default, report);
                SetWorkspaceFeedback(status, migrate ? "迁移完成" : "已打开工作区",
                    migrate ? "原工作区已保留。" : path, InfoBarSeverity.Success);
                Render();
            }
            catch (OperationCanceledException) when (cancellation?.IsCancellationRequested == true)
            {
                SetWorkspaceFeedback(status, "已取消迁移", "当前工作区保持开启。", InfoBarSeverity.Informational);
            }
            catch (CatalogCompatibilityException failure) when (!migrate)
            {
                focus = OfferWorkspaceCompatibilityBackup(status, failure, SetSettingsBusy);
            }
            catch (Exception failure) when (WorkspaceFailure(failure))
            {
                SetWorkspaceFeedback(status, migrate ? "无法迁移工作区" : "无法打开工作区",
                    failure.Message, InfoBarSeverity.Error);
            }
            finally
            {
                cancellation?.Dispose();
                cancellation = null;
                cancel.Visibility = progress.Visibility = Visibility.Collapsed;
                SetSettingsBusy(false);
                if (!focus.Focus(FocusState.Programmatic))
                    categories.Focus(FocusState.Programmatic);
            }
        }
    }

    private async Task<string?> PickLocalFolderAsync(Pickers.PickerLocationId startLocation = Pickers.PickerLocationId.Unspecified)
    {
        var picker = new Pickers.FolderPicker(AppWindow.Id) { SuggestedStartLocation = startLocation };
        return (await picker.PickSingleFolderAsync())?.Path;
    }

    private static bool WorkspaceFailure(Exception error) => LibraryBackupFailure(error);

    private static FrameworkElement WorkspaceEntry(string path, string? state)
    {
        var summary = new StackPanel { Spacing = 3 };
        var name = MediaFiles.FolderName(path);
        summary.Children.Add(WorkspaceHeading(state is null ? name : $"{name}  ·  {state}"));
        summary.Children.Add(WorkspacePath(path));
        return summary;
    }

    private static Grid WorkspaceAction(string? title, FrameworkElement description, FrameworkElement action)
    {
        var row = new Grid { ColumnSpacing = 12, RowSpacing = 5, Padding = new Thickness(0, 5, 0, 5) };
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        row.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        row.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        var copy = new StackPanel { Spacing = 3, VerticalAlignment = VerticalAlignment.Center };
        if (title is not null)
            copy.Children.Add(WorkspaceHeading(title));
        copy.Children.Add(description);
        row.Children.Add(copy);
        row.Children.Add(action);
        action.VerticalAlignment = VerticalAlignment.Center;
        action.HorizontalAlignment = HorizontalAlignment.Right;
        Grid.SetColumn(action, 1);
        row.SizeChanged += (_, args) =>
        {
            var stacked = args.NewSize.Width < 300;
            Grid.SetColumn(action, stacked ? 0 : 1);
            Grid.SetRow(action, stacked ? 1 : 0);
        };
        return row;
    }

    private static TextBlock WorkspaceHeading(string text) => new()
    {
        Text = text, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold, TextWrapping = TextWrapping.Wrap
    };

    private static TextBlock WorkspaceSecondary(string text)
    {
        var label = WorkspaceXaml<TextBlock>("TextBlock Foreground=\"{ThemeResource TextFillColorSecondaryBrush}\"");
        label.Text = text;
        label.TextWrapping = TextWrapping.Wrap;
        return label;
    }

    private static TextBlock WorkspacePath(string path)
    {
        var text = WorkspaceSecondary(path);
        text.TextWrapping = TextWrapping.NoWrap;
        text.TextTrimming = TextTrimming.CharacterEllipsis;
        text.FontSize = 12;
        ToolTipService.SetToolTip(text, path);
        AutomationProperties.SetName(text, path);
        text.SizeChanged += (_, args) =>
        {
            var count = Math.Max(12, (int)(args.NewSize.Width / 7));
            if (path.Length <= count)
            {
                text.Text = path;
                return;
            }
            var leading = (count - 1) / 2;
            text.Text = $"{path[..leading]}…{path[^(count - 1 - leading)..]}";
        };
        return text;
    }

    private static T WorkspaceXaml<T>(string element) where T : DependencyObject =>
        (T)XamlReader.Load($"<{element} xmlns=\"http://schemas.microsoft.com/winfx/2006/xaml/presentation\" />");

    private Button OfferWorkspaceCompatibilityBackup(InfoBar bar, CatalogCompatibilityException failure,
        Action<bool> setBusy)
    {
        var backup = new Button { Content = "备份旧库…" };
        SetWorkspaceFeedback(bar, "旧资料库需要迁移",
            $"{failure.Message}\n{failure.DatabasePath}\n{CompatibilityBackupInstructions}", InfoBarSeverity.Warning, backup);
        backup.Click += async (_, _) =>
        {
            workspaceChangePending = true;
            setBusy(true);
            try
            {
                var destination = await PickAndSaveCompatibilityBackup(failure.DatabasePath);
                if (destination is not null)
                    SetWorkspaceFeedback(bar, "旧资料库快照已保全", destination, InfoBarSeverity.Success, backup);
            }
            catch (Exception error) when (WorkspaceFailure(error))
            {
                SetWorkspaceFeedback(bar, "无法保全旧资料库快照", error.Message, InfoBarSeverity.Error, backup);
            }
            finally
            {
                workspaceChangePending = false;
                setBusy(false);
                backup.Focus(FocusState.Programmatic);
            }
        };
        return backup;
    }

    private static void SetWorkspaceFeedback(InfoBar bar, string title, string? message, InfoBarSeverity severity,
        Button? action = null)
    {
        bar.Title = title;
        bar.Message = message ?? "";
        bar.Severity = severity;
        bar.ActionButton = action;
        bar.IsOpen = message is not null;
    }
}
