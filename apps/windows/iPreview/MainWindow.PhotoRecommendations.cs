using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;

namespace IPreview;

public sealed partial class MainWindow
{
    private CancellationTokenSource? recommendationScan;
    private HoverFlyout? recommendationsMenu;
    private HoverFlyout RecommendationOptions => recommendationsMenu ??= new(RecommendationStack, RecommendationsFlyout);

    private void CollapseRecommendations()
    {
        recommendationScan?.Cancel();
        recommendationsMenu?.Hide();
    }

    private void PeekRecommendations(object sender, Microsoft.UI.Xaml.Input.PointerRoutedEventArgs args)
    {
        if (!busy) RecommendationOptions.Peek(args);
    }

    private void OpenRecommendations(object sender, RoutedEventArgs args)
    {
        if (!busy) RecommendationOptions.Toggle();
    }

    private void RecommendationsOpened(object sender, object args)
    {
        RecommendationArtwork.Opacity = 0;
        RecommendationRows.Children.Clear();
        RecommendationsScroll.ChangeView(null, 0, null, disableAnimation: true);
        PopulateRecommendations(RecommendationRows, RecommendationsFlyout);
    }

    private void RecommendationsClosed(object sender, object args)
    {
        DispatcherQueue.TryEnqueue(() =>
        {
            if (RecommendationOptions.IsOpen) return;
            RecommendationArtwork.Opacity = 1;
            RecommendationRows.Children.Clear();
        });
    }

    private async void PopulateRecommendations(StackPanel rows, Flyout flyout)
    {
        if (busy || catalog == null) return;
        recommendationScan?.Cancel();
        using var request = new CancellationTokenSource();
        recommendationScan = request;
        void Add(PhotoRecommendation? group, bool people = false)
        {
            var button = new Button
            {
                Style = (Style)Root.Resources["LibrarySubtleButton"],
                HorizontalAlignment = HorizontalAlignment.Stretch,
                HorizontalContentAlignment = HorizontalAlignment.Stretch,
                Background = RecommendationFrontCard.Background,
                BorderBrush = RecommendationFrontCard.BorderBrush,
                BorderThickness = new Thickness(1), CornerRadius = new CornerRadius(7),
                Padding = new Thickness(8, 4, 8, 4)
            };
            var title = people ? "按人脸分组" : group?.Name ?? "全部照片";
            var line = new Grid();
            var titleBlock = new TextBlock { Text = title, TextTrimming = TextTrimming.CharacterEllipsis };
            var badge = new Border
            {
                HorizontalAlignment = HorizontalAlignment.Right, CornerRadius = new CornerRadius(9),
                Padding = new Thickness(6, 1, 6, 1),
                Background = new SolidColorBrush(Windows.UI.Color.FromArgb(32, 80, 145, 220)),
                Child = new TextBlock { Text = people ? "人物" : group?.Dimension ?? "筛选", FontSize = 11 }
            };
            var label = new TextBlock { Text = group == null ? title : $"{group.Members.Count} 张", FontSize = 12 };
            var icon = new TextBlock { Text = "✦", Foreground = RecommendationIcon.Foreground };
            line.Children.Add(new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, Children = { icon, label } });
            line.Children.Add(badge);
            var content = new StackPanel { Spacing = 2 };
            if (group != null) content.Children.Add(titleBlock);
            content.Children.Add(line);
            button.Content = content;
            AutomationProperties.SetName(button, group == null ? title : $"自动推荐 · {title} · {group.Dimension} · {group.Members.Count} 张");
            ToolTipService.SetToolTip(button, title);
            button.Click += async (_, _) =>
            {
                flyout.Hide();
                CollapseRecommendations();
                await ShowPhotos(group, startWithPeople: people);
            };
            rows.Children.Add(button);
        }
        Add(null);
        Add(null, people: true);
        void Display(List<PhotoRecommendation> groups)
        {
            while (rows.Children.Count > 3) rows.Children.RemoveAt(3);
            foreach (var group in groups) Add(group);
        }
        var status = new TextBlock { Text = "正在整理推荐…", FontSize = 12, TextWrapping = TextWrapping.Wrap };
        rows.Children.Add(status);
        if (rows == RecommendationRows)
        {
            rows.UpdateLayout();
            AnimateStack(rows.Children.Count, i => rows.Children[i] as FrameworkElement,
                RecommendationsScroll.ViewportHeight, RecommendationFrontCard.ActualWidth, fromLeft: true);
        }
        void CancelOnClose(object? sender, object args) => request.Cancel();
        flyout.Closed += CancelOnClose;
        try
        {
            var managed = albumMembers.Values.SelectMany(items => items).Select(m => m.Id).ToHashSet();
            var progress = new Progress<List<PhotoRecommendation>>(first =>
            {
                if (recommendationScan != request || request.IsCancellationRequested) return;
                status.Text = "正在识别本机标签…";
                Display(first);
            });
            var groups = await Database.Recommendations(media, managed, PhotoVision.Read, request.Token, async photos =>
            {
                var vision = new PhotoVision();
                for (int i = 0; i < photos.Count; i++)
                {
                    request.Token.ThrowIfCancellationRequested();
                    var photo = photos[i];
                    if (photo.Cache is not { Analyzed: false } cache || photo.Stamp == null) continue;
                    try
                    {
                        var (tags, _) = await vision.Analyze(photo.Media, false);
                        photos[i] = photo with { Cache = cache with { Original = cache.Original with { Tags = tags } } };
                    }
                    catch (Exception e) when (MediaFailure(e) || e is NotSupportedException)
                    {
                        // Keep the date and location even if the decoder cannot supply pixels.
                    }
                }
            }, progress);
            if (request.IsCancellationRequested) return;
            Display(groups);
            if (groups.Count == 0) status.Text = "暂无成组照片，可点击按人脸分组。";
            else rows.Children.Remove(status);
        }
        catch (OperationCanceledException) when (request.IsCancellationRequested) { }
        catch (Exception error) when (LibraryBackupFailure(error)) { status.Text = error.Message; }
        finally
        {
            flyout.Closed -= CancelOnClose;
            if (recommendationScan == request) recommendationScan = null;
        }
    }
}
