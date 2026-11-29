using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Input;
using Windows.System;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Windows.Media;
using Windows.Media.Core;
using Windows.Media.Playback;
using Windows.Storage;
using Windows.Storage.Streams;

namespace IPreview;

public sealed partial class MainWindow
{
    private sealed record MusicAlbum(string Name, Media[] Tracks, Media[] Covers);

    private MusicAlbum? musicPreview;
    private CancellationTokenSource? musicCoverLoad;
    private Media? currentAlbumTrack;
    private MusicAlbum? musicSession;
    private Media? musicTrack;
    private MediaPlayer? musicPlayer;
    private MediaSource? musicSource;
    private CancellationTokenSource? musicTrackLoad;
    private readonly DispatcherTimer musicClock = new() { Interval = TimeSpan.FromMilliseconds(150) };
    private readonly VideoSeek musicSeek = new();
    private readonly Dictionary<long, Task<BitmapImage?>> musicQueueArtwork = [];
    private (MusicAlbum Album, Media Track)? miniMusicArtworkFor;
    private CancellationTokenSource? miniMusicArtworkLoad;
    private (MusicAlbum Album, BitmapImage? Cover)? miniMusicAlbumArtwork;
    private bool musicBackground;
    private bool musicQueueShown;
    private bool musicLocked;
    private bool musicWantsPlay;
    private bool musicCanPlay;
    private bool musicEnded;
    private bool renderingMusic;
    private string? musicFailure;
    private MusicLyricLine[] musicLyrics = [];
    private int activeMusicLyric = -1;

    private static MusicAlbum? MusicAlbumFrom(string name, IEnumerable<Media> members, string folder)
    {
        var files = members.Where(item => item.ParentRelativePath == folder).ToArray();
        var tracks = files.Where(item => item.IsAudio)
            .OrderBy(item => item.FileName, MediaSearch.NaturalName).ToArray();
        if (tracks.Length == 0)
            return null;
        var covers = files.Where(item => item.IsImage && item.Available)
            .OrderBy(item => item.FileName, MediaSearch.NaturalName).ToArray();
        return new(name, tracks, covers);
    }

    private MusicAlbum AlbumForTrack(Media track)
    {
        var folder = track.ParentRelativePath;
        var name = folder.Length == 0 ? track.Source.Name : MediaFiles.FolderName(folder);
        var members = media.Where(item => item.Source.Id == track.Source.Id && item.Present && item.Id != track.Id);
        return MusicAlbumFrom(name, members.Append(track), folder)
            ?? throw new InvalidOperationException("已索引曲目应归属于其实际目录。");
    }

    private void PreviewCurrentMusic(object sender, RoutedEventArgs args)
    {
        if (currentAlbumTrack is not { } track || SelectingAlbumMembers)
            return;
        var items = tiles.ToList();
        var index = items.FindIndex(tile => tile.Media.Id == track.Id);
        if (index >= 0)
            OpenPreview(items, index, new(browseMode, Columns));
    }

    private void ShowMusicTrack(Media selectedTrack)
    {
        var attach = musicPreview is null;
        MusicAlbum album;
        if (musicSession is { } current && ContainsMusicTrack(current, selectedTrack))
            album = current;
        else
        {
            EndMusicSession();
            musicSession = album = AlbumForTrack(selectedTrack);
        }

        SetMusicPreviewAlbum(album);
        PrepareImagePreview(image: false);
        MainImage.Visibility = VideoSurface.Visibility = PreviewError.Visibility = Visibility.Collapsed;
        VideoControls.Visibility = Visibility.Collapsed;
        MusicStage.Visibility = MusicControls.Visibility = Visibility.Visible;
        if (attach)
        {
            musicBackground = false;
            SetPreviewVideoLock(false);
            SetMusicLock(false);
        }
        ApplyMusicLayout();
        if (musicTrack?.Id == selectedTrack.Id)
            FocusMusicTrack(selectedTrack);
        else
            StartMusicTrack(selectedTrack, play: true);
        UpdatePreviewNavigation();
        RefreshPreviewNeighbors();
        RenderMusic();
    }

    private void SetMusicPreviewAlbum(MusicAlbum album)
    {
        if (ReferenceEquals(musicPreview, album))
            return;
        musicPreview = album;
        musicCoverLoad?.Cancel();
        musicQueueArtwork.Clear();
        MusicDeck.Artwork = null;
        MusicAlbumTitle.Text = album.Name;
        MusicTracks.ItemsSource = album.Tracks;
        _ = LoadMusicPreviewCover(album);
    }

    private void RefreshMusicSessionFromCatalog()
    {
        if (musicTrack is not { } previous)
            return;
        var updated = media.Find(item => item.Id == previous.Id && item.IsAudio);
        if (updated is not { Available: true } || !MusicMediaIsAccessible(updated))
        {
            if (musicPreview is not null)
                ClosePreview();
            EndMusicSession();
            return;
        }

        musicTrack = updated;
        var album = AlbumForTrack(updated);
        var albumChanged = musicSession is not { } current || current.Name != album.Name ||
            !current.Tracks.SequenceEqual(album.Tracks) || !current.Covers.SequenceEqual(album.Covers);
        if (albumChanged)
        {
            musicSession = album;
            if (musicPreview is not null)
                SetMusicPreviewAlbum(album);
        }

        // Reuse the active file handle after a rename, but restart an open still using the old path.
        if (musicPlayer is null && (previous.RelativePath != updated.RelativePath || previous.Source.Path != updated.Source.Path))
        {
            StartMusicTrack(updated, musicWantsPlay);
            return;
        }

        if (musicPreview is not null)
            FocusMusicTrack(updated, revealTrack: albumChanged);
        RenderMusic();
    }

    private static bool MusicMediaIsAccessible(Media track)
    {
        try
        {
            _ = MediaFiles.OpenPath(track);
            return true;
        }
        catch (IOException) { return false; }
        catch (UnauthorizedAccessException) { return false; }
    }

    private static bool ContainsMusicTrack(MusicAlbum album, Media track) =>
        album.Tracks.Any(item => item.Id == track.Id);

    private void FocusMusicTrack(Media track, bool revealTrack = true)
    {
        var index = previewTiles.FindIndex(tile => tile.Media.Id == track.Id);
        if (index >= 0)
            previewIndex = index;
        UpdateImagePreviewIndex(spread: null);
        PreviewTitle.Text = track.FileName;
        MusicSongTitle.Text = Path.GetFileNameWithoutExtension(track.FileName);
        var queuedTrack = musicPreview?.Tracks.FirstOrDefault(item => item.Id == track.Id);
        MusicTracks.SelectedItem = queuedTrack;
        if (revealTrack)
            RevealSelectedMusicTrack();
        UpdatePreviewNavigation();
    }

    private void RevealSelectedMusicTrack()
    {
        if (!musicQueueShown || MusicTracks.SelectedItem is not Media track)
            return;

        if (MusicTracks.ContainerFromItem(track) is FrameworkElement row)
        {
            for (var parent = VisualTreeHelper.GetParent(row); parent is not null && parent != MusicTracks;
                 parent = VisualTreeHelper.GetParent(parent))
            {
                if (parent is not ScrollContentPresenter { ViewportHeight: > 0 } viewport)
                    continue;

                const double layoutTolerance = 0.5;
                var top = row.TransformToVisual(viewport).TransformPoint(default).Y;
                if (top < -layoutTolerance || top + row.ActualHeight > viewport.ViewportHeight + layoutTolerance)
                    row.StartBringIntoView(new BringIntoViewOptions
                    {
                        VerticalAlignmentRatio = top < -layoutTolerance ? 0 : 1,
                        AnimationDesired = false,
                    });
                return;
            }
        }

        // An unrealized item needs the ListView to create its container first.
        MusicTracks.ScrollIntoView(track, ScrollIntoViewAlignment.Default);
    }

    private async void StartMusicTrack(Media track, bool play)
    {
        musicTrackLoad?.Cancel();
        ReleaseMusicPlayer();
        musicTrack = track;
        musicCanPlay = musicEnded = false;
        musicWantsPlay = play;
        musicFailure = null;
        musicLyrics = [];
        activeMusicLyric = -1;
        SetMusicLyrics([]);
        if (musicPreview is not null)
            FocusMusicTrack(track);
        RenderMusic();
        using var request = new CancellationTokenSource();
        musicTrackLoad = request;
        try
        {
            var file = await OpenMediaFile(track, request.Token);
            if (request.IsCancellationRequested)
                return;
            OpenMusicPlayer(file);
            var lyrics = await ReadMusicLyrics(track, file, request.Token);
            if (!request.IsCancellationRequested)
            {
                musicLyrics = lyrics;
                SetMusicLyrics(lyrics);
                RenderMusic();
            }
        }
        catch (OperationCanceledException) when (request.IsCancellationRequested) { }
        catch (Exception error) when (MediaFailure(error))
        {
            if (!request.IsCancellationRequested)
                FailMusicTrack(error.Message);
        }
        finally
        {
            if (ReferenceEquals(musicTrackLoad, request))
                musicTrackLoad = null;
        }
    }

    private void OpenMusicPlayer(StorageFile file)
    {
        var opened = new MediaPlayer();
        musicPlayer = opened;
        opened.CommandManager.IsEnabled = false;
        opened.MediaOpened += (_, _) => DispatcherQueue.TryEnqueue(() =>
        {
            if (!ReferenceEquals(musicPlayer, opened))
                return;
            musicCanPlay = true;
            RenderMusic();
        });
        opened.MediaFailed += (_, args) =>
        {
            var error = args.ErrorMessage;
            DispatcherQueue.TryEnqueue(() =>
            {
                if (ReferenceEquals(musicPlayer, opened))
                    FailMusicTrack(error);
            });
        };
        opened.MediaEnded += (_, _) => DispatcherQueue.TryEnqueue(() =>
        {
            if (!ReferenceEquals(musicPlayer, opened))
                return;
            if (MoveMusicTrack(1, play: true))
                return;
            musicWantsPlay = false;
            musicEnded = true;
            musicSeek.Reset();
            RenderMusic();
        });
        musicSource = MediaSource.CreateFromStorageFile(file);
        opened.Source = musicSource;
        if (musicWantsPlay)
            opened.Play();
        musicClock.Start();
    }

    private void FailMusicTrack(string detail)
    {
        ReleaseMusicPlayer();
        musicCanPlay = musicWantsPlay = false;
        musicFailure = string.IsNullOrWhiteSpace(detail)
            ? "无法播放此曲目。" : $"无法播放此曲目。{Environment.NewLine}{detail}";
        RenderMusic();
    }

    private void ReleaseMusicPlayer()
    {
        musicClock.Stop();
        musicSeek.Reset();
        if (musicPlayer is not { } active)
            return;
        musicPlayer = null;
        var source = musicSource;
        musicSource = null;
        using (active)
        using (source)
        {
            if (active.PlaybackSession.CanPause)
                active.Pause();
            active.Source = null;
        }
    }

    private void EndMusicSession()
    {
        musicTrackLoad?.Cancel();
        ReleaseMusicPlayer();
        musicSession = null;
        musicTrack = null;
        musicBackground = musicCanPlay = musicWantsPlay = musicEnded = false;
        musicFailure = null;
        musicLyrics = [];
        activeMusicLyric = -1;
        RenderMusic();
    }

    private int CurrentMusicIndex => musicSession is { } album
        ? Array.FindIndex(album.Tracks, track => track.Id == musicTrack?.Id) : -1;

    private bool MoveMusicTrack(int direction, bool? play = null)
    {
        var index = CurrentMusicIndex;
        var destination = index + direction;
        if (index < 0 || musicSession is not { } album || destination < 0 || destination >= album.Tracks.Length)
            return false;
        StartMusicTrack(album.Tracks[destination], play ?? musicWantsPlay);
        return true;
    }

    private void ChangeMusicTrack(object sender, SelectionChangedEventArgs args)
    {
        if (musicPreview is not null && !previewClosing && MusicTracks.SelectedItem is Media track &&
            track.Id != musicTrack?.Id)
            StartMusicTrack(track, play: true);
    }

    private void LoadQueueArtwork(object sender, RoutedEventArgs args) => LoadQueueArtwork((Image)sender);

    private void UpdateQueueArtwork(FrameworkElement sender, DataContextChangedEventArgs args)
    {
        if (sender.IsLoaded)
            LoadQueueArtwork((Image)sender);
    }

    private async void LoadQueueArtwork(Image image)
    {
        image.Source = null;
        if (image.DataContext is not Media { Available: true } track || musicPreview is not { } album ||
            !ContainsMusicTrack(album, track))
            return;
        if (!musicQueueArtwork.TryGetValue(track.Id, out var request))
            musicQueueArtwork[track.Id] = request = ReadTrackMusicCover(track, 96);
        var artwork = await request;
        if (image.IsLoaded && ReferenceEquals(image.DataContext, track) && ReferenceEquals(musicPreview, album))
            image.Source = artwork;
    }

    private void PlayMusicInBackground(object sender, RoutedEventArgs args)
    {
        if (musicTrack is null || musicPreview is null)
            return;
        musicBackground = true;
        ClosePreview();
    }

    private void OpenMiniMusic(object sender, RoutedEventArgs args)
    {
        if (musicSession is not { } album || musicTrack is not { } track)
            return;

        var items = tiles.ToList();
        var index = items.FindIndex(tile => tile.Media.Id == track.Id);
        var layout = new BrowseLayout(browseMode, Columns);
        if (index < 0)
        {
            items = album.Tracks.Select((item, offset) => new Tile(item, offset)).ToList();
            index = CurrentMusicIndex;
            layout = new(BrowseMode.List, 1);
        }
        MiniMusicCoverButton.Flyout.Hide();
        OpenPreview(items, index, layout);
    }

    private void PreviousMusic(object sender, RoutedEventArgs args) => MoveMusicTrack(-1);
    private void NextMusic(object sender, RoutedEventArgs args) => MoveMusicTrack(1);
    private void PlayPauseMusic(object sender, RoutedEventArgs args) => ToggleMusic();

    private void ToggleMusic()
    {
        if (!musicCanPlay || musicPlayer is not { } active)
            return;

        musicWantsPlay = !musicWantsPlay;
        if (musicWantsPlay)
        {
            if (musicEnded)
            {
                musicEnded = false;
                active.PlaybackSession.Position = TimeSpan.Zero;
            }
            active.Play();
        }
        else
        {
            active.Pause();
        }
        RenderMusic();
    }

    private void MusicLockClicked(object sender, RoutedEventArgs args)
    {
        SetMusicLock(MusicLock.IsChecked == true);
        PreviewCanvas.Focus(FocusState.Programmatic);
    }

    private void SetMusicLock(bool locked)
    {
        musicLocked = locked;
        MusicLock.IsChecked = locked;
        MusicLock.Content = locked ? "已锁定" : "未锁定";
        var navigation = previewLayout.Mode switch
        {
            BrowseMode.List => "↑ / ↓ 切换媒体",
            BrowseMode.Gallery => "← / → 切换媒体",
            _ => "方向键 切换媒体"
        };
        PreviewHint.Text = locked
            ? "↑ / ↓ 切换曲目    ← / → 跳转 15 秒    Space 播放或暂停    Enter 解锁"
            : $"{navigation}    Enter 锁定    Space / Esc 退出";
        UpdatePreviewNavigation();
    }

    private bool HandleMusicPreviewKey(KeyRoutedEventArgs args)
    {
        if (musicPreview is null)
            return false;

        if (args.Key is VirtualKey.Enter or VirtualKey.Space &&
            FocusManager.GetFocusedElement(Root.XamlRoot) is Button { FocusState: FocusState.Keyboard } button &&
            (button == OpenMusicQueueButton || button == CloseMusicQueueButton))
            return false;

        if (args.Key == VirtualKey.Enter)
        {
            args.Handled = true;
            if (!args.KeyStatus.WasKeyDown)
                SetMusicLock(!musicLocked);
            return true;
        }

        if (musicLocked && args.Key is VirtualKey.Up or VirtualKey.Down or VirtualKey.Left or VirtualKey.Right or VirtualKey.Space)
        {
            args.Handled = true;
            if (args.KeyStatus.WasKeyDown)
                return true;

            switch (args.Key)
            {
                case VirtualKey.Up:
                    MoveMusicTrack(-1);
                    break;
                case VirtualKey.Down:
                    MoveMusicTrack(1);
                    break;
                case VirtualKey.Left:
                    SeekMusicBy(-VideoSeekInterval);
                    break;
                case VirtualKey.Right:
                    SeekMusicBy(VideoSeekInterval);
                    break;
                case VirtualKey.Space:
                    ToggleMusic();
                    break;
            }
            return true;
        }

        var direction = args.Key switch
        {
            VirtualKey.Left => BrowseDirection.Left,
            VirtualKey.Right => BrowseDirection.Right,
            VirtualKey.Up => BrowseDirection.Up,
            VirtualKey.Down => BrowseDirection.Down,
            _ => (BrowseDirection?)null
        };
        if (direction is { } arrow)
        {
            args.Handled = true;
            MovePreview(arrow);
            return true;
        }

        return false;
    }

    private void SeekMusicBy(int offset)
    {
        if (musicPlayer is { } active)
            SeekMusicTo((musicSeek.Target ?? active.PlaybackSession.Position.TotalSeconds) + offset);
    }

    private void MusicProgressChanged(object sender, RangeBaseValueChangedEventArgs args)
    {
        if (!renderingMusic)
            SeekMusicTo(args.NewValue);
    }

    private void SeekMusicTo(double seconds)
    {
        if (musicPlayer is not { } active || !active.PlaybackSession.CanSeek)
            return;
        var duration = active.PlaybackSession.NaturalDuration.TotalSeconds;
        if (duration <= 0)
            return;
        musicEnded = false;
        if (musicSeek.RequestPosition(Math.Clamp(seconds, 0, duration), SeekClock) is double next)
            active.PlaybackSession.Position = TimeSpan.FromSeconds(next);
        RenderMusic();
    }

    private void RenderMusic()
    {
        var session = musicPlayer?.PlaybackSession;
        var playing = musicWantsPlay && session?.PlaybackState == MediaPlaybackState.Playing;
        var duration = session?.NaturalDuration.TotalSeconds ?? 0;
        var canSeek = musicCanPlay && session?.CanSeek == true && duration > 0;
        var actual = musicEnded ? duration : session?.Position.TotalSeconds ?? 0;
        if (canSeek && musicSeek.Observe(actual, SeekClock, playing) is double next)
            session!.Position = TimeSpan.FromSeconds(next);
        var position = Math.Clamp(musicSeek.Target ?? actual, 0, duration);
        var index = CurrentMusicIndex;

        MusicDeck.IsPlaying = playing && musicPreview is not null;
        var mini = musicBackground && musicPreview is null;
        UpdateMiniMusicArtwork(mini);
        if (musicPreview is not null)
        {
            MusicPrevious.IsEnabled = index > 0;
            MusicNext.IsEnabled = musicSession is { } album && index + 1 < album.Tracks.Length;
            MusicPlayPause.IsEnabled = musicCanPlay;
            MusicPlayPauseIcon.Glyph = musicWantsPlay ? "\uE769" : "\uE768";
            MusicElapsed.Text = FormatTime(TimeSpan.FromSeconds(position));
            MusicDuration.Text = FormatTime(TimeSpan.FromSeconds(duration));
            MusicTrackError.Visibility = musicFailure is null ? Visibility.Collapsed : Visibility.Visible;
            MusicTrackError.Text = musicFailure ?? "";
        }
        if (mini)
        {
            MiniMusicTrack.Text = musicTrack is { } track ? Path.GetFileNameWithoutExtension(track.FileName) : "";
            MiniMusicPrevious.IsEnabled = index > 0;
            MiniMusicNext.IsEnabled = musicSession is { } album && index + 1 < album.Tracks.Length;
            MiniMusicPlayPause.IsEnabled = musicCanPlay;
            MiniMusicPlayPauseIcon.Glyph = musicWantsPlay ? "\uE769" : "\uE768";
            MiniMusicError.Text = musicFailure ?? "";
            MiniMusicError.Visibility = musicFailure is null ? Visibility.Collapsed : Visibility.Visible;
        }

        renderingMusic = true;
        SetProgress(MusicTimeline);
        SetProgress(MiniMusicTimeline);
        renderingMusic = false;
        UpdateActiveMusicLyric(position);

        void SetProgress(Slider slider)
        {
            slider.IsEnabled = canSeek;
            slider.Maximum = duration > 0 ? duration : 1;
            slider.Value = position;
        }
    }

    private void UpdateMiniMusicArtwork(bool visible)
    {
        if (visible && musicSession is { } album && musicTrack is { } track)
        {
            if (MiniMusicCoverButton.Visibility != Visibility.Visible)
            {
                MiniMusicCoverButton.Visibility = Visibility.Visible;
                UpdateSidebarFooterLayout();
            }
            if (miniMusicArtworkFor is not { } artwork ||
                !ReferenceEquals(artwork.Album, album) || artwork.Track != track)
            {
                miniMusicArtworkFor = (album, track);
                MiniMusicCover.ImageSource = null;
                MiniMusicCoverPlaceholder.Visibility = Visibility.Visible;
                miniMusicArtworkLoad?.Cancel();
                _ = ReadMiniMusicArtwork(album, track);
            }
        }
        else if (MiniMusicCoverButton.Visibility == Visibility.Visible)
        {
            MiniMusicCoverButton.Flyout.Hide();
            MiniMusicCoverButton.Visibility = Visibility.Collapsed;
            UpdateSidebarFooterLayout();
            MiniMusicCover.ImageSource = null;
            miniMusicArtworkFor = null;
            miniMusicArtworkLoad?.Cancel();
        }

        if (miniMusicAlbumArtwork is { } cached && !ReferenceEquals(cached.Album, musicSession))
            miniMusicAlbumArtwork = null;
    }

    private async Task ReadMiniMusicArtwork(MusicAlbum album, Media track)
    {
        using var request = new CancellationTokenSource();
        miniMusicArtworkLoad = request;
        try
        {
            const int width = 96;
            var cover = track.Available ? await ReadTrackMusicCover(track, width, request.Token) : null;
            if (cover is null && !request.IsCancellationRequested)
            {
                if (miniMusicAlbumArtwork is { } cached && ReferenceEquals(cached.Album, album))
                    cover = cached.Cover;
                else
                {
                    cover = await ReadMusicCover(album, width, request.Token);
                    request.Token.ThrowIfCancellationRequested();
                    miniMusicAlbumArtwork = (album, cover);
                }
            }
            if (!request.IsCancellationRequested)
            {
                MiniMusicCover.ImageSource = cover;
                MiniMusicCoverPlaceholder.Visibility = cover is null ? Visibility.Visible : Visibility.Collapsed;
            }
        }
        catch (OperationCanceledException) when (request.IsCancellationRequested) { }
        finally
        {
            if (ReferenceEquals(miniMusicArtworkLoad, request))
                miniMusicArtworkLoad = null;
        }
    }

    private void ResetMusicPreview()
    {
        if (musicPreview is null)
            return;
        musicPreview = null;
        musicLocked = false;
        musicCoverLoad?.Cancel();
        MusicStage.Visibility = MusicControls.Visibility = Visibility.Collapsed;
        MusicTracks.ItemsSource = null;
        musicQueueArtwork.Clear();
        MusicDeck.Artwork = null;
        MusicDeck.IsPlaying = false;
        if (!musicBackground)
            EndMusicSession();
        else
            RenderMusic();
    }

    private async Task LoadMusicPreviewCover(MusicAlbum album)
    {
        using var request = new CancellationTokenSource();
        musicCoverLoad = request;
        try
        {
            var cover = await ReadMusicCover(album, 720, request.Token);
            if (ReferenceEquals(album, musicPreview) && !request.IsCancellationRequested)
            {
                MusicDeck.Artwork = cover;
            }
        }
        catch (OperationCanceledException) when (request.IsCancellationRequested) { }
        finally
        {
            if (ReferenceEquals(musicCoverLoad, request))
                musicCoverLoad = null;
        }
    }

    private static async Task<BitmapImage?> ReadMusicCover(MusicAlbum album, int width, CancellationToken cancellationToken = default)
    {
        foreach (var image in album.Covers)
        {
            cancellationToken.ThrowIfCancellationRequested();
            if (await ReadCoverImage(image, width, cancellationToken) is { } bitmap)
                return bitmap;
        }
        cancellationToken.ThrowIfCancellationRequested();
        foreach (var track in album.Tracks.Where(track => track.Available))
        {
            if (await ReadTrackMusicCover(track, width, cancellationToken) is { } cover)
                return cover;
        }
        return null;
    }

    private static async Task<BitmapImage?> ReadTrackMusicCover(Media track, int width,
        CancellationToken cancellationToken = default)
    {
        cancellationToken.ThrowIfCancellationRequested();
        try
        {
            var file = await OpenMediaFile(track, cancellationToken);
            if (file.FileType.Equals(".mp3", StringComparison.OrdinalIgnoreCase) &&
                await ReadMp3Cover(file, width, cancellationToken) is { } mp3)
                return mp3;
            using var reader = new MediaPlayer();
            reader.CommandManager.IsEnabled = false;
            return await ReadNativeMusicCover(reader.SystemMediaTransportControls.DisplayUpdater, file, width, cancellationToken);
        }
        catch (Exception error) when (MediaFailure(error))
        {
            return null;
        }
    }

    private static async Task<BitmapImage?> ReadNativeMusicCover(SystemMediaTransportControlsDisplayUpdater updater,
        StorageFile file, int width, CancellationToken cancellationToken)
    {
        try
        {
            updater.ClearAll();
            if (!await updater.CopyFromFileAsync(MediaPlaybackType.Music, file).AsTask(cancellationToken) ||
                updater.Thumbnail is not { } art)
                return null;
            using var stream = await art.OpenReadAsync().AsTask(cancellationToken);
            return await DecodeCoverStream(stream, width, cancellationToken);
        }
        catch (Exception error) when (MediaFailure(error))
        {
            return null;
        }
    }

    private static async Task<BitmapImage?> ReadMp3Cover(StorageFile file, int width, CancellationToken cancellationToken)
    {
        using var stream = await file.OpenReadAsync().AsTask(cancellationToken);
        using var input = stream.AsStreamForRead();
        foreach (var picture in await Mp3Artwork.ReadAsync(input, cancellationToken))
        {
            cancellationToken.ThrowIfCancellationRequested();
            try
            {
                using var contents = new MemoryStream(picture.Array!, picture.Offset, picture.Count, writable: false);
                using var source = contents.AsRandomAccessStream();
                if (await DecodeCoverStream(source, width, cancellationToken) is { } bitmap)
                    return bitmap;
            }
            catch (Exception error) when (MediaFailure(error)) { }
        }
        return null;
    }

    private static async Task<BitmapImage?> DecodeCoverStream(IRandomAccessStream source, int width,
        CancellationToken cancellationToken)
    {
        var bitmap = new BitmapImage { DecodePixelWidth = width };
        await bitmap.SetSourceAsync(source).AsTask(cancellationToken);
        return bitmap.PixelWidth > 0 ? bitmap : null;
    }

    private static async Task<BitmapImage?> ReadCoverImage(Media image, int width, CancellationToken cancellationToken = default)
    {
        try
        {
            var bitmap = await DecodeImage(image, width, false, cancellationToken: cancellationToken);
            return bitmap.PixelWidth > 0 ? bitmap : null;
        }
        catch (Exception error) when (MediaFailure(error))
        {
            return null;
        }
    }

    private async void LoadLibraryMusicCover(Border surface, IReadOnlyList<Media> configured, MusicAlbum album)
    {
        var context = surface.DataContext;
        var artwork = new Grid();
        var placeholder = new FontIcon { Glyph = "\uE8D6", FontSize = 22, Opacity = 0.65 };
        artwork.Children.Add(placeholder);
        var image = new Image { Stretch = Stretch.UniformToFill };
        artwork.Children.Add(image);
        surface.Child = artwork;

        var manual = await Task.WhenAll(configured.Select(cover => ReadCoverImage(cover, 360)));
        if (!CurrentArtwork())
            return;
        if (manual.Length != 0 && manual.All(bitmap => bitmap is not null))
        {
            surface.Child = CoverGrid(manual.Select(bitmap => new Image
            {
                Source = bitmap!, Stretch = Stretch.UniformToFill
            }).ToArray());
            return;
        }

        var cover = await ReadMusicCover(album, 360);
        if (cover is not null && CurrentArtwork())
        {
            image.Source = cover;
            placeholder.Visibility = Visibility.Collapsed;
        }

        bool CurrentArtwork() => ReferenceEquals(context, surface.DataContext) && ReferenceEquals(surface.Child, artwork);
    }
}
