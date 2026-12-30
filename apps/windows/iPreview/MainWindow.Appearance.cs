using System.Security;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.Win32;

namespace IPreview;

public sealed partial class MainWindow
{
    private const string PreferencesKey = @"HKEY_CURRENT_USER\Software\AMindFlow\iPreview";
    private const string ThemeValue = "Theme";
    private const string SidebarRailValue = "CompactSidebarRail";

    private void RestoreTheme()
    {
        var theme = ElementTheme.Default;
        try
        {
            theme = Registry.GetValue(PreferencesKey, ThemeValue, null) switch
            {
                nameof(ElementTheme.Light) => ElementTheme.Light,
                nameof(ElementTheme.Dark) => ElementTheme.Dark,
                _ => ElementTheme.Default
            };
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or SecurityException)
        {
            ShowNotice("无法读取主题设置", error.Message, InfoBarSeverity.Warning);
        }
        ApplyTheme(theme);
    }

    private void RestoreSidebarPreference()
    {
        try
        {
            compactSidebarRail = Registry.GetValue(PreferencesKey, SidebarRailValue, 0) is 1;
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or SecurityException)
        {
            ShowNotice("无法读取侧边栏设置", error.Message, InfoBarSeverity.Warning);
        }
    }

    private FrameworkElement GeneralSettingsPage()
    {
        var panel = new StackPanel { Spacing = 12 };
        var mode = new ComboBox { Header = "侧边栏收起时", ItemsSource = new[] { "全部收起", "简洁模式" } };
        mode.SelectedIndex = compactSidebarRail ? 1 : 0;
        var feedback = new InfoBar { IsClosable = false, Severity = InfoBarSeverity.Error, Title = "无法保存侧边栏设置" };
        panel.Children.Add(mode);
        panel.Children.Add(feedback);
        if (catalog != null)
        {
            panel.Children.Add(DistrictSettings(catalog));
            panel.Children.Add(HiddenRecommendationSettings(catalog));
        }
        mode.SelectionChanged += (_, _) =>
        {
            var enabled = mode.SelectedIndex == 1;
            if (enabled == compactSidebarRail)
                return;
            try
            {
                Registry.SetValue(PreferencesKey, SidebarRailValue, enabled ? 1 : 0, RegistryValueKind.DWord);
                compactSidebarRail = enabled;
                HideTemporarySidebar();
                ApplyCollapsedSidebarLayout();
                feedback.IsOpen = false;
            }
            catch (Exception error) when (error is IOException or UnauthorizedAccessException or SecurityException)
            {
                mode.SelectedIndex = compactSidebarRail ? 1 : 0;
                feedback.Message = error.Message;
                feedback.IsOpen = true;
            }
        };
        return panel;
    }

    private FrameworkElement DistrictSettings(Catalog db)
    {
        var panel = new StackPanel { Spacing = 8 };
        var state = new TextBlock { FontWeight = Microsoft.UI.Text.FontWeights.SemiBold };
        var note = new TextBlock { TextWrapping = TextWrapping.Wrap,
            Text = "在本工作区离线查找区县。优先采用手填地名，无法匹配的坐标不分组。不会上传位置或修改照片。" };
        var install = new Button { Content = "安装离线边界…" };
        var enable = new Button();
        var remove = new Button { Content = "卸载边界" };
        ToolTipService.SetToolTip(remove, "只移除本工作区的安装副本，保留导入文件及已有合集。");
        var feedback = new TextBlock { TextWrapping = TextWrapping.Wrap };
        panel.Children.Add(state);
        panel.Children.Add(note);
        panel.Children.Add(new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, Children = { install, enable, remove } });
        panel.Children.Add(feedback);
        void Refresh()
        {
            var status = db.DistrictState;
            state.Text = "按区县推荐照片 · " + (status == DistrictStatus.Enabled ? "已启用" :
                status == DistrictStatus.Disabled ? "已安装，未启用" : "未安装");
            install.Visibility = status == DistrictStatus.Absent ? Visibility.Visible : Visibility.Collapsed;
            remove.Visibility = enable.Visibility = status == DistrictStatus.Absent ? Visibility.Collapsed : Visibility.Visible;
            enable.Content = status == DistrictStatus.Enabled ? "停用区县边界" : "启用区县边界";
            feedback.Text = status == DistrictStatus.Absent ? "WGS84 · GeoJSON · 最大 64 MB" : "";
        }
        async Task Apply(Func<Task> operation)
        {
            install.IsEnabled = enable.IsEnabled = remove.IsEnabled = false;
            feedback.Text = "正在处理边界…";
            try { await operation(); Refresh(); RefreshRecommendations(); }
            catch (Exception error) when (LibraryBackupFailure(error)) { Refresh(); feedback.Text = error.Message; }
            finally { install.IsEnabled = enable.IsEnabled = remove.IsEnabled = true; }
        }
        install.Click += async (_, _) => await Apply(async () =>
        {
            var picker = new Microsoft.Windows.Storage.Pickers.FileOpenPicker(AppWindow.Id);
            picker.FileTypeFilter.Add(".geojson");
            picker.FileTypeFilter.Add(".json");
            var file = await picker.PickSingleFileAsync();
            if (file != null) await Task.Run(() => db.InstallDistricts(file.Path));
        });
        enable.Click += async (_, _) => await Apply(() => Task.Run(() => db.EnableDistricts(db.DistrictState != DistrictStatus.Enabled)));
        remove.Click += async (_, _) => await Apply(() => Task.Run(db.UninstallDistricts));
        Refresh();
        return panel;
    }

    private void ChangeTheme(object sender, RoutedEventArgs args)
    {
        var option = (RadioMenuFlyoutItem)sender;
        var theme = Enum.Parse<ElementTheme>((string)option.Tag);
        try
        {
            Registry.SetValue(PreferencesKey, ThemeValue, theme.ToString());
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or SecurityException)
        {
            ApplyTheme(Root.RequestedTheme);
            ShowNotice("无法保存主题设置", error.Message);
            return;
        }
        ApplyTheme(theme);
    }

    private void ApplyTheme(ElementTheme theme)
    {
        Root.RequestedTheme = theme;
        AppWindow.TitleBar.PreferredTheme = theme switch
        {
            ElementTheme.Light => TitleBarTheme.Light,
            ElementTheme.Dark => TitleBarTheme.Dark,
            _ => TitleBarTheme.UseDefaultAppMode
        };
        SystemThemeOption.IsChecked = theme == ElementTheme.Default;
        LightThemeOption.IsChecked = theme == ElementTheme.Light;
        DarkThemeOption.IsChecked = theme == ElementTheme.Dark;
        var option = theme switch
        {
            ElementTheme.Light => LightThemeOption,
            ElementTheme.Dark => DarkThemeOption,
            _ => SystemThemeOption
        };
        var label = $"主题：{option.Text}";
        AutomationProperties.SetName(ThemeButton, label);
        ToolTipService.SetToolTip(ThemeButton, label);
        AutomationProperties.SetName(SidebarRailThemeButton, label);
        ToolTipService.SetToolTip(SidebarRailThemeButton, label);
    }
}
