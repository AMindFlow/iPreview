using Microsoft.UI.Input;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Animation;
using Windows.Foundation;

namespace IPreview;

public sealed partial class MainWindow
{
    private const double ExpandedSidebarWidth = 200;
    private const double RailSidebarWidth = 56;
    private const double EdgeRetentionWidth = ExpandedSidebarWidth + 16;
    private const double SidebarRevealBandWidth = 16;
    private const int SidebarRevealDelay = 240;
    private const int SidebarDismissDelay = 280;
    private readonly DispatcherTimer sidebarEdgeTimer = new();
    private Storyboard? sidebarAnimation;
    private bool sidebarCollapsed;
    private bool compactSidebarRail;
    private bool temporarySidebarVisible;
    private bool temporarySidebarExiting;
    private bool sidebarWindowActive;
    private bool pointerAtSidebarEdge;
    private bool pointerInSidebarArea;

    private enum SidebarDwell { None, Reveal, Dismiss }
    private SidebarDwell sidebarDwell;

    private bool LibraryOverlayVisible => SearchOverlay.Visibility == Visibility.Visible ||
        PreviewOverlay.Visibility == Visibility.Visible || VideoWorkOverlay.Visibility == Visibility.Visible;

    private bool SidebarPopupOpen => Root.XamlRoot is { } root &&
        VisualTreeHelper.GetOpenPopupsForXamlRoot(root).Count != 0;

    private bool SidebarEdgeAvailable => sidebarWindowActive && sidebarCollapsed && !compactSidebarRail &&
        !LibraryOverlayVisible && !busy && catalog is not null;

    private void InitializeSidebar()
    {
        LibraryView.PointerEntered += TrackSidebarPointer;
        LibraryView.AddHandler(UIElement.PointerMovedEvent, new PointerEventHandler(TrackSidebarPointer), true);
        LibraryView.AddHandler(UIElement.PointerPressedEvent, new PointerEventHandler(CancelSidebarRevealOnPress), true);
        sidebarEdgeTimer.Tick += CompleteSidebarDwell;
        sidebarMenuTimer.Tick += CompleteSidebarMenuDwell;
        Activated += (_, args) =>
        {
            sidebarWindowActive = args.WindowActivationState != WindowActivationState.Deactivated;
            if (!sidebarWindowActive)
            {
                CloseSidebarRailMenus();
                HideTemporarySidebar(animate: false);
            }
        };
    }

    private void LibraryOverlayChanged()
    {
        UpdateTitleBarRegions();
        if (LibraryOverlayVisible)
        {
            CloseSidebarRailMenus();
            HideTemporarySidebar(animate: false);
        }
    }

    private void ToggleSidebar(object sender, RoutedEventArgs args)
    {
        SetSidebarDwell(SidebarDwell.None);
        temporarySidebarVisible = temporarySidebarExiting = false;
        sidebarCollapsed = !sidebarCollapsed;
        ApplyCollapsedSidebarLayout(animate: true);
    }

    private void ApplyCollapsedSidebarLayout(bool animate = false)
    {
        var showRail = sidebarCollapsed && compactSidebarRail;
        var showFull = !sidebarCollapsed || temporarySidebarVisible;
        var visible = showRail || showFull;
        var desiredWidth = showRail ? RailSidebarWidth : ExpandedSidebarWidth;
        var wasVisible = Sidebar.Visibility == Visibility.Visible;
        var previousWidth = Sidebar.Width;
        var from = SidebarTranslation.X;
        sidebarAnimation?.Stop();
        sidebarAnimation = null;

        var gutter = sidebarCollapsed ? (showRail ? RailSidebarWidth : 0) : ExpandedSidebarWidth;
        if (SidebarGutter.Width.Value != gutter)
            SidebarGutter.Width = new GridLength(gutter);
        if (!showRail)
            CloseSidebarRailMenus();

        var label = temporarySidebarVisible ? "固定侧边栏" : sidebarCollapsed ? "展开侧边栏" : "收起侧边栏";
        SidebarToggleDivider.Height = sidebarCollapsed ? 5 : 12;
        AutomationProperties.SetName(SidebarToggleButton, label);
        ToolTipService.SetToolTip(SidebarToggleButton, label);

        if (!visible && Root.XamlRoot is { } root &&
            IsWithin(FocusManager.GetFocusedElement(root) as DependencyObject, Sidebar))
        {
            (browsingFolders ? SourceFolders : ActiveMediaBrowser).Focus(FocusState.Programmatic);
        }

        if (!animate || !workMotionSettings.AnimationsEnabled || !visible && !wasVisible)
        {
            Settle();
            return;
        }

        // Keep the wide surface intact while it exits. Only the transform
        // animates. The media grid's gutter has already been set exactly once.
        var exiting = !visible || wasVisible && previousWidth > desiredWidth;
        if (!exiting)
        {
            SetSidebarPresentation(showRail, showFull, visible);
            from = wasVisible ? from - (desiredWidth - previousWidth) : -desiredWidth;
        }
        var destination = exiting ? (visible ? desiredWidth : 0) - previousWidth : 0;
        if (Math.Abs(from - destination) < 0.5)
        {
            Settle();
            return;
        }

        SidebarTranslation.X = from;
        var animation = new Storyboard();
        var shift = new DoubleAnimation
        {
            From = from, To = destination,
            Duration = new Duration(TimeSpan.FromMilliseconds(exiting ? 180 : 220)),
            EasingFunction = new CubicEase { EasingMode = exiting ? EasingMode.EaseIn : EasingMode.EaseOut }
        };
        Storyboard.SetTarget(shift, SidebarTranslation);
        Storyboard.SetTargetProperty(shift, "X");
        animation.Children.Add(shift);
        animation.Completed += (_, _) =>
        {
            if (!ReferenceEquals(sidebarAnimation, animation))
                return;
            animation.Stop();
            sidebarAnimation = null;
            Settle();
        };
        sidebarAnimation = animation;
        animation.Begin();

        void Settle()
        {
            temporarySidebarExiting = false;
            SetSidebarPresentation(showRail, showFull, visible);
            SidebarTranslation.X = 0;
        }
    }

    private void SetSidebarPresentation(bool showRail, bool showFull, bool visible)
    {
        Sidebar.Visibility = visible ? Visibility.Visible : Visibility.Collapsed;
        Sidebar.Width = showRail ? RailSidebarWidth : ExpandedSidebarWidth;
        SidebarContent.Visibility = showFull ? Visibility.Visible : Visibility.Collapsed;
        SidebarRail.Visibility = SidebarRailThemeButton.Visibility = showRail ? Visibility.Visible : Visibility.Collapsed;
        SidebarFooter.Margin = showRail ? new Thickness(6, 4, 5, 12) : new Thickness(12, 4, 9, 12);
        SidebarToggleButton.Width = SettingsButton.Width = showRail ? 44 : 28;
        SidebarToggleButton.Height = SettingsButton.Height = showRail ? 40 : 26;
        SidebarToggleGlyphScale.ScaleX = SidebarToggleGlyphScale.ScaleY = showRail ? 1.25 : 1;
        SidebarSettingsGlyph.FontSize = showRail ? 20 : 15;
        UpdateSidebarFooterLayout();
    }

    private void UpdateSidebarFooterLayout()
    {
        var visible = MiniMusicPanel.Visibility == Visibility.Visible;
        var showRail = SidebarRail.Visibility == Visibility.Visible;
        var showFull = SidebarContent.Visibility == Visibility.Visible;
        if (!visible || !showRail)
            MiniMusicFlyout.Hide();
        MiniMusicCoverButton.Visibility = visible && showRail ? Visibility.Visible : Visibility.Collapsed;
        MiniMusicInlineHost.Visibility = visible && showFull ? Visibility.Visible : Visibility.Collapsed;
        if (!visible || !showRail && !showFull)
            return;

        var (source, destination) = showRail ? (MiniMusicInlineHost, MiniMusicFlyoutHost)
            : (MiniMusicFlyoutHost, MiniMusicInlineHost);
        if (destination.Child is null)
        {
            source.Child = null;
            destination.Child = MiniMusicPanel;
        }
    }

    private void TrackSidebarPointer(object sender, PointerRoutedEventArgs args)
    {
        if (!SidebarEdgeAvailable)
            return;
        var pointer = args.GetCurrentPoint(LibraryView);
        if (pointer.PointerDeviceType != PointerDeviceType.Mouse)
            return;
        var position = pointer.Position;
        var inside = IsInsideLibrary(position);
        pointerAtSidebarEdge = inside && position.X < SidebarRevealBandWidth &&
            position.Y >= AppTitleBar.ActualHeight && position.Y < LibraryView.ActualHeight - 8 &&
            !pointer.Properties.IsLeftButtonPressed && !pointer.Properties.IsRightButtonPressed;
        pointerInSidebarArea = inside && position.X < EdgeRetentionWidth;
        if (temporarySidebarExiting && pointerInSidebarArea)
        {
            SetSidebarDwell(SidebarDwell.None);
            temporarySidebarExiting = false;
            temporarySidebarVisible = true;
            ApplyCollapsedSidebarLayout(animate: true);
        }
        else if (temporarySidebarVisible)
            SetSidebarDwell(pointerInSidebarArea ? SidebarDwell.None : SidebarDwell.Dismiss);
        else
            SetSidebarDwell(pointerAtSidebarEdge ? SidebarDwell.Reveal : SidebarDwell.None);
    }

    private void SidebarWindowPointerExited(object sender, PointerRoutedEventArgs args)
    {
        var pointer = args.GetCurrentPoint(LibraryView);
        if (pointer.PointerDeviceType != PointerDeviceType.Mouse || IsInsideLibrary(pointer.Position))
            return;
        pointerAtSidebarEdge = pointerInSidebarArea = false;
        SetSidebarDwell(temporarySidebarVisible ? SidebarDwell.Dismiss : SidebarDwell.None);
    }

    private bool IsInsideLibrary(Point position) =>
        position.X >= 0 && position.X < LibraryView.ActualWidth &&
        position.Y >= 0 && position.Y < LibraryView.ActualHeight;

    private void CancelSidebarRevealOnPress(object sender, PointerRoutedEventArgs args)
    {
        if (sidebarDwell != SidebarDwell.Reveal)
            return;
        pointerAtSidebarEdge = false;
        SetSidebarDwell(SidebarDwell.None);
    }

    private void SetSidebarDwell(SidebarDwell intent)
    {
        if (sidebarDwell == intent)
            return;
        sidebarDwell = intent;
        sidebarEdgeTimer.Stop();
        if (intent == SidebarDwell.None)
            return;
        sidebarEdgeTimer.Interval = TimeSpan.FromMilliseconds(intent == SidebarDwell.Reveal ? SidebarRevealDelay : SidebarDismissDelay);
        sidebarEdgeTimer.Start();
    }

    private void CompleteSidebarDwell(object? sender, object args)
    {
        var intent = sidebarDwell;
        SetSidebarDwell(SidebarDwell.None);
        if (intent == SidebarDwell.Reveal && pointerAtSidebarEdge && SidebarEdgeAvailable && !SidebarPopupOpen)
        {
            temporarySidebarVisible = true;
            ApplyCollapsedSidebarLayout(animate: true);
        }
        else if (intent == SidebarDwell.Dismiss && !pointerInSidebarArea)
        {
            if (SidebarPopupOpen)
                SetSidebarDwell(SidebarDwell.Dismiss);
            else
                HideTemporarySidebar(afterPointerExit: true);
        }
    }

    private void HideTemporarySidebar(bool animate = true, bool afterPointerExit = false)
    {
        SetSidebarDwell(SidebarDwell.None);
        pointerAtSidebarEdge = pointerInSidebarArea = false;
        if (!temporarySidebarVisible && !temporarySidebarExiting)
            return;
        temporarySidebarVisible = false;
        temporarySidebarExiting = afterPointerExit;
        ApplyCollapsedSidebarLayout(animate);
    }

    private void StopSidebarInteraction()
    {
        SetSidebarDwell(SidebarDwell.None);
        CloseSidebarRailMenus();
        sidebarAnimation?.Stop();
        sidebarAnimation = null;
    }
}
