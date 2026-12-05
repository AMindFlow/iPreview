using Microsoft.UI.Input;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Animation;
using Windows.Foundation;
using Windows.UI.ViewManagement;

namespace IPreview;

public sealed partial class MainWindow
{
    private bool sidebarCollapsed;
    private bool compactSidebarRail;
    private Storyboard? sidebarAnimation;

    private double SidebarTargetWidth => !sidebarCollapsed ? 200 : compactSidebarRail ? 48 : 52;

    private void InitializeTitleBar()
    {
        ExtendsContentIntoTitleBar = true;
        SetTitleBar(AppTitleBar);
        SearchOverlay.RegisterPropertyChangedCallback(UIElement.VisibilityProperty, (_, _) => UpdateTitleBarRegions());
        PreviewOverlay.RegisterPropertyChangedCallback(UIElement.VisibilityProperty, (_, _) => UpdateTitleBarRegions());
        VideoWorkOverlay.RegisterPropertyChangedCallback(UIElement.VisibilityProperty, (_, _) => UpdateTitleBarRegions());
    }

    private void TitleBarLoaded(object sender, RoutedEventArgs args)
    {
        AppTitleBar.Loaded -= TitleBarLoaded;
        AppTitleBar.XamlRoot.Changed += (_, _) => UpdateTitleBarRegions();
        UpdateTitleBarRegions();
    }

    private void TitleBarSizeChanged(object sender, SizeChangedEventArgs args) => UpdateTitleBarRegions();

    private void UpdateTitleBarRegions()
    {
        if (!AppTitleBar.IsLoaded)
            return;
        var scale = AppTitleBar.XamlRoot.RasterizationScale;
        var left = AppWindow.TitleBar.LeftInset / scale;
        var rightInset = AppWindow.TitleBar.RightInset / scale;
        var right = Math.Max(left, Root.ActualWidth - rightInset);

        PreviewSortButton.Margin = new Thickness(0, 0, rightInset, 0);
        var titleInset = Math.Max(left, rightInset) + PreviewSortButton.MinWidth + 8;
        PreviewFilename.Margin = new Thickness(titleInset, 0, titleInset, 0);
        VideoWorkHeader.Margin = new Thickness(left, 0, rightInset, 0);

        var region = InputNonClientPointerSource.GetForWindowId(AppWindow.Id);
        if (SearchOverlay.Visibility == Visibility.Visible || PreviewOverlay.Visibility == Visibility.Visible ||
            VideoWorkOverlay.Visibility == Visibility.Visible)
        {
            var rectangle = new Windows.Graphics.RectInt32((int)Math.Round(left * scale), 0,
                (int)Math.Round((right - left) * scale), (int)Math.Round(AppTitleBar.ActualHeight * scale));
            region.SetRegionRects(NonClientRegionKind.Passthrough, [rectangle]);
        }
        else
            region.ClearRegionRects(NonClientRegionKind.Passthrough);
    }

    private void ToggleSidebar(object sender, RoutedEventArgs args)
    {
        var width = Sidebar.ActualWidth;
        sidebarAnimation?.Stop();
        sidebarAnimation = null;
        Sidebar.Width = width;
        sidebarCollapsed = !sidebarCollapsed;
        SidebarRail.Visibility = SidebarRailThemeButton.Visibility = Visibility.Collapsed;
        UpdateSidebarFooterLayout();
        SidebarContent.Visibility = Visibility.Visible;
        SidebarContent.IsHitTestVisible = !sidebarCollapsed;
        SidebarToggleDivider.Height = sidebarCollapsed ? 5 : 12;
        var label = sidebarCollapsed ? "展开侧边栏" : "收起侧边栏";
        AutomationProperties.SetName(SidebarToggleButton, label);
        ToolTipService.SetToolTip(SidebarToggleButton, label);
        var targetWidth = SidebarTargetWidth;
        if (!new UISettings().AnimationsEnabled)
        {
            ApplyCollapsedSidebarLayout();
            return;
        }

        var animation = new Storyboard();
        var duration = new Duration(TimeSpan.FromMilliseconds(240));
        var easing = new CubicEase { EasingMode = EasingMode.EaseInOut };
        var resize = new DoubleAnimation
        {
            From = width, To = targetWidth, Duration = duration, EasingFunction = easing,
            EnableDependentAnimation = true
        };
        Storyboard.SetTarget(resize, Sidebar);
        Storyboard.SetTargetProperty(resize, "Width");
        animation.Children.Add(resize);
        animation.Completed += (_, _) =>
        {
            if (!ReferenceEquals(sidebarAnimation, animation))
                return;
            animation.Stop();
            sidebarAnimation = null;
            ApplyCollapsedSidebarLayout();
        };
        sidebarAnimation = animation;
        animation.Begin();
    }

    private void ApplyCollapsedSidebarLayout()
    {
        Sidebar.Width = SidebarTargetWidth;
        SidebarContent.Visibility = sidebarCollapsed ? Visibility.Collapsed : Visibility.Visible;
        var showRail = sidebarCollapsed && compactSidebarRail;
        SidebarRail.Visibility = SidebarRailThemeButton.Visibility = showRail ? Visibility.Visible : Visibility.Collapsed;
        SidebarFooter.Margin = showRail ? new Thickness(8, 4, 5, 12) : new Thickness(12, 4, 9, 12);
    }

    private void UpdateSidebarFooterLayout()
    {
        var visible = MiniMusicPanel.Visibility == Visibility.Visible;
        if (!sidebarCollapsed || !visible)
            MiniMusicFlyout.Hide();
        MiniMusicCoverButton.Visibility = visible && sidebarCollapsed ? Visibility.Visible : Visibility.Collapsed;
        MiniMusicInlineHost.Visibility = visible && !sidebarCollapsed ? Visibility.Visible : Visibility.Collapsed;
        if (!visible)
            return;

        var (source, destination) = sidebarCollapsed ? (MiniMusicInlineHost, MiniMusicFlyoutHost)
            : (MiniMusicFlyoutHost, MiniMusicInlineHost);
        if (destination.Child is null)
        {
            source.Child = null;
            destination.Child = MiniMusicPanel;
        }
    }

    private void SidebarSizeChanged(object sender, SizeChangedEventArgs args) =>
        Sidebar.Clip = new RectangleGeometry { Rect = new Rect(0, 0, args.NewSize.Width, args.NewSize.Height) };

    private static int GridColumns(GridView browser) => browser.ItemsPanelRoot is ItemsWrapGrid { ItemWidth: > 0 } panel
        ? Math.Max(1, (int)Math.Floor(panel.ActualWidth / panel.ItemWidth)) : 1;

    private void CardGridSizeChanged(object sender, SizeChangedEventArgs args)
    {
        var browser = (GridView)sender;
        UpdateCardMetrics(browser);
        if (browser.ItemsPanelRoot is Panel panel)
        {
            foreach (var item in panel.Children.OfType<GridViewItem>())
                SizeCard(browser, item);
        }
    }

    private void CardContainerChanging(ListViewBase sender, ContainerContentChangingEventArgs args)
    {
        if (args.InRecycleQueue)
            return;
        if (args.Phase == 0)
        {
            args.RegisterUpdateCallback(CardContainerChanging);
            return;
        }
        var browser = (GridView)sender;
        UpdateCardMetrics(browser);
        SizeCard(browser, (GridViewItem)args.ItemContainer);
    }

    private void UpdateCardMetrics(GridView browser)
    {
        if (browser.ItemsPanelRoot is not ItemsWrapGrid panel || browser.ActualWidth <= 0)
            return;
        var width = Math.Max(148, browser.ActualWidth - 4);
        var columns = Math.Max(1, (int)Math.Floor((width + 15) / 230));
        panel.ItemWidth = Math.Floor(width / columns);
        panel.ItemHeight = CardWidth(browser) / 1.47 + (browser == SourceFolders ? 62 : 41);
    }

    private static double CardWidth(GridView browser) =>
        Math.Max(148, ((ItemsWrapGrid)browser.ItemsPanelRoot).ItemWidth - 15);

    private static void SizeCard(GridView browser, GridViewItem item)
    {
        if (item.ContentTemplateRoot is not Grid card || card.Children.FirstOrDefault() is not Border thumbnail)
            return;
        card.Width = CardWidth(browser);
        thumbnail.Height = card.Width / 1.47;
    }
}
