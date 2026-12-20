using System.Runtime.InteropServices.WindowsRuntime;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Windows.Graphics.Imaging;
using Windows.Media.Editing;
using Windows.System;

namespace IPreview;

public sealed partial class MainWindow
{
    private sealed record WorkGroup(string Title, IReadOnlyList<Media> Items, Media? Cover = null);

    private sealed class VideoWorkSession(IndexedVideoWork work, IReadOnlyList<WorkGroup> groups)
    {
        public IndexedVideoWork Work { get; } = work;
        public IReadOnlyList<WorkGroup> Groups { get; } = groups;
        public BitmapImage? VideoPoster { get; set; }
        // A negative overview position presents the album cover before the first real photo.
        private readonly int[] overviewPhotoPositions = groups.Select(group => group.Cover is null ? 0 : -1).ToArray();
        public bool HasPhotoGroups => Groups.Count > 0;
        public bool OpeningFromPile { get; set; }
        public int OverviewGroup { get; set; }
        public int OverviewPhotoIndex
        {
            get => overviewPhotoPositions[OverviewGroup];
            set => overviewPhotoPositions[OverviewGroup] = value;
        }
        public int PhotoGroup { get; set; } = -1;
        public bool Browsing { get; set; }
        public IReadOnlyList<Media> Photos { get; set; } = [];
        public int PhotoIndex { get; set; }
        public int PhotoGeneration { get; set; }
        public CancellationTokenSource? PhotoRequest { get; set; }
        public MediaSortSession Sort { get; } = new();

        public void CancelPhotoTasks()
        {
            Sort.Cancel();
            PhotoGeneration++;
            PhotoRequest?.Cancel();
        }
    }

    private const int WorkCoverPixelWidth = 540;
    private const double WorkTapeWidth = 196;
    private const double WorkTapeHeight = 332;
    private const double WorkPileWidth = 224;
    private const double WorkPileHeight = 252;

    private List<IndexedVideoWork> videoWorks = [];
    private VideoWorkSession? videoWorkSession;
    private CancellationTokenSource? workTapeCoverRequest;
    private bool BrowsingVideoWork => videoWorkSession?.Browsing == true;
    private bool workVideoActive;

    private IndexedVideoWork? WorkAt(Navigation location) => videoWorks.Find(work =>
        work.Video.Source.Id == location.Source && work.RelativePath == (location.Folder?.TrimEnd('/') ?? ""));

    private void PreviewCurrentWork(object sender, RoutedEventArgs args)
    {
        if (WorkAt(current) is { } work)
            OpenVideoWork(work);
    }

    private void OpenVideoWork(IndexedVideoWork work)
    {
        if (busy)
            return;
        List<WorkGroup> groups = [];
        if (work.BrowsableSamples.Count != 0)
            groups.Add(new("官方样张", work.BrowsableSamples));
        groups.AddRange(work.PhotoSets.Select(book =>
            new WorkGroup(book.Title, book.Photos, book.Cover is { Available: true } cover ? cover : null)));
        var session = new VideoWorkSession(work, groups);
        videoWorkSession = session;
        VideoWorkTitle.Text = work.Title;
        var fileName = work.Video.FileName;
        VideoWorkTapeCaption.Text = fileName;
        ToolTipService.SetToolTip(VideoWorkTapeCaption, fileName);
        AutomationProperties.SetName(VideoWorkTape, fileName);
        _ = LoadWorkTapeCover(session);
        VideoWorkPhotoOverview.Visibility = session.HasPhotoGroups ? Visibility.Visible : Visibility.Collapsed;
        VideoWorkShowcase.ColumnDefinitions[1].Width = new(session.HasPhotoGroups ? 1 : 0, GridUnitType.Star);
        VideoWorkShowcase.ColumnSpacing = session.HasPhotoGroups ? 16 : 0;
        VideoWorkSingleGroup.Visibility = groups.Count == 1 ? Visibility.Visible : Visibility.Collapsed;
        VideoWorkSingleGroup.Text = groups.Count == 1 ? groups[0].Title : "";
        VideoWorkOverviewGroups.Visibility = groups.Count > 1 ? Visibility.Visible : Visibility.Collapsed;
        VideoWorkOverviewGroups.ItemsSource = groups.Select(group => group.Title).ToArray();
        VideoWorkOverviewGroups.SelectedIndex = session.HasPhotoGroups ? 0 : -1;
        PresentWorkPhotoPile(session);
        LibraryView.IsHitTestVisible = false;
        LibraryHost.IsEnabled = false;
        VideoWorkOverlay.Visibility = Visibility.Visible;
        LayoutVideoWorkShowcase();
        FocusVideoWorkEntrance(session);
    }

    private void VideoWorkShowcaseSizeChanged(object sender, SizeChangedEventArgs args) => LayoutVideoWorkShowcase();

    private void LayoutVideoWorkShowcase()
    {
        if (videoWorkSession is not { } session)
            return;
        var regionWidth = session.HasPhotoGroups
            ? (VideoWorkShowcase.ActualWidth - VideoWorkShowcase.ColumnSpacing) / 2
            : VideoWorkShowcase.ActualWidth;
        var regionHeight = VideoWorkShowcase.ActualHeight;
        if (regionWidth <= 0 || regionHeight <= 0)
            return;

        var targetArea = .40 * regionWidth * regionHeight;
        var maxWidth = Math.Max(1, regionWidth - 40);
        // Both artwork slots sit between matching 28-point rows and 8-point gaps.
        var maxHeight = Math.Max(1, regionHeight - 88);
        var tapeScale = Math.Min(Math.Sqrt(targetArea / (WorkTapeWidth * WorkTapeHeight)),
            Math.Min(maxWidth / WorkTapeWidth, maxHeight / WorkTapeHeight));
        VideoWorkTapeArtwork.Width = WorkTapeWidth * tapeScale;
        VideoWorkTapeArtwork.Height = WorkTapeHeight * tapeScale;
        if (!session.HasPhotoGroups)
        {
            VideoWorkTapeInward.X = 0;
            return;
        }

        var pileScale = Math.Min(Math.Sqrt(targetArea / (200 * 238)),
            Math.Min(maxWidth / WorkPileWidth, maxHeight / WorkPileHeight));
        VideoWorkPileArtwork.Width = WorkPileWidth * pileScale;
        VideoWorkPileArtwork.Height = WorkPileHeight * pileScale;

        var innerSpace = (regionWidth - Math.Max(VideoWorkTapeArtwork.Width, VideoWorkPileArtwork.Width)) / 2;
        var inward = Math.Clamp(innerSpace - 16, 0, regionWidth * .075);
        VideoWorkTapeInward.X = inward;
        VideoWorkPileInward.X = -inward;
    }

    private void VideoWorkOverviewGroupChanged(object sender, SelectionChangedEventArgs args)
    {
        var index = VideoWorkOverviewGroups.SelectedIndex;
        if (videoWorkSession is not { Browsing: false } session || index < 0 || index == session.OverviewGroup)
            return;
        if (workOpeningVisuals is not null)
        {
            VideoWorkOverviewGroups.SelectedIndex = session.OverviewGroup;
            return;
        }
        CancelWorkPhotoPeel();
        ResetWorkPileWheel();
        session.OverviewGroup = index;
        PresentWorkPhotoPile(session);
    }

    private void FocusVideoWorkEntrance(VideoWorkSession session)
    {
        VideoWorkOverlay.UpdateLayout();
        var target = session.OpeningFromPile ? VideoWorkPhotoPile : VideoWorkTape;
        if (!target.Focus(FocusState.Programmatic))
        {
            DispatcherQueue.TryEnqueue(() =>
            {
                var focus = FocusManager.GetFocusedElement(Root.XamlRoot) as DependencyObject;
                if (ReferenceEquals(videoWorkSession, session) && VideoWorkOverlay.Visibility == Visibility.Visible &&
                    !IsWithin(focus, VideoWorkOverlay))
                    target.Focus(FocusState.Programmatic);
            });
        }
    }

    private void BackFromVideoWork(object sender, RoutedEventArgs args) => BackFromVideoWork();

    private void BackFromVideoWork()
    {
        if (videoWorkSession is not { } session)
            return;
        if (session.Browsing)
            ClosePreview();
        videoWorkSession = null;
        CancelWorkOpening();
        CancelWorkPhotoPeel();
        ResetWorkPileWheel();
        VideoWorkOverlay.Visibility = Visibility.Collapsed;
        workTapeCoverRequest?.Cancel();
        SetWorkTapeCover(null);
        VideoWorkOverviewGroups.ItemsSource = null;
        workPhotoCards.Clear();
        VideoWorkPrints.Children.Clear();
        LibraryHost.IsEnabled = true;
        LibraryView.IsHitTestVisible = true;
        if (browsingFolders)
            FocusBrowserItem(SourceFolders, SourceFolders.SelectedItem, FocusState.Programmatic);
        else
            FocusSelectedMedia();
    }

    private void VideoWorkTapeClicked(object sender, RoutedEventArgs args) => BeginVideoWork(fromPile: false);
    private void VideoWorkPileClicked(object sender, RoutedEventArgs args) => BeginVideoWork(fromPile: true);

    private void BeginVideoWork(bool fromPile)
    {
        if (videoWorkSession is not { Browsing: false } session || workOpeningVisuals is not null)
            return;
        session.OpeningFromPile = fromPile && session.HasPhotoGroups;
        CancelWorkPhotoPeel();
        ResetWorkPileWheel();
        PresentWorkPhotoPile(session);
        AnimateWorkOpening(session, () => EnterVideoWork(session));
    }

    private void EnterVideoWork(VideoWorkSession session)
    {
        if (session.HasPhotoGroups)
        {
            var group = session.OverviewGroup;
            session.Sort.Order = default;
            WorkPhotoGroupPicker.ItemsSource = session.Groups.Select(item => item.Title).ToArray();
            WorkPhotoGroupPicker.SelectedIndex = group;
            session.PhotoGroup = group;
            MediaSortMenu.Attach(WorkPhotoSortButton, () => session.Sort.Order, async order =>
            {
                if (session.Sort.Order == order)
                    return;
                session.Sort.Order = order;
                await ArrangeWorkPhotos(session);
            });
        }

        session.Browsing = true;
        WorkPhotoPane.Visibility = session.HasPhotoGroups ? Visibility.Visible : Visibility.Collapsed;
        LayoutWorkPhotoPane(PreviewWorkspace.ActualWidth);

        VideoWorkOverlay.Visibility = Visibility.Collapsed;
        OpenPreview([new Tile(session.Work.Video, 0)], 0, new(BrowseMode.Icons, 1), session.VideoPoster);
        FocusWorkPlaybackPane(session, video: !session.OpeningFromPile, FocusState.Programmatic);
        AnimateWorkArrival(PreviewStage, .55f);
        if (session.HasPhotoGroups)
            ShowWorkPhotoGroup(session, opening: true);
    }

    private static IEnumerable<Media> RankWorkTapeCovers(IEnumerable<(Media Media, uint Width, uint Height)> images) =>
        images.Where(image => image.Width > 0 && image.Height > 0)
            .OrderBy(image => Math.Abs(Math.Log((16d * image.Width) / (9d * image.Height))))
            .ThenByDescending(image => (ulong)image.Width * image.Height)
            .ThenBy(image => image.Media.FileName, MediaSearch.NaturalName)
            .ThenBy(image => image.Media.Id)
            .Select(image => image.Media);

    private void SetWorkTapeCover(ImageSource? source) =>
        VideoWorkTapeCover.ImageSource = VideoWorkTapeSpineCover.ImageSource = source;

    private async Task LoadWorkTapeCover(VideoWorkSession session)
    {
        workTapeCoverRequest?.Cancel();
        using var request = new CancellationTokenSource();
        workTapeCoverRequest = request;
        var cancellation = request.Token;
        session.VideoPoster = ThumbnailOf(session.Work.Video.Id)?.Image;
        SetWorkTapeCover(null);
        var posterTask = LoadWorkPlaybackPoster(session, cancellation);
        try
        {
            ImageSource? cover = await ReadWorkEmbeddedCover(session.Work.Video, cancellation);
            cover ??= await ReadWorkLocalCover(session.Work, cancellation);
            cover ??= await ReadWorkKeyframe(session.Work.Video, cancellation);
            if (ReferenceEquals(videoWorkSession, session) && !cancellation.IsCancellationRequested)
                SetWorkTapeCover(cover);
        }
        catch (OperationCanceledException) when (cancellation.IsCancellationRequested) { }
        finally
        {
            await posterTask;
            if (ReferenceEquals(workTapeCoverRequest, request))
                workTapeCoverRequest = null;
        }
    }

    private static async Task<BitmapImage?> ReadWorkEmbeddedCover(Media video, CancellationToken cancellationToken)
    {
        var extension = Path.GetExtension(video.RelativePath).ToLowerInvariant();
        if (!video.Available || extension is not (".mp4" or ".mov" or ".mkv" or ".webm"))
            return null;

        try
        {
            using var source = await Task.Run(() => new FileStream(MediaFiles.OpenPath(video), new FileStreamOptions
            {
                Mode = FileMode.Open,
                Access = FileAccess.Read,
                Share = FileShare.Read,
                Options = FileOptions.Asynchronous
            }), cancellationToken);
            var candidates = await Task.Run(() => NativeFileMetadata.FindVideoArtwork(source, extension[1..]),
                cancellationToken);
            foreach (var candidate in candidates)
            {
                cancellationToken.ThrowIfCancellationRequested();
                try
                {
                    var artwork = new byte[(int)candidate.Length];
                    source.Position = (long)candidate.Offset;
                    await source.ReadExactlyAsync(artwork, cancellationToken);
                    using var input = new MemoryStream(artwork, writable: false);
                    using var stream = input.AsRandomAccessStream();
                    if (await DecodeCoverStream(stream, WorkCoverPixelWidth, cancellationToken) is { } cover)
                        return cover;
                }
                catch (Exception error) when (MediaFailure(error) || error is NotSupportedException) { }
            }
            return null;
        }
        catch (Exception error) when (MediaFailure(error)) { return null; }
    }

    private static async Task<BitmapImage?> ReadWorkLocalCover(IndexedVideoWork work, CancellationToken cancellationToken)
    {
        List<(Media Media, uint Width, uint Height)> dimensions = [];
        foreach (var candidate in work.TapeCoverCandidates.Where(item => item.Available))
        {
            try
            {
                var file = await OpenMediaFile(candidate, cancellationToken);
                using var stream = await file.OpenReadAsync().AsTask(cancellationToken);
                var decoder = await BitmapDecoder.CreateAsync(stream).AsTask(cancellationToken);
                dimensions.Add((candidate, decoder.OrientedPixelWidth, decoder.OrientedPixelHeight));
            }
            catch (Exception error) when (MediaFailure(error)) { }
        }
        foreach (var candidate in RankWorkTapeCovers(dimensions))
        {
            if (await ReadCoverImage(candidate, WorkCoverPixelWidth, cancellationToken) is { } cover)
                return cover;
        }
        return null;
    }

    private static async Task<ImageSource?> ReadWorkKeyframe(Media video, CancellationToken cancellationToken)
    {
        if (!video.Available)
            return null;

        using var nativeRequest = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
        nativeRequest.CancelAfter(TimeSpan.FromSeconds(4));
        var nativeToken = nativeRequest.Token;
        try
        {
            var file = await OpenMediaFile(video, nativeToken);
            var clip = await MediaClip.CreateFromFileAsync(file).AsTask(nativeToken);
            var composition = new MediaComposition();
            composition.Clips.Add(clip);
            using var stream = await composition.GetThumbnailAsync(TimeSpan.Zero, WorkCoverPixelWidth, 0,
                VideoFramePrecision.NearestKeyFrame).AsTask(nativeToken);
            if (await DecodeCoverStream(stream, WorkCoverPixelWidth, nativeToken) is { } keyframe)
                return keyframe;
        }
        catch (OperationCanceledException) when (!cancellationToken.IsCancellationRequested) { }
        catch (Exception error) when (MediaFailure(error) || error is NotSupportedException) { }

        cancellationToken.ThrowIfCancellationRequested();
        if (!LibVlcVideoPlayback.Supports(video.RelativePath))
            return null;
        try
        {
            var frame = await Task.Run(() => LibVlcVideoPlayback.ReadKeyframeAsync(MediaFiles.OpenPath(video),
                cancellationToken), cancellationToken);
            if (frame is not { } image)
                return null;

            cancellationToken.ThrowIfCancellationRequested();
            var bitmap = new WriteableBitmap(image.Width, image.Height);
            using var target = bitmap.PixelBuffer.AsStream();
            target.Write(image.Pixels);
            bitmap.Invalidate();
            return bitmap;
        }
        catch (Exception error) when (MediaFailure(error) ||
            error is DllNotFoundException or EntryPointNotFoundException or BadImageFormatException)
        {
            return null;
        }
    }

    private async Task LoadWorkPlaybackPoster(VideoWorkSession session, CancellationToken cancellation)
    {
        if (session.VideoPoster is not null || !session.Work.Video.Available)
            return;
        try
        {
            var poster = await DecodeVideoThumbnail(session.Work.Video, cancellationToken: cancellation);
            if (!ReferenceEquals(videoWorkSession, session) || cancellation.IsCancellationRequested)
                return;
            session.VideoPoster = poster;
        }
        catch (OperationCanceledException) when (cancellation.IsCancellationRequested) { }
        catch (Exception error) when (MediaFailure(error)) { }
    }

    private void VideoWorkRootKeyDown(object sender, KeyRoutedEventArgs args)
    {
        if (HandlePlaybackSettingsEscape(args) || playbackSettingsMenu.IsOpen)
            return;
        if (videoWorkSession is not { } session)
            return;
        var action = Resolve(args, ShortcutScene.Overview);
        var focus = FocusManager.GetFocusedElement(Root.XamlRoot) as DependencyObject;
        if (VideoWorkOverviewGroups.IsDropDownOpen || WorkPhotoGroupPicker.IsDropDownOpen ||
            focus is MenuFlyoutItemBase)
            return;
        if (action != Shortcut.LeaveWork)
        {
            if (!session.HasPhotoGroups) return;
            if (action is not (Shortcut.SwitchPane or Shortcut.SwitchPaneReverse))
            {
                if (Chord(args) is "Tab" or "Shift+Tab")
                    args.Handled = true;
                return;
            }
        }

        args.Handled = true;
        if (args.KeyStatus.WasKeyDown)
            return;
        if (action == Shortcut.LeaveWork)
        {
            if (session.Browsing)
                ClosePreview();
            else if (workOpeningVisuals is not null)
            {
                CancelWorkOpening();
                FocusVideoWorkEntrance(session);
            }
            else
                BackFromVideoWork();
            return;
        }

        if (session.Browsing)
        {
            FocusWorkPlaybackPane(session, video: !workVideoActive, FocusState.Keyboard);
        }
        else if (workOpeningVisuals is null)
        {
            var onPhotos = IsWithin(focus, VideoWorkPhotoPile) || IsWithin(focus, VideoWorkOverviewGroups);
            (onPhotos ? VideoWorkTape : VideoWorkPhotoPile).Focus(FocusState.Keyboard);
        }
    }

    private void VideoWorkKeyDown(object sender, KeyRoutedEventArgs args)
    {
        if (VideoWorkOverviewGroups.IsDropDownOpen)
            return;

        if (workOpeningVisuals is not null)
        {
            args.Handled = true;
            return;
        }
        var focused = FocusManager.GetFocusedElement(Root.XamlRoot) as DependencyObject;
        var onTape = IsWithin(focused, VideoWorkTape);
        var onPile = IsWithin(focused, VideoWorkPhotoPile);
        if (!onTape && !onPile)
            return;

        var action = Resolve(args, ShortcutScene.Overview);
        if (action is Shortcut.Start or Shortcut.StartAlternate)
        {
            args.Handled = true;
            if (!args.KeyStatus.WasKeyDown)
                BeginVideoWork(fromPile: onPile);
        }
        else if (onPile && action is Shortcut.PileLeft or Shortcut.PileRight)
        {
            args.Handled = true;
            MoveWorkPile(action == Shortcut.PileLeft ? -1 : 1);
        }
        else if (onPile && action == Shortcut.PileGroup && VideoWorkOverviewGroups.Visibility == Visibility.Visible)
        {
            args.Handled = true;
            VideoWorkOverviewGroups.Focus(FocusState.Keyboard);
        }
        else if (args.Key is VirtualKey.Space or VirtualKey.Enter)
            args.Handled = true; // Prevent the native Button from invoking a replaced entrance key.
    }

    private static bool IsWithin(DependencyObject? element, DependencyObject ancestor)
    {
        for (; element is not null; element = VisualTreeHelper.GetParent(element))
            if (ReferenceEquals(element, ancestor))
                return true;
        return false;
    }

    private void WorkPanePointerPressed(object sender, PointerRoutedEventArgs args) =>
        ActivateWorkPaneAt(args.OriginalSource as DependencyObject);

    private void WorkPaneGotFocus(object sender, RoutedEventArgs args) =>
        ActivateWorkPaneAt(FocusManager.GetFocusedElement(Root.XamlRoot) as DependencyObject);

    private void ActivateWorkPaneAt(DependencyObject? element)
    {
        if (!BrowsingVideoWork)
            return;
        if (IsWithin(element, WorkVideoPane))
            SetActiveWorkPane(video: true);
        else if (IsWithin(element, WorkPhotoPane))
            SetActiveWorkPane(video: false);
    }

    private void FocusWorkPlaybackPane(VideoWorkSession session, bool video, FocusState state)
    {
        SetActiveWorkPane(video);
        var target = video ? PreviewCanvas : WorkPhotoCanvas;
        if (!target.Focus(state))
        {
            DispatcherQueue.TryEnqueue(() =>
            {
                var pane = video ? WorkVideoPane : WorkPhotoPane;
                var focus = FocusManager.GetFocusedElement(Root.XamlRoot) as DependencyObject;
                if (ReferenceEquals(videoWorkSession, session) && session.Browsing && workVideoActive == video &&
                    !IsWithin(focus, pane))
                    target.Focus(state);
            });
        }
    }

    private void SetActiveWorkPane(bool video)
    {
        workVideoActive = video;
        UpdateVideoShortcutTips();
        ToolTipService.SetToolTip(WorkPhotoPrevious, video ? "上一张照片" : $"上一张照片（{shortcuts[Shortcut.PhotoLeft]}）");
        ToolTipService.SetToolTip(WorkPhotoNext, video ? "下一张照片" : $"下一张照片（{shortcuts[Shortcut.PhotoRight]}）");
        WorkVideoAura.Visibility = video ? Visibility.Visible : Visibility.Collapsed;
        WorkPhotoAura.Visibility = video ? Visibility.Collapsed : Visibility.Visible;
        StartWorkAura();
    }

    private void FocusWorkVideo(object sender, PointerRoutedEventArgs args)
    {
        if (BrowsingVideoWork)
            PreviewCanvas.Focus(FocusState.Pointer);
    }

    private void WorkWorkspaceKeyDown(KeyRoutedEventArgs args)
    {
        var focus = FocusManager.GetFocusedElement(Root.XamlRoot);
        if (WorkPhotoGroupPicker.IsDropDownOpen || focus is MenuFlyoutItemBase)
            return;

        if (previewClosing || previewIndex < 0)
            return;

        if (!workVideoActive)
        {
            if (ReferenceEquals(focus, WorkPhotoGroupPicker) || !IsWithin(focus as DependencyObject, WorkPhotoPane))
                return;
            var photoAction = Resolve(args, ShortcutScene.Photos);
            if (photoAction is Shortcut.PhotoLeft or Shortcut.PhotoRight)
            {
                args.Handled = true;
                MoveWorkPhoto(photoAction == Shortcut.PhotoLeft ? -1 : 1);
            }
            else if (ReferenceEquals(focus, WorkPhotoCanvas) && photoAction is Shortcut.PhotoGroup or Shortcut.PhotoSort)
            {
                args.Handled = true;
                (photoAction == Shortcut.PhotoGroup ? (Control)WorkPhotoGroupPicker : WorkPhotoSortButton).Focus(FocusState.Keyboard);
            }
            return;
        }

        var onCanvas = ReferenceEquals(focus, PreviewCanvas);
        var onTimeline = ReferenceEquals(focus, Timeline);
        if (ReferenceEquals(focus, PlaybackSettingsButton))
        {
            if (Resolve(args, ShortcutScene.VideoSettings) == Shortcut.LeaveSettings)
            {
                args.Handled = true;
                PreviewCanvas.Focus(FocusState.Keyboard);
            }
            return;
        }
        var action = Resolve(args, onTimeline ? ShortcutScene.VideoTimeline : ShortcutScene.Video);
        switch (action)
        {
            case Shortcut.WorkPlay when onCanvas || onTimeline:
                args.Handled = true;
                if (!args.KeyStatus.WasKeyDown)
                    ToggleVideo();
                break;
            case Shortcut.WorkBack or Shortcut.WorkForward when !onTimeline:
                args.Handled = true;
                if (Timeline.IsEnabled && !args.KeyStatus.WasKeyDown)
                    SeekVideoBy(action == Shortcut.WorkBack ? -VideoSeekInterval : VideoSeekInterval);
                break;
            case Shortcut.FocusTimeline when onCanvas && Timeline.IsEnabled:
                args.Handled = true;
                Timeline.Focus(FocusState.Keyboard);
                break;
            case Shortcut.LeaveTimeline when onTimeline:
                args.Handled = true;
                PreviewCanvas.Focus(FocusState.Keyboard);
                break;
            case Shortcut.FocusSettings when onCanvas && PlaybackSettingsButton.IsEnabled:
                args.Handled = true;
                PlaybackSettingsButton.Focus(FocusState.Keyboard);
                break;
            default:
                if (onTimeline)
                    HandleTimelineShortcut(args, action);
                break;
        }
    }

    private void WorkPhotoGroupChanged(object sender, SelectionChangedEventArgs args)
    {
        var index = WorkPhotoGroupPicker.SelectedIndex;
        if (videoWorkSession is not { Browsing: true } session || index < 0 || index == session.PhotoGroup)
            return;
        session.PhotoGroup = index;
        ShowWorkPhotoGroup(session);
        _ = ArrangeWorkPhotos(session);
    }

    private void ShowWorkPhotoGroup(VideoWorkSession session, bool opening = false)
    {
        session.Photos = session.Groups[session.PhotoGroup].Items;
        session.PhotoIndex = opening ? Math.Max(0, session.OverviewPhotoIndex) : 0;
        WorkPhotoSortButton.IsEnabled = session.Photos.Count > 1;
        LoadWorkPhoto(session, opening);
    }

    private async Task ArrangeWorkPhotos(VideoWorkSession session)
    {
        if (!ReferenceEquals(session, videoWorkSession) || !session.Browsing)
            return;
        var group = session.PhotoGroup;
        var arranged = await session.Sort.ArrangeAsync(session.Groups[group].Items, media => media);
        if (arranged is null || !ReferenceEquals(session, videoWorkSession) || session.PhotoGroup != group)
            return;

        var selected = session.Photos[session.PhotoIndex].Id;
        session.Photos = arranged;
        session.PhotoIndex = arranged.FindIndex(photo => photo.Id == selected);
        UpdateWorkPhotoNavigation(session);
    }

    private void WorkPhotoPreviousClicked(object sender, RoutedEventArgs args) => MoveWorkPhoto(-1);
    private void WorkPhotoNextClicked(object sender, RoutedEventArgs args) => MoveWorkPhoto(1);
    private void FocusWorkPhoto(object sender, PointerRoutedEventArgs args) => WorkPhotoCanvas.Focus(FocusState.Pointer);

    private void MoveWorkPhoto(int offset)
    {
        if (videoWorkSession is not { Browsing: true } session)
            return;
        var index = session.PhotoIndex + offset;
        if (index < 0 || index >= session.Photos.Count)
            return;
        session.PhotoIndex = index;
        LoadWorkPhoto(session);
    }

    private void UpdateWorkPhotoNavigation(VideoWorkSession session)
    {
        WorkPhotoPrevious.IsEnabled = session.PhotoIndex > 0;
        WorkPhotoNext.IsEnabled = session.PhotoIndex < session.Photos.Count - 1;
        WorkPhotoName.Text = session.Photos[session.PhotoIndex].FileName;
        WorkPhotoCount.Text = $"{session.PhotoIndex + 1} / {session.Photos.Count}";
    }

    private async void LoadWorkPhoto(VideoWorkSession session, bool opening = false)
    {
        ResetWorkArrival(WorkPhotoImage);
        UpdateWorkPhotoNavigation(session);
        WorkPhotoImage.Source = null;
        WorkPhotoError.Visibility = Visibility.Collapsed;
        var generation = ++session.PhotoGeneration;
        session.PhotoRequest?.Cancel();
        using var request = new CancellationTokenSource();
        session.PhotoRequest = request;
        try
        {
            var image = await DecodeImage(session.Photos[session.PhotoIndex], 0, true,
                (_, error) => ShowWorkPhotoError(session, generation, error.ErrorMessage), request.Token);
            if (CanUpdateWorkPhoto(session, generation) && WorkPhotoError.Visibility == Visibility.Collapsed)
            {
                WorkPhotoImage.Source = image;
                if (opening)
                    AnimateWorkArrival(WorkPhotoImage, .70f);
            }
        }
        catch (OperationCanceledException) when (request.IsCancellationRequested) { }
        catch (Exception error) when (MediaFailure(error))
        {
            ShowWorkPhotoError(session, generation, error.Message);
        }
        finally
        {
            if (ReferenceEquals(session.PhotoRequest, request))
                session.PhotoRequest = null;
        }
    }

    private bool CanUpdateWorkPhoto(VideoWorkSession session, int generation) =>
        ReferenceEquals(session, videoWorkSession) && session.Browsing && session.PhotoGeneration == generation;

    private void ShowWorkPhotoError(VideoWorkSession session, int generation, string detail)
    {
        if (!CanUpdateWorkPhoto(session, generation))
            return;
        WorkPhotoImage.Source = null;
        WorkPhotoError.Text = string.IsNullOrWhiteSpace(detail) ? "无法解码此图片。" : $"无法解码此图片。\n{detail}";
        WorkPhotoError.Visibility = Visibility.Visible;
    }

    private void PreviewWorkspaceSizeChanged(object sender, SizeChangedEventArgs args) =>
        LayoutWorkPhotoPane(args.NewSize.Width);

    private void LayoutWorkPhotoPane(double width)
    {
        var showsPhotos = videoWorkSession is { Browsing: true, HasPhotoGroups: true };
        PreviewWorkspace.ColumnSpacing = showsPhotos ? 12 : 0;
        WorkPhotoColumn.Width = new(showsPhotos ? 1 : 0, GridUnitType.Star);

        var compact = showsPhotos && width > 0 && width < 910;
        VideoControlBar.ColumnSpacing = compact ? 2 : 7;
        VideoControlBar.Padding = compact ? new Thickness(4, 3, 4, 3) : new Thickness(10, 3, 10, 3);
        VideoBack.MinWidth = VideoForward.MinWidth = PlayPause.MinWidth = compact ? 32 : 44;
        Grid.SetRow(VideoElapsed, compact ? 1 : 0);
        Grid.SetColumn(VideoElapsed, compact ? 0 : 3);
        Grid.SetRow(Timeline, compact ? 1 : 0);
        Grid.SetColumn(Timeline, compact ? 1 : 4);
        Grid.SetColumnSpan(Timeline, compact ? 4 : 1);
        Grid.SetRow(VideoEndControls, compact ? 1 : 0);
    }

    private bool RestoreVideoWorkAfterMediaPreview()
    {
        if (videoWorkSession is not { Browsing: true } session)
            return false;
        session.CancelPhotoTasks();
        ResetWorkArrival(WorkPhotoImage);
        ResetWorkArrival(PreviewStage);
        StopWorkAura();
        session.Browsing = false;
        session.PhotoGroup = -1;
        session.Photos = [];
        WorkPhotoPane.Visibility = Visibility.Collapsed;
        WorkPhotoImage.Source = null;
        WorkPhotoGroupPicker.ItemsSource = null;
        WorkPhotoSortButton.Flyout = null;
        LayoutWorkPhotoPane(PreviewWorkspace.ActualWidth);
        VideoWorkOverlay.Visibility = Visibility.Visible;
        FocusVideoWorkEntrance(session);
        return true;
    }
}
