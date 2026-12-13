using System.Globalization;
using System.Runtime.InteropServices;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Windows.Foundation.Collections;
using Windows.Media.Core;
using Windows.Media.Playback;
using Windows.System;

namespace IPreview;

public sealed partial class MainWindow
{
    private sealed record SubtitleTrack(int Index, string Label, string Name, string Language, bool IsFallback);

    private static readonly double[] PlaybackRates = [0.1, 0.25, 0.5, 0.75, 1, 1.25, 1.5, 2, 3, 5, 10];
    // Media Foundation can report faster rates as supported even when a local video stalls.
    private const double MaximumNativePlaybackRate = 3;
    private static readonly SubtitleTrack SubtitlesOff = new(-1, "关闭字幕", "", "", false);
    private readonly MenuFlyout playbackSettingsMenu = new();
    private readonly MenuFlyoutSubItem playbackRateMenu = new() { Text = "倍速" };
    private readonly MenuFlyoutSubItem playbackSubtitleMenu = new() { Text = "字幕" };
    private MediaPlaybackItem? nativeVideoItem;
    private bool nativeVideoOpened;
    private bool nativeRatePending;
    private double playbackRate = 1;
    private SubtitleTrack? requestedSubtitle;
    private IReadOnlyList<SubtitleTrack> subtitleTracks = [];
    private int selectedSubtitle = -1;
    private int? fallbackSubtitleCount;
    private bool subtitleDiscoveryComplete;

    private void InitializePlaybackSettings()
    {
        playbackSettingsMenu.Items.Add(playbackRateMenu);
        playbackSettingsMenu.Items.Add(playbackSubtitleMenu);
        playbackSettingsMenu.Opening += (_, _) =>
        {
            if (nativeVideoItem is not null)
                RefreshNativeSubtitles();
            else if (fallbackVideo is { } fallback)
                RefreshFallbackSubtitles(fallback, fallback.State);

            playbackRateMenu.Items.Clear();
            foreach (var rate in PlaybackRates)
            {
                var supported = SupportsPlaybackRate(rate);
                var label = FormattableString.Invariant($"{rate:0.##}×");
                if (!supported && rate > MaximumNativePlaybackRate)
                    label += "（需 LibVLC）";
                else if (!supported)
                    label += "（此视频不支持）";
                else if (fallbackVideo is not null && (rate < 0.25 || rate > 4))
                    label += "（无声）";
                var item = new ToggleMenuFlyoutItem
                {
                    Text = label,
                    IsChecked = rate == playbackRate,
                    IsEnabled = supported
                };
                item.Click += (_, _) => ChoosePlaybackRate(rate);
                playbackRateMenu.Items.Add(item);
            }
            UpdateSubtitleMenu();
        };
        PlaybackSettingsButton.Flyout = playbackSettingsMenu;
    }

    private void PlaybackSettingsFocused(object sender, RoutedEventArgs args)
    {
        if (BrowsingVideoWork && !workVideoActive)
            SetActiveWorkPane(video: true);
    }

    private bool HandlePlaybackSettingsEscape(KeyRoutedEventArgs args)
    {
        if (!playbackSettingsMenu.IsOpen || args.Key != VirtualKey.Escape)
            return false;

        args.Handled = true;
        if (!args.KeyStatus.WasKeyDown)
            playbackSettingsMenu.Hide();
        return true;
    }

    private void ResetPlaybackSettings(bool video)
    {
        playbackSettingsMenu.Hide();
        playbackRate = 1;
        nativeRatePending = false;
        requestedSubtitle = null;
        BeginFallbackSubtitleDiscovery();
        PlaybackSettingsButton.Visibility = video ? Visibility.Visible : Visibility.Collapsed;
        PlaybackSettingsButton.IsEnabled = video;
        PreviewSortButton.Visibility = video || BrowsingVideoWork ? Visibility.Collapsed : Visibility.Visible;
    }

    private bool SupportsPlaybackRate(double rate) =>
        fallbackVideo is not null || (rate <= MaximumNativePlaybackRate &&
            (!nativeVideoOpened || player is not { } active ||
             active.PlaybackSession.IsSupportedPlaybackRateRange(rate, rate)));

    private void ChoosePlaybackRate(double rate)
    {
        if (!SupportsPlaybackRate(rate))
            return;
        if (fallbackVideo is { } fallback && !fallback.SetRate(rate))
        {
            PreviewHint.Text = "此视频无法使用所选倍速。";
            return;
        }
        playbackRate = rate;
        nativeRatePending = fallbackVideo is null;
    }

    private void ApplyNativePlaybackRate(MediaPlayer active)
    {
        var session = active.PlaybackSession;
        if (session.PlaybackRate == playbackRate)
            return;
        try
        {
            session.PlaybackRate = playbackRate;
        }
        catch (COMException)
        {
            playbackRate = session.PlaybackRate;
            PreviewHint.Text = "此视频无法使用所选倍速。";
        }
    }

    private void UpdateSubtitleMenu()
    {
        playbackSubtitleMenu.Items.Clear();
        AddOption(SubtitlesOff);
        foreach (var track in subtitleTracks)
            AddOption(track);
        if (subtitleTracks.Count == 0)
        {
            playbackSubtitleMenu.Items.Add(new MenuFlyoutItem
            {
                Text = subtitleDiscoveryComplete ? "无可用的内嵌字幕" : "正在读取内嵌字幕…",
                IsEnabled = false
            });
        }

        void AddOption(SubtitleTrack track)
        {
            var item = new ToggleMenuFlyoutItem
            {
                Text = track.Label,
                IsChecked = track.Index == selectedSubtitle
            };
            item.Click += (_, _) =>
            {
                requestedSubtitle = track;
                if (nativeVideoItem is not null)
                    RefreshNativeSubtitles();
                else if (fallbackVideo is { } fallback && fallbackSubtitleCount is not null)
                    ApplyFallbackSubtitle(fallback);
            };
            playbackSubtitleMenu.Items.Add(item);
        }
    }

    private void NativeSubtitleTracksChanged(MediaPlaybackItem item, IVectorChangedEventArgs args)
    {
        DispatcherQueue.TryEnqueue(() =>
        {
            if (!previewClosing && ReferenceEquals(nativeVideoItem, item))
                RefreshNativeSubtitles();
        });
    }

    private void RefreshNativeSubtitles()
    {
        if (nativeVideoItem is not { } item)
            return;

        var metadata = item.TimedMetadataTracks;
        List<SubtitleTrack> tracks = [];
        for (var index = 0; index < metadata.Count; index++)
        {
            var track = metadata[index];
            if (track.TimedMetadataKind is not (TimedMetadataKind.Caption or TimedMetadataKind.Subtitle))
                continue;

            var name = !string.IsNullOrWhiteSpace(track.Label) ? track.Label : track.Name ?? "";
            var language = SubtitleLanguageName(track.Language);
            var label = !string.IsNullOrWhiteSpace(name) ? name :
                language.Length > 0 ? language : $"字幕轨道 {tracks.Count + 1}";
            tracks.Add(new(index, label, name, language, IsFallback: false));
        }

        var selected = ResolveRequestedSubtitle(tracks, fallback: false);
        var current = -1;
        foreach (var track in tracks)
        {
            var index = (uint)track.Index;
            var mode = metadata.GetPresentationMode(index);
            if (selected is { } requested)
            {
                var desired = track.Index == requested
                    ? TimedMetadataTrackPresentationMode.PlatformPresented : TimedMetadataTrackPresentationMode.Disabled;
                if (mode != desired)
                    metadata.SetPresentationMode(index, desired);
                mode = desired;
            }
            if (mode == TimedMetadataTrackPresentationMode.PlatformPresented)
                current = track.Index;
        }
        UpdateSubtitleTracks(tracks, current, nativeVideoOpened || tracks.Count > 0);
    }

    private static string SubtitleLanguageName(string? language)
    {
        if (string.IsNullOrWhiteSpace(language) || language == "und")
            return "";
        try
        {
            return CultureInfo.GetCultureInfo(language).EnglishName;
        }
        catch (CultureNotFoundException)
        {
            return language;
        }
    }

    private void BeginFallbackSubtitleDiscovery()
    {
        fallbackSubtitleCount = null;
        UpdateSubtitleTracks([], -1, complete: false);
    }

    private void RefreshFallbackSubtitles(LibVlcVideoPlayback fallback, LibVlcNative.State state)
    {
        if (state is not (LibVlcNative.State.Playing or LibVlcNative.State.Paused or LibVlcNative.State.Ended))
            return;

        var count = fallback.SubtitleCount;
        var current = fallback.SelectedSubtitle;
        if (count != fallbackSubtitleCount)
        {
            var tracks = fallback.ReadSubtitles().Select((track, index) =>
            {
                var (id, label) = track;
                var languageStart = label.LastIndexOf(" - [", StringComparison.Ordinal);
                var hasLanguage = languageStart >= 0 && label.EndsWith(']');
                var name = hasLanguage ? label[..languageStart] : label;
                var language = hasLanguage ? label[(languageStart + 4)..^1] : "";
                return new SubtitleTrack(id, label.Length > 0 ? label : $"字幕轨道 {index + 1}",
                    name, language, IsFallback: true);
            }).ToList();
            fallbackSubtitleCount = count;
            UpdateSubtitleTracks(tracks, current, complete: true);
            ApplyFallbackSubtitle(fallback);
        }
        else if (current != selectedSubtitle)
        {
            UpdateSubtitleTracks(subtitleTracks, current, complete: true);
        }
    }

    private void ApplyFallbackSubtitle(LibVlcVideoPlayback fallback)
    {
        if (ResolveRequestedSubtitle(subtitleTracks, fallback: true) is int selected &&
            (fallback.SelectedSubtitle == selected || fallback.SelectSubtitle(selected)))
            UpdateSubtitleTracks(subtitleTracks, selected, complete: true);
    }

    private int? ResolveRequestedSubtitle(IReadOnlyList<SubtitleTrack> tracks, bool fallback)
    {
        if (requestedSubtitle is not { } requested)
            return null;
        if (requested.Index == SubtitlesOff.Index)
            return SubtitlesOff.Index;
        if (requested.IsFallback == fallback)
            return tracks.FirstOrDefault(track => track.Index == requested.Index)?.Index;

        // Each backend assigns its own IDs. Carry a choice across recovery only when its
        // name or language identifies a single track in the replacement player.
        var matches = tracks.Where(track =>
            (requested.Name.Length > 0 && string.Equals(track.Name, requested.Name, StringComparison.OrdinalIgnoreCase)) ||
            string.Equals(track.Label, requested.Label, StringComparison.OrdinalIgnoreCase)).ToArray();
        if (matches.Length == 1)
            return matches[0].Index;
        if (requested.Language.Length == 0)
            return null;
        var candidates = matches.Length > 1 ? matches : tracks;
        var languageMatches = candidates.Where(track =>
            string.Equals(track.Language, requested.Language, StringComparison.OrdinalIgnoreCase)).ToArray();
        return languageMatches.Length == 1 ? languageMatches[0].Index : null;
    }

    private void UpdateSubtitleTracks(IReadOnlyList<SubtitleTrack> tracks, int selected, bool complete)
    {
        var changed = selectedSubtitle != selected || subtitleDiscoveryComplete != complete ||
            !subtitleTracks.SequenceEqual(tracks);
        subtitleTracks = tracks;
        selectedSubtitle = selected;
        subtitleDiscoveryComplete = complete;
        if (changed && playbackSettingsMenu.IsOpen)
            UpdateSubtitleMenu();
    }
}
