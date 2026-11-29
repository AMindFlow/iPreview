using System.Diagnostics;
using System.Globalization;
using System.Runtime.InteropServices;
using System.Runtime.CompilerServices;
using Microsoft.UI.Input;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Windows.Foundation;
using Windows.System;
using Microsoft.UI.Xaml.Media.Imaging;

namespace IPreview;

public sealed partial class MainWindow
{
    private enum ImageSlideState { Stopped, Playing, Paused }

    private readonly DispatcherTimer imageSlideClock = new() { Interval = TimeSpan.FromSeconds(2) };
    private ImageSlideState imageSlideState;
    private bool imageSlideReady;
    private bool comicReading;
    private bool comicCoverSingle = true;
    private CancellationTokenSource? comicPageLoad;
    private ComicFrame? comicDisplayed;
    private ComicFrame? comicPreparedLanding;
    private ComicTurn? comicAnimation;
    private ComicSwipe? comicSwipe;
    private readonly DispatcherTimer comicWheelIdle = new() { Interval = TimeSpan.FromMilliseconds(190) };
    private readonly DispatcherTimer imageControlsClock = new() { Interval = TimeSpan.FromMilliseconds(100) };
    private readonly KeyboardAccelerator comicPlaybackShortcut = new()
    {
        Key = VirtualKey.P, Modifiers = VirtualKeyModifiers.Control, IsEnabled = false
    };
    private static readonly TimeSpan ImageControlsDelay = TimeSpan.FromSeconds(5);
    private double comicWheelDistance;
    private bool comicWheelSettling;
    private bool imageControlsHidden;
    private Point? imagePreviewPointer;
    private CursorPoint? imagePreviewCursor;
    private long imageControlsLastInput;
    private bool comicPlaybackShortcutHeld;
    private static readonly string? imageTracePath = Environment.GetEnvironmentVariable("IPREVIEW_IMAGE_TRACE");

    private void TraceImage(string action)
    {
        if (imageTracePath is null)
            return;
        var gotCursor = GetCursorPos(out var cursor);
        File.AppendAllText(imageTracePath,
            $"{DateTime.UtcNow:HH:mm:ss.fff} {previewIndex} {imageSlideState} hidden={imageControlsHidden} fade={CanFadeImageControls} elapsed={Stopwatch.GetElapsedTime(imageControlsLastInput).TotalMilliseconds:0} cursor={gotCursor}:{cursor.X},{cursor.Y} {action}\n");
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct CursorPoint
    {
        public int X;
        public int Y;
    }

    [DllImport("user32.dll", ExactSpelling = true)]
    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool GetCursorPos(out CursorPoint point);

    private sealed class ComicSwipe(int index)
    {
        public int Index { get; } = index;
        public CancellationTokenSource? Load { get; set; }
        public ComicFrame? Frame { get; set; }
        public ComicTurn? Animation { get; set; }
    }

    private void InitializeImagePreviewControls()
    {
        comicWheelIdle.Tick += (_, _) => EndComicWheel();
        imageControlsClock.Tick += (_, _) =>
        {
            if (!CanFadeImageControls)
            {
                imageControlsClock.Stop();
                return;
            }
            if (comicSwipe is null && Stopwatch.GetElapsedTime(imageControlsLastInput) >= ImageControlsDelay)
            {
                imageControlsClock.Stop();
                TraceImage("timer hide");
                SetImageControlsHidden(true);
            }
        };
        comicPlaybackShortcut.ScopeOwner = PreviewOverlay;
        comicPlaybackShortcut.Invoked += (_, args) =>
        {
            if (!ComicReadingActive || previewClosing)
                return;
            args.Handled = true;
            if (comicPlaybackShortcutHeld)
                return;
            comicPlaybackShortcutHeld = true;
            ToggleImageSlidePlayback();
        };
        ImageSlideToggle.KeyboardAccelerators.Add(comicPlaybackShortcut);
        PreviewOverlay.AddHandler(UIElement.KeyUpEvent, new KeyEventHandler((_, args) =>
        {
            if (args.Key is VirtualKey.P or VirtualKey.Control or VirtualKey.LeftControl or VirtualKey.RightControl)
                comicPlaybackShortcutHeld = false;
        }), true);
        PreviewOverlay.AddHandler(UIElement.PointerWheelChangedEvent,
            new PointerEventHandler(ImagePreviewPointerWheelChanged), true);
        PreviewOverlay.AddHandler(UIElement.PointerPressedEvent, new PointerEventHandler((_, args) =>
        {
            if (!CanFadeImageControls)
                return;
            imagePreviewPointer = args.GetCurrentPoint(PreviewOverlay).Position;
            ArmImageControls("PointerPressed");
        }), true);
        PreviewOverlay.PointerMoved += (_, args) =>
        {
            // Replacing the preview beneath a stationary pointer can raise a generated move.
            if (args.IsGenerated || !CanFadeImageControls)
                return;
            if (args.Pointer.PointerDeviceType == PointerDeviceType.Mouse)
            {
                // Use the screen cursor so layout changes do not count as mouse movement.
                if (!GetCursorPos(out var cursor))
                    return;
                var threshold = 5 * PreviewOverlay.XamlRoot.RasterizationScale;
                if (imagePreviewCursor is { } previous &&
                    Math.Abs(cursor.X - previous.X) < threshold && Math.Abs(cursor.Y - previous.Y) < threshold)
                    return;
                ArmImageControls("MouseMoved");
                return;
            }
            var position = args.GetCurrentPoint(PreviewOverlay).Position;
            if (imagePreviewPointer is Point last && Math.Abs(position.X - last.X) < 5 && Math.Abs(position.Y - last.Y) < 5)
                return;
            imagePreviewPointer = position;
            ArmImageControls($"PointerMoved {args.Pointer.PointerDeviceType}");
        };
    }

    private void RenewImageControls([CallerMemberName] string caller = "")
    {
        if (CanFadeImageControls)
            ArmImageControls(caller);
    }

    private void ArmImageControls([CallerMemberName] string caller = "")
    {
        TraceImage("arm " + caller);
        imageControlsLastInput = Stopwatch.GetTimestamp();
        imagePreviewCursor = GetCursorPos(out var cursor) ? cursor : null;
        SetImageControlsHidden(false);
        if (CanFadeImageControls)
        {
            if (!imageControlsClock.IsEnabled)
                imageControlsClock.Start();
        }
        else
        {
            imageControlsClock.Stop();
        }
    }

    private void SetImageControlsHidden(bool hidden)
    {
        if (hidden == imageControlsHidden)
            return;
        imageControlsHidden = hidden;
        if (hidden)
            PreviewCanvas.Focus(FocusState.Programmatic);
        FrameworkElement[] accessible = [PreviewCloseAction, PreviewSortButton, ComicReadingToggle, ComicCoverToggle,
                                         ImageSlideToggle, ImageSlideStop, ImageSlideInterval, PreviewLeft, PreviewRight,
                                         PreviewUp, PreviewDown, PreviewTitle, PreviewCopyFeedback, PreviewHint, IndexLabel];
        foreach (var element in accessible)
        {
            if (element is Control command)
                command.IsTabStop = !hidden;
            if (hidden)
                AutomationProperties.SetAccessibilityView(element, AccessibilityView.Raw);
            else
                element.ClearValue(AutomationProperties.AccessibilityViewProperty);
        }

        FrameworkElement[] controls = [PreviewTopBar, ImagePreviewBar, PreviewInfoBar, PreviewLeft, PreviewRight,
                                       PreviewUp, PreviewDown];
        var nextOpacity = hidden ? 0d : 1d;
        foreach (var control in controls)
        {
            control.IsHitTestVisible = !hidden;
            control.OpacityTransition = workMotionSettings.AnimationsEnabled
                ? new ScalarTransition { Duration = TimeSpan.FromMilliseconds(210) }
                : null;
            control.Opacity = nextOpacity;
        }
    }

    private void ImagePreviewPointerWheelChanged(object sender, PointerRoutedEventArgs args)
    {
        RenewImageControls();
        if (!ComicReadingActive || previewClosing || comicDisplayed is not { } displayed)
            return;
        var pointer = args.GetCurrentPoint(PreviewOverlay).Properties;
        if (!pointer.IsHorizontalMouseWheel || pointer.MouseWheelDelta == 0)
            return;

        // Precision touchpads report horizontal packets without explicit begin/end phases.
        // Wait for the whole burst, including momentum, before accepting another turn.
        args.Handled = true;
        comicWheelIdle.Stop();
        comicWheelIdle.Start();
        if (comicWheelSettling || comicAnimation is not null)
            return;
        comicWheelDistance += pointer.MouseWheelDelta;
        if (Math.Abs(comicWheelDistance) < 10 ||
            PreviewDestination(comicWheelDistance > 0 ? BrowseDirection.Right : BrowseDirection.Left) is not int index ||
            !IsPreviewImage(index))
        {
            CancelComicSwipe(resetWheel: false);
            return;
        }
        if (comicSwipe?.Index != index)
        {
            CancelComicSwipe(resetWheel: false);
            var request = comicSwipe = new ComicSwipe(index);
            imageSlideClock.Stop();
            _ = PreviewComicSwipe(request, displayed);
        }
        comicSwipe?.Animation?.Drag(ComicWheelPhase);
    }

    private double ComicWheelPhase => Math.Min(.88, Math.Abs(comicWheelDistance) / 260);

    private async Task PreviewComicSwipe(ComicSwipe request, ComicFrame displayed)
    {
        using var load = new CancellationTokenSource();
        request.Load = load;
        try
        {
            var spread = PhotoSpread.Around(request.Index, previewTiles.Count, comicCoverSingle, IsPreviewImage);
            var frame = await ReadComicFrame(spread, request.Index, load.Token);
            if (comicSwipe != request || load.IsCancellationRequested)
                return;
            request.Frame = frame;
            if (displayed.CanTurn && frame.CanTurn && workMotionSettings.AnimationsEnabled)
            {
                request.Animation = new ComicTurn(ComicPages, displayed, frame,
                    () => workMotionSettings.AnimationsEnabled, interactive: true);
                request.Animation.Drag(ComicWheelPhase);
            }
        }
        catch (OperationCanceledException) when (load.IsCancellationRequested) { }
        finally
        {
            request.Load = null;
        }
    }

    private async void EndComicWheel()
    {
        comicWheelIdle.Stop();
        if (comicWheelSettling)
            return;
        var commit = Math.Abs(comicWheelDistance) >= 90;
        comicWheelDistance = 0;
        if (comicSwipe is not { } request)
            return;
        comicWheelSettling = true;
        if (request.Animation is { } animation)
        {
            if (commit && request.Frame is { } landing)
                DisplayComic(landing);
            animation.Settle(commit);
            await animation.Completion;
            if (comicSwipe != request)
                return;
        }
        comicSwipe = null;
        comicWheelSettling = false;
        request.Load?.Cancel();
        if (commit && !previewClosing && ComicReadingActive)
        {
            if (request.Frame is { } ready)
            {
                comicPreparedLanding = ready;
                comicDisplayed = ready;
                DisplayComic(ready);
            }
            ShowPreview(request.Index, poster: null, turningForward: request.Frame is null);
        }
        else
        {
            RestartImageSlideClock();
            ArmImageControls();
        }
    }

    private void CancelComicSwipe(bool resetWheel = true)
    {
        if (resetWheel)
        {
            comicWheelIdle.Stop();
            comicWheelDistance = 0;
        }
        comicWheelSettling = false;
        if (comicSwipe is not { } request)
            return;
        comicSwipe = null;
        request.Load?.Cancel();
        if (request.Animation is { } animation)
        {
            animation.Finish();
            if (comicDisplayed is { } displayed)
                DisplayComic(displayed);
        }
        RestartImageSlideClock();
    }

    private bool ImagePreviewActive => previewIndex >= 0 && previewTiles[previewIndex].Media.IsImage && !BrowsingVideoWork;
    private bool CanFadeImageControls => ImagePreviewActive && !previewClosing && imageSlideState == ImageSlideState.Playing;
    private bool ComicReadingActive => comicReading && ImagePreviewActive;
    private PhotoSpread? CurrentComicSpread => ComicReadingActive
        ? PhotoSpread.Around(previewIndex, previewTiles.Count, comicCoverSingle, IsPreviewImage)
        : null;

    private bool IsPreviewImage(int index) => previewTiles[index].Media.IsImage;

    private PhotoSpread? PrepareImagePreview(bool image)
    {
        imageSlideReady = false;
        CancelComicSwipe();
        imageSlideClock.Stop();
        comicPageLoad?.Cancel();
        ImagePreviewBar.Visibility = image ? Visibility.Visible : Visibility.Collapsed;
        if (!image)
        {
            SetImageSlideState(ImageSlideState.Stopped);
            ResetComicReading();
        }
        var spread = CurrentComicSpread;
        PreviewLeftRail.Width = PreviewRightRail.Width = new GridLength(
            BrowsingVideoWork || (spread is null && previewLayout.Mode == BrowseMode.List) ? 0 : 44);
        return spread;
    }

    private void ResetComicReading()
    {
        comicReading = false;
        comicPlaybackShortcut.IsEnabled = false;
        comicPlaybackShortcutHeld = false;
        imagePreviewPointer = null;
        ComicReadingToggle.IsChecked = false;
        ComicCoverToggle.Visibility = Visibility.Collapsed;
        ClearComicImages();
    }

    private void ClearComicImages()
    {
        imageSlideReady = false;
        RestoreSettledComicFrame();
        comicDisplayed = null;
        comicPreparedLanding = null;
        ComicPages.Visibility = Visibility.Collapsed;
        ComicLeftImage.Source = ComicRightImage.Source = null;
    }

    private void RestoreSettledComicFrame()
    {
        CancelComicSwipe();
        if (comicAnimation is not { } animation)
            return;
        comicAnimation = null;
        animation.Finish();
        if (comicDisplayed is { } displayed)
            DisplayComic(displayed);
    }

    private void ToggleComicReading(object sender, RoutedEventArgs args)
    {
        if (previewClosing || previewIndex < 0)
            return;
        if (ComicReadingToggle.IsChecked != true)
            RestoreSettledComicFrame();
        comicReading = ComicReadingToggle.IsChecked == true;
        comicPlaybackShortcut.IsEnabled = comicReading;
        comicPlaybackShortcutHeld = false;
        ArmImageControls();
        ComicCoverToggle.Visibility = comicReading ? Visibility.Visible : Visibility.Collapsed;
        var page = !comicReading && comicDisplayed is { } displayed
            ? previewTiles.FindIndex(tile => tile.Media.Id == displayed.ActivePage)
            : previewIndex;
        if (page < 0)
            page = previewIndex;
        ShowPreview(page, ThumbnailOf(previewTiles[page].Media.Id)?.Image);
        PreviewCanvas.Focus(FocusState.Programmatic);
    }

    private void ToggleComicCover(object sender, RoutedEventArgs args)
    {
        if (previewClosing || !ComicReadingActive)
            return;
        comicCoverSingle = ComicCoverToggle.IsChecked == true;
        ComicCoverLabel.Text = comicCoverSingle ? "首页单页" : "首页双页";
        ShowPreview(previewIndex, poster: null);
        PreviewCanvas.Focus(FocusState.Programmatic);
    }

    private int? PreviewDestination(BrowseDirection direction) => PreviewDestination(direction, CurrentComicSpread);

    private int? PreviewDestination(BrowseDirection direction, PhotoSpread? spread) => spread is { } comic
        ? direction switch
        {
            BrowseDirection.Left => comic.Previous,
            BrowseDirection.Right => comic.Next,
            _ => null
        }
        : previewLayout.NeighborOf(previewIndex, previewTiles.Count, direction);

    private void UpdateImagePreviewIndex(PhotoSpread? spread)
    {
        var position = spread is { Second: int second } comic
            ? $"{comic.First + 1}–{second + 1}"
            : (previewIndex + 1).ToString(CultureInfo.CurrentCulture);
        IndexLabel.Text = $"{position} / {previewTiles.Count}";
    }

    private async Task LoadComicSpread(PhotoSpread spread, bool? turningForward, int generation)
    {
        using var load = new CancellationTokenSource();
        comicPageLoad = load;
        try
        {
            var active = previewTiles[previewIndex].Media.Id;
            var prepared = comicPreparedLanding;
            comicPreparedLanding = null;
            if (prepared is not null && prepared.Spread == spread && prepared.ActivePage == active)
                return;
            var frame = await ReadComicFrame(spread, previewIndex, load.Token);
            if (comicAnimation is { } animation)
                await animation.Completion.WaitAsync(load.Token);
            if (!CanUpdatePreview(generation))
                return;

            var previous = comicDisplayed;
            DisplayComic(frame);
            if (turningForward.HasValue && workMotionSettings.AnimationsEnabled &&
                previous is { CanTurn: true } && frame.CanTurn && previous.Spread.First != frame.Spread.First)
            {
                var turn = new ComicTurn(ComicPages, previous, frame, () => workMotionSettings.AnimationsEnabled,
                    onSettled: () => comicDisplayed = frame);
                comicAnimation = turn;
                await turn.Completion;
                if (ReferenceEquals(comicAnimation, turn))
                    comicAnimation = null;
            }
            else
            {
                comicDisplayed = frame;
            }
        }
        catch (OperationCanceledException) when (load.IsCancellationRequested) { }
        finally
        {
            if (ReferenceEquals(comicPageLoad, load))
                comicPageLoad = null;
        }
    }

    private async Task<ComicFrame> ReadComicFrame(PhotoSpread spread, int index, CancellationToken cancellationToken)
    {
        var active = previewTiles[index].Media.Id;
        var left = LoadComicPage(previewTiles[spread.First].Media, cancellationToken);
        var right = spread.Second is int second
            ? LoadComicPage(previewTiles[second].Media, cancellationToken)
            : Task.FromResult<BitmapImage?>(null);
        var images = await Task.WhenAll(left, right);
        return new ComicFrame(spread, active, images[0], images[1]);
    }

    private static async Task<BitmapImage?> LoadComicPage(Media media, CancellationToken cancellationToken)
    {
        try
        {
            var failed = false;
            var image = await DecodeImage(media, 0, true, (_, _) => failed = true, cancellationToken);
            return failed || image.PixelWidth <= 0 ? null : image;
        }
        catch (Exception error) when (MediaFailure(error))
        {
            return null;
        }
    }

    private void DisplayComic(ComicFrame frame)
    {
        var doublePage = frame.Spread.Second is not null;
        ComicLeftImage.Source = frame.Left;
        ComicRightImage.Source = frame.Right;
        ComicLeftError.Visibility = frame.Left is null ? Visibility.Visible : Visibility.Collapsed;
        ComicRightError.Visibility = doublePage && frame.Right is null ? Visibility.Visible : Visibility.Collapsed;
        ComicRightPage.Visibility = doublePage ? Visibility.Visible : Visibility.Collapsed;
        Grid.SetColumnSpan(ComicLeftPage, doublePage ? 1 : 2);
        ComicLeftImage.HorizontalAlignment = doublePage ? HorizontalAlignment.Right : HorizontalAlignment.Center;
        AutomationProperties.SetName(ComicLeftPage, previewTiles[frame.Spread.First].FileName);
        AutomationProperties.SetName(ComicRightPage, frame.Spread.Second is int position ? previewTiles[position].FileName : "");
        ComicPages.Visibility = Visibility.Visible;
        MainImage.Source = null;
        MainImage.Visibility = Visibility.Collapsed;
    }

    private void ToggleImageSlideshow(object sender, RoutedEventArgs args) => ToggleImageSlidePlayback();

    private void ToggleImageSlidePlayback()
    {
        SetImageSlideState(imageSlideState == ImageSlideState.Playing ? ImageSlideState.Paused : ImageSlideState.Playing);
        PreviewCanvas.Focus(FocusState.Programmatic);
    }

    private void StopImageSlideshow(object sender, RoutedEventArgs args)
    {
        SetImageSlideState(ImageSlideState.Stopped);
        PreviewCanvas.Focus(FocusState.Programmatic);
    }

    private void SetImageSlideState(ImageSlideState state)
    {
        imageSlideState = state;
        ArmImageControls();
        ImageSlideToggle.Content = state switch
        {
            ImageSlideState.Playing => "暂停自动播放",
            ImageSlideState.Paused => "继续自动播放",
            _ => "开始自动播放"
        };
        ImageSlideStop.Visibility = state == ImageSlideState.Stopped ? Visibility.Collapsed : Visibility.Visible;
        RestartImageSlideClock();
    }

    private void RestartImageSlideClock()
    {
        imageSlideClock.Stop();
        if (imageSlideReady && imageSlideState == ImageSlideState.Playing && comicSwipe is null)
            imageSlideClock.Start();
    }

    private void AdvanceImageSlideshow()
    {
        if (imageSlideState != ImageSlideState.Playing || previewIndex < 0 || previewClosing)
            return;
        TraceImage("advance");
        var next = CurrentComicSpread is { } spread ? spread.Next : previewIndex + 1;
        if (next is int index && index < previewTiles.Count && IsPreviewImage(index))
            ShowPreview(index, ThumbnailOf(previewTiles[index].Media.Id)?.Image, turningForward: true);
        else
            SetImageSlideState(ImageSlideState.Stopped);
    }

    private void SetImageSlidePreset(object sender, RoutedEventArgs args)
    {
        var button = (Button)sender;
        ImageSlideSeconds.Value = double.Parse((string)button.Tag, CultureInfo.InvariantCulture);
        ImageSlideIntervalFlyout.Hide();
        PreviewCanvas.Focus(FocusState.Programmatic);
    }

    private void SetCustomImageSlideInterval(NumberBox sender, NumberBoxValueChangedEventArgs args)
    {
        if (double.IsNaN(args.NewValue))
            return;
        imageSlideClock.Interval = TimeSpan.FromSeconds(args.NewValue);
        ImageSlideInterval.Content = $"{args.NewValue:g} 秒";
        RenewImageControls();
        RestartImageSlideClock();
    }
}
