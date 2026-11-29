using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Windows.Storage;
using Windows.Storage.Streams;
using Windows.UI.ViewManagement;

namespace IPreview;

public sealed partial class MainWindow
{
    private static async Task<MusicLyricLine[]> ReadMusicLyrics(Media track, StorageFile file, CancellationToken cancellationToken)
    {
        var local = await Task.Run(async () =>
        {
            try
            {
                var path = MediaFiles.ResolveIndexedPath(track.Source, Path.ChangeExtension(track.RelativePath, ".lrc"), false);
                using var stream = File.OpenRead(path);
                // Sidecars are small text files supplied alongside the currently indexed media.
                if (stream.Length > 1024 * 1024)
                    return Array.Empty<MusicLyricLine>();
                using var reader = new StreamReader(stream);
                return MusicLyrics.ParseTimed(await reader.ReadToEndAsync(cancellationToken));
            }
            catch (IOException) { return Array.Empty<MusicLyricLine>(); }
            catch (UnauthorizedAccessException) { return Array.Empty<MusicLyricLine>(); }
        }, cancellationToken);
        if (local.Length > 0)
            return local;

        if (file.FileType.Equals(".mp3", StringComparison.OrdinalIgnoreCase))
        {
            try
            {
                using var stream = await file.OpenReadAsync().AsTask(cancellationToken);
                using var input = stream.AsStreamForRead();
                if (await Mp3Artwork.ReadLyricsAsync(input, cancellationToken) is { } lyrics)
                    return MusicLyrics.ParsePlain(lyrics);
            }
            catch (Exception error) when (MediaFailure(error)) { }
        }

        try
        {
            const string lyricsKey = "System.Music.Lyrics";
            var properties = await file.Properties.RetrievePropertiesAsync([lyricsKey]).AsTask(cancellationToken);
            return properties.TryGetValue(lyricsKey, out var value) && value is string lyrics
                ? MusicLyrics.ParsePlain(lyrics) : [];
        }
        catch (Exception error) when (MediaFailure(error))
        {
            return [];
        }
    }

    private void SetMusicLyrics(MusicLyricLine[] lines)
    {
        var timed = lines.Length > 0 && lines[0].Seconds is not null;
        MusicLyricsList.SelectionMode = timed ? ListViewSelectionMode.Single : ListViewSelectionMode.None;
        MusicLyricsList.IsItemClickEnabled = timed;
        MusicLyricsList.ItemsSource = lines;
        MusicLyricsList.SelectedIndex = -1;
        MusicLyricsList.Visibility = lines.Length == 0 ? Visibility.Collapsed : Visibility.Visible;
        MusicLyricsEmpty.Visibility = lines.Length == 0 ? Visibility.Visible : Visibility.Collapsed;
    }

    private void UpdateActiveMusicLyric(double seconds)
    {
        if (musicPreview is null || MusicLyricsPane.Visibility != Visibility.Visible)
            return;
        var index = MusicLyrics.ActiveLine(musicLyrics, seconds);
        if (activeMusicLyric == index)
            return;
        activeMusicLyric = index;
        MusicLyricsList.SelectedIndex = index;
        if (index >= 0 && MusicLyricsList.ContainerFromIndex(index) is FrameworkElement current)
            current.StartBringIntoView(new BringIntoViewOptions
            {
                AnimationDesired = new UISettings().AnimationsEnabled, VerticalAlignmentRatio = .40
            });
        else if (index >= 0)
            MusicLyricsList.ScrollIntoView(musicLyrics[Math.Max(0, index - 2)], ScrollIntoViewAlignment.Leading);
        else if (musicLyrics.Length > 0)
            MusicLyricsList.ScrollIntoView(musicLyrics[0], ScrollIntoViewAlignment.Leading);
    }

    private void SeekMusicLyric(object sender, ItemClickEventArgs args)
    {
        if (args.ClickedItem is MusicLyricLine { Seconds: double seconds })
            SeekMusicTo(seconds);
    }

    private void ToggleMusicLyrics(object sender, RoutedEventArgs args)
    {
        ApplyMusicLayout();
        RenderMusic();
    }

    private void OpenMusicQueue(object sender, RoutedEventArgs args) =>
        SetMusicQueueShown(true, (Button)sender);

    private void CloseMusicQueue(object sender, RoutedEventArgs args) =>
        SetMusicQueueShown(false, (Button)sender);

    private void SetMusicQueueShown(bool shown, Button source)
    {
        var keyboard = source.FocusState == FocusState.Keyboard;
        musicQueueShown = shown;
        ApplyMusicLayout();
        if (shown)
        {
            MusicTracks.UpdateLayout();
            RevealSelectedMusicTrack();
        }

        if (keyboard)
            (shown ? CloseMusicQueueButton : OpenMusicQueueButton).Focus(FocusState.Keyboard);
        else
            PreviewCanvas.Focus(FocusState.Programmatic);
    }

    private void MusicStageResized(object sender, SizeChangedEventArgs args)
    {
        if (musicPreview is not null)
            ApplyMusicLayout();
    }

    private void ApplyMusicLayout()
    {
        var lyrics = MusicLyricsButton.IsChecked == true;
        var lyricsWereVisible = MusicLyricsPane.Visibility == Visibility.Visible;
        MusicLyricsPane.Visibility = lyrics ? Visibility.Visible : Visibility.Collapsed;
        MusicLyricsColumn.Width = lyrics ? new GridLength(1, GridUnitType.Star) : new GridLength(0);
        MusicPresentation.ColumnSpacing = lyrics ? 12 : 0;
        MusicDeck.MaxWidth = lyrics ? 400 : 680;
        MusicQueue.Visibility = musicQueueShown ? Visibility.Visible : Visibility.Collapsed;
        MusicQueueColumn.Width = new GridLength(musicQueueShown ? Math.Clamp(MusicStage.ActualWidth * .24, 132, 254) : 0);
        OpenMusicQueueButton.Visibility = musicQueueShown ? Visibility.Collapsed : Visibility.Visible;
        var lyricsLabel = lyrics ? "隐藏歌词" : "显示歌词";
        AutomationProperties.SetName(MusicLyricsButton, lyricsLabel);
        ToolTipService.SetToolTip(MusicLyricsButton, lyricsLabel);
        if (lyrics != lyricsWereVisible)
            activeMusicLyric = -1;
    }
}
