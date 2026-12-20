using System.Security;
using System.Text.Json;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.Win32;
using Windows.System;

namespace IPreview;

public sealed partial class MainWindow
{
    private Shortcuts shortcuts = new();
    private const string ShortcutsValue = "KeyboardShortcuts";

    private static string Chord(KeyRoutedEventArgs args)
    {
        if (KeyIsDown(VirtualKey.Menu) || KeyIsDown(VirtualKey.LeftWindows) || KeyIsDown(VirtualKey.RightWindows))
            return "";
        var key = args.Key switch
        {
            VirtualKey.Left => "←",
            VirtualKey.Right => "→",
            VirtualKey.Up => "↑",
            VirtualKey.Down => "↓",
            VirtualKey.Escape => "Esc",
            >= VirtualKey.Number0 and <= VirtualKey.Number9 => ((int)args.Key - (int)VirtualKey.Number0).ToString(),
            _ => args.Key.ToString()
        };
        return (KeyIsDown(VirtualKey.Control) ? "Ctrl+" : "") + (KeyIsDown(VirtualKey.Shift) ? "Shift+" : "") + key;
    }

    private Shortcut Resolve(KeyRoutedEventArgs args, ShortcutScene scene) =>
        args.Handled ? Shortcut.None : shortcuts.Resolve(scene, Chord(args));

    private static string? IsolatedShortcutFile =>
        Environment.GetEnvironmentVariable("IPREVIEW_DATA_DIR") is { Length: > 0 } path
            ? Path.Combine(path, "shortcuts.json") : null;

    private void RestoreShortcuts()
    {
        try
        {
            var json = IsolatedShortcutFile is { } file
                ? (File.Exists(file) ? File.ReadAllText(file) : null)
                : Registry.GetValue(PreferencesKey, ShortcutsValue, null) as string;
            if (json is not null)
                shortcuts = Shortcuts.Load(json);
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or SecurityException or JsonException)
        {
            ShowNotice("无法读取快捷键，已使用默认键位", error.Message, InfoBarSeverity.Warning);
        }
        UpdateShortcutGuide();
    }

    private FrameworkElement ShortcutSettingsPage()
    {
        var panel = new StackPanel { Spacing = 10 };
        var filter = new TextBox { PlaceholderText = "查找动作或按下组合键" };
        filter.TextCompositionStarted += TextCompositionStarted;
        filter.TextCompositionEnded += TextCompositionEnded;
        var lookup = new Button { Content = "按键查找" };
        ToolTipService.SetToolTip(lookup, "按一次要查找的键，包括空格、方向键和编辑键。再次点击取消。");
        var waitingForKey = false;
        void WaitForKey(bool waiting)
        {
            waitingForKey = waiting;
            lookup.Content = waiting ? "请按键…" : "按键查找";
        }
        void Lookup(object sender, KeyRoutedEventArgs args)
        {
            if (IsComposingText || args.Key is VirtualKey.Control or VirtualKey.Shift or VirtualKey.Menu) return;
            var chord = Chord(args);
            if (chord.Length == 0 || !(waitingForKey || Shortcuts.IsLookupCombination(chord))) return;
            args.Handled = true;
            if (args.KeyStatus.WasKeyDown) return;
            WaitForKey(false);
            filter.Text = chord;
            filter.SelectAll();
        }
        lookup.Click += (_, _) =>
        {
            lookup.Focus(FocusState.Programmatic);
            WaitForKey(!waitingForKey);
        };
        lookup.LostFocus += (_, _) => WaitForKey(false);
        lookup.PreviewKeyDown += (_, args) =>
        {
            if (waitingForKey) Lookup(lookup, args);
        };
        filter.PreviewKeyDown += Lookup;
        AutomationProperties.SetName(filter, "查找快捷键动作");
        var resetAll = new Button { Content = "全部恢复默认" };
        var header = new Grid { ColumnSpacing = 8 };
        header.ColumnDefinitions.Add(new ColumnDefinition());
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        header.Children.Add(filter);
        Grid.SetColumn(lookup, 1);
        header.Children.Add(lookup);
        Grid.SetColumn(resetAll, 2);
        header.Children.Add(resetAll);
        panel.Children.Add(header);
        panel.Children.Add(new TextBlock
        {
            Text = "点击键位后按下组合键。支持 Ctrl 或 Ctrl+Shift 配合字母、数字，以及 F2、F3、F5–F9。保留系统和编辑键。",
            TextWrapping = TextWrapping.Wrap
        });
        var failure = new InfoBar { IsClosable = false, Severity = InfoBarSeverity.Error, Title = "无法保存快捷键" };
        panel.Children.Add(failure);
        var results = new StackPanel { Spacing = 6 };
        panel.Children.Add(results);
        var rows = new List<(ShortcutDefinition Action, Button Record, Button Reset)>();

        void Refresh()
        {
            foreach (var (action, record, reset) in rows)
            {
                record.Content = shortcuts[action.Id];
                reset.IsEnabled = shortcuts[action.Id] != action.Default;
            }
            resetAll.IsEnabled = Shortcuts.Actions.Any(a => shortcuts[a.Id] != a.Default);
            UpdateShortcutGuide();
        }

        void Save(Shortcuts updated)
        {
            try
            {
                if (IsolatedShortcutFile is { } file)
                    File.WriteAllText(file, updated.Save());
                else
                    Registry.SetValue(PreferencesKey, ShortcutsValue, updated.Save());
                failure.IsOpen = false;
                shortcuts = updated;
                if (!string.IsNullOrWhiteSpace(filter.Text)) Render();
                Refresh();
            }
            catch (Exception error) when (error is IOException or UnauthorizedAccessException or SecurityException)
            {
                failure.Message = error.Message;
                failure.IsOpen = true;
            }
        }

        void Render()
        {
            results.Children.Clear();
            rows.Clear();
            var query = filter.Text.Trim();
            foreach (var group in Shortcuts.Actions.GroupBy(a => a.Group))
            {
                var matching = group.Where(a => shortcuts.Matches(a, query)).ToArray();
                var native = group.Key == Shortcuts.Editing && (Shortcuts.Native.Contains(query) || group.Key.Contains(query));
                if (matching.Length == 0 && !native) continue;
                results.Children.Add(new TextBlock { Text = group.Key, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold,
                    Margin = new Thickness(0, 8, 0, 2) });
                foreach (var action in matching)
                {
                    var row = new Grid { ColumnSpacing = 6 };
                    row.ColumnDefinitions.Add(new ColumnDefinition());
                    row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                    row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                    row.Children.Add(new TextBlock { Text = action.Title, TextWrapping = TextWrapping.Wrap,
                        VerticalAlignment = VerticalAlignment.Center });
                    var record = new Button { Content = shortcuts[action.Id], MinWidth = 90 };
                    var reset = new Button { Content = "恢复", IsEnabled = shortcuts[action.Id] != action.Default };
                    AutomationProperties.SetName(record, $"修改{action.Title}快捷键");
                    AutomationProperties.SetName(reset, $"恢复{action.Title}默认键位");
                    ToolTipService.SetToolTip(reset, $"恢复为 {action.Default}");
                    Grid.SetColumn(record, 1);
                    Grid.SetColumn(reset, 2);
                    row.Children.Add(record);
                    row.Children.Add(reset);
                    rows.Add((action, record, reset));
                    results.Children.Add(row);
                    var status = new TextBlock { TextWrapping = TextWrapping.Wrap, Visibility = Visibility.Collapsed };
                    AutomationProperties.SetLiveSetting(status, Microsoft.UI.Xaml.Automation.Peers.AutomationLiveSetting.Polite);
                    results.Children.Add(status);
                    var recording = false;
                    void StopRecording()
                    {
                        recording = false;
                        record.Content = shortcuts[action.Id];
                        status.Visibility = Visibility.Collapsed;
                    }
                    void Assign(string chord)
                    {
                        StopRecording();
                        var updated = shortcuts.Copy();
                        if (updated.Change(action.Id, chord) is string message)
                        {
                            status.Text = message;
                            status.Visibility = Visibility.Visible;
                            status.UpdateLayout();
                            status.StartBringIntoView();
                        }
                        else Save(updated);
                    }
                    record.Click += (_, _) =>
                    {
                        if (recording) StopRecording();
                        else
                        {
                            record.Focus(FocusState.Programmatic);
                            recording = true;
                            status.Visibility = Visibility.Collapsed;
                            record.Content = "请按键…";
                        }
                    };
                    record.LostFocus += (_, _) => StopRecording();
                    record.PreviewKeyDown += (_, args) =>
                    {
                        if (!recording) return;
                        args.Handled = true;
                        if (args.KeyStatus.WasKeyDown || args.Key is VirtualKey.Control or VirtualKey.Shift or VirtualKey.Menu)
                            return;
                        if (args.Key == VirtualKey.Escape) StopRecording();
                        else Assign(Chord(args));
                    };
                    reset.Click += (_, _) => Assign(action.Default);
                }
                if (native) results.Children.Add(new TextBlock { Text = Shortcuts.Native, TextWrapping = TextWrapping.Wrap });
            }
            if (results.Children.Count == 0)
                results.Children.Add(new TextBlock { Text = "未找到匹配动作" });
        }
        filter.TextChanged += (_, _) => Render();
        resetAll.Click += (_, _) => Save(new Shortcuts());
        resetAll.IsEnabled = Shortcuts.Actions.Any(a => shortcuts[a.Id] != a.Default);
        Render();
        return panel;
    }

    private void UpdateShortcutGuide()
    {
        ShortcutGuide.Children.Clear();
        foreach (var group in Shortcuts.Actions.GroupBy(a => a.Group))
        {
            var summary = string.Join(" · ", group.Select(a => $"{shortcuts[a.Id]} {a.Title}"));
            if (group.Key == Shortcuts.Editing) summary += " · " + Shortcuts.Native;
            ShortcutGuide.Children.Add(new TextBlock { Text = group.Key, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold });
            ShortcutGuide.Children.Add(new TextBlock { Text = summary, TextWrapping = TextWrapping.Wrap });
        }
        void Tip(FrameworkElement control, string title, Shortcut action) =>
            ToolTipService.SetToolTip(control, $"{title}（{shortcuts[action]}）");
        Tip(GlobalSearchButton, "全局搜索", Shortcut.FindAll);
        Tip(RailSearchButton, "全局搜索", Shortcut.FindAll);
        Tip(BackToSourceFolder, "返回上一层", Shortcut.Parent);
        Tip(CancelSelectionButton, "取消", Shortcut.CancelSelection);
        Tip(ListModeButton, "列表", Shortcut.ListView);
        Tip(GalleryModeButton, "画廊", Shortcut.GalleryView);
        Tip(IconModeButton, "图标", Shortcut.Icons);
        Tip(CloseSearchAction, "关闭搜索", Shortcut.CloseSearch);
        Tip(SearchFiles, "切换文件筛选", Shortcut.Files);
        Tip(SearchDirectories, "切换目录筛选", Shortcut.Directories);
        SearchFiles.Content = $"{shortcuts[Shortcut.Files]} 文件";
        SearchDirectories.Content = $"{shortcuts[Shortcut.Directories]} 目录";
        Tip(WorkExitButton, "退出沉浸模式", Shortcut.LeaveWork);
        var start = $"{shortcuts[Shortcut.Start]} / {shortcuts[Shortcut.StartAlternate]}";
        ToolTipService.SetToolTip(VideoWorkTape, $"打开沉浸浏览并播放（{start}）");
        var pileHelp = $"打开沉浸浏览（{start}），翻图（{shortcuts[Shortcut.PileLeft]} / {shortcuts[Shortcut.PileRight]}）";
        ToolTipService.SetToolTip(VideoWorkPhotoPile, pileHelp);
        AutomationProperties.SetHelpText(VideoWorkPhotoPile, pileHelp);
        AutomationProperties.SetHelpText(WorkPhotoCanvas,
            $"{shortcuts[Shortcut.PhotoLeft]} / {shortcuts[Shortcut.PhotoRight]} 翻页，{shortcuts[Shortcut.PhotoGroup]} 聚焦分组，{shortcuts[Shortcut.PhotoSort]} 聚焦排序");
        Tip(PreviewUp, "向上切换媒体", Shortcut.PreviewUp);
        Tip(PreviewDown, "向下切换媒体", Shortcut.PreviewDown);
        Tip(PreviewLeft, "向左切换媒体", Shortcut.PreviewLeft);
        Tip(PreviewRight, "向右切换媒体", Shortcut.PreviewRight);
        Tip(MusicLock, "锁定或解锁音乐预览", Shortcut.Lock);
        Tip(VideoLock, "锁定或解锁视频预览", Shortcut.Lock);
    }
}
