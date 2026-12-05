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
        var mode = new ComboBox { Header = "收起侧边栏时", ItemsSource = new[] { "完全隐藏", "紧凑图标栏" } };
        mode.SelectedIndex = compactSidebarRail ? 1 : 0;
        var feedback = new InfoBar { IsClosable = false, Severity = InfoBarSeverity.Error, Title = "无法保存侧边栏设置" };
        panel.Children.Add(mode);
        panel.Children.Add(feedback);
        mode.SelectionChanged += (_, _) =>
        {
            var enabled = mode.SelectedIndex == 1;
            if (enabled == compactSidebarRail)
                return;
            try
            {
                Registry.SetValue(PreferencesKey, SidebarRailValue, enabled ? 1 : 0, RegistryValueKind.DWord);
                compactSidebarRail = enabled;
                if (sidebarAnimation is null)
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
