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

    private static bool OutsideRow(FrameworkElement row, PointerRoutedEventArgs args)
    {
        var point = args.GetCurrentPoint(row).Position;
        return point.X < 0 || point.X >= row.ActualWidth || point.Y < 0 || point.Y >= row.ActualHeight;
    }

    private void SetupSidebarHeader(Grid header, string name, Button toggle, FontIcon arrow, Button add, ListView list)
    {
        arrow.CenterPoint = new(7, 7, 0);
        bool inside = false, touchReveal = false;
        void Reveal()
        {
            bool visible = inside || touchReveal;
            foreach (UIElement control in new UIElement[] { arrow, add })
            {
                control.OpacityTransition = workMotionSettings.AnimationsEnabled
                    ? new ScalarTransition { Duration = TimeSpan.FromMilliseconds(120) } : null;
                control.Opacity = visible || (control == add && add.FocusState == FocusState.Keyboard) ? 1 : 0;
            }
            add.IsHitTestVisible = visible;
        }
        // Touch has no hover. Leave the controls available for a second tap on the header.
        Root.AddHandler(UIElement.PointerPressedEvent, new PointerEventHandler((_, e) =>
        {
            bool show = e.Pointer.PointerDeviceType == PointerDeviceType.Touch &&
                IsWithin(e.OriginalSource as DependencyObject, header);
            if (touchReveal == show) return;
            touchReveal = show;
            Reveal();
        }), true);
        header.PointerEntered += (_, e) =>
        {
            if (e.Pointer.PointerDeviceType == PointerDeviceType.Mouse) touchReveal = false;
            inside = true;
            Reveal();
        };
        void Leave() { inside = false; Reveal(); }
        void Reset() { touchReveal = false; Leave(); }
        header.PointerExited += (_, _) => Leave();
        header.PointerCanceled += (_, _) => Reset();
        header.PointerCaptureLost += (_, e) => { if (OutsideRow(header, e)) Leave(); };
        header.Unloaded += (_, _) => Reset();
        add.Click += (_, _) => Reset();
        Activated += (_, e) =>
        {
            if (e.WindowActivationState == WindowActivationState.Deactivated) Reset();
        };
        // A picker can close outside the header without delivering PointerExited.
        LibraryView.AddHandler(UIElement.PointerMovedEvent, new PointerEventHandler((_, e) =>
        {
            if (e.Pointer.PointerDeviceType != PointerDeviceType.Mouse ||
                SidebarContent.Visibility != Visibility.Visible || !header.IsLoaded) return;
            bool over = !OutsideRow(header, e) && IsWithin(e.OriginalSource as DependencyObject, header);
            if (inside == over && !touchReveal) return;
            inside = over;
            touchReveal = false;
            Reveal();
        }), true);
        header.GotFocus += (_, _) => Reveal();
        header.LostFocus += (_, _) => Reveal();
        toggle.Click += (_, _) =>
        {
            bool expand = list.Visibility == Visibility.Collapsed;
            arrow.RotationTransition = workMotionSettings.AnimationsEnabled
                ? new ScalarTransition { Duration = TimeSpan.FromMilliseconds(160) } : null;
            arrow.Rotation = expand ? 90 : 0;
            AutomationProperties.SetName(toggle, (expand ? "收起" : "展开") + name);
            list.Visibility = expand ? Visibility.Visible : Visibility.Collapsed;
            if (list == AlbumNavigation)
            {
                if (!expand) CollapseRecommendations();
                RecommendationsSection.Visibility = list.Visibility;
            }
            else RevealSourceActions(null);
        };
    }

    private void HighlightSidebarRow(object sender, PointerRoutedEventArgs args)
    {
        var row = (Grid)sender;
        row.BackgroundTransition = workMotionSettings.AnimationsEnabled
            ? new BrushTransition { Duration = TimeSpan.FromMilliseconds(110) } : null;
        row.Background = new SolidColorBrush(Windows.UI.Color.FromArgb(24, 100, 145, 200));
    }

    private void ResetSidebarRow(FrameworkElement sender, DataContextChangedEventArgs args)
    {
        var row = (Grid)sender;
        row.BackgroundTransition = null;
        row.Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent);
    }

    private void ClearSidebarRow(object sender, RoutedEventArgs args) =>
        ((Grid)sender).Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent);

    private void SidebarRowCaptureLost(object sender, PointerRoutedEventArgs args)
    {
        if (OutsideRow((Grid)sender, args)) ClearSidebarRow(sender, args);
    }

    private void InitializeSidebar()
    {
        SetupSidebarHeader(SourcesHeader, "源", ToggleSourcesButton, SourcesChevron, AddSourceButton, SourceNavigation);
        SetupSidebarHeader(AlbumsHeader, "合集", ToggleAlbumsButton, AlbumsChevron, CreateAlbumButton, AlbumNavigation);
        RecommendationsSection.PointerCanceled += LeaveRecommendations;
        RecommendationsSection.PointerCaptureLost += (_, e) =>
        {
            if (OutsideRow(RecommendationsSection, e)) LeaveRecommendations(RecommendationsSection, e);
        };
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
                CollapseRecommendations();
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
        // A layout change or pointer capture can skip the child panel's exit.
        if (insideRecommendations && OutsideRow(RecommendationsSection, args))
            LeaveRecommendations(sender, args);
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
        if (insideRecommendations) LeaveRecommendations(sender, args);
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
