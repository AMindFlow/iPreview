using Microsoft.UI.Input;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace IPreview;

public sealed partial class MainWindow
{
    private void InitializeTitleBar()
    {
        ExtendsContentIntoTitleBar = true;
        SetTitleBar(AppTitleBar);
        SearchOverlay.RegisterPropertyChangedCallback(UIElement.VisibilityProperty, (_, _) => LibraryOverlayChanged());
        PreviewOverlay.RegisterPropertyChangedCallback(UIElement.VisibilityProperty, (_, _) => LibraryOverlayChanged());
        VideoWorkOverlay.RegisterPropertyChangedCallback(UIElement.VisibilityProperty, (_, _) => LibraryOverlayChanged());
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

        PlaybackSettingsButton.Margin = PreviewSortButton.Margin = new Thickness(0, 0, rightInset, 0);
        var titleInset = Math.Max(left, rightInset) + PreviewSortButton.MinWidth + 8;
        PreviewFilename.Margin = new Thickness(titleInset, 0, titleInset, 0);
        VideoWorkHeader.Margin = new Thickness(left, 0, rightInset, 0);

        var region = InputNonClientPointerSource.GetForWindowId(AppWindow.Id);
        if (LibraryOverlayVisible)
        {
            var rectangle = new Windows.Graphics.RectInt32((int)Math.Round(left * scale), 0,
                (int)Math.Round((right - left) * scale), (int)Math.Round(AppTitleBar.ActualHeight * scale));
            region.SetRegionRects(NonClientRegionKind.Passthrough, [rectangle]);
        }
        else
            region.ClearRegionRects(NonClientRegionKind.Passthrough);
    }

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
