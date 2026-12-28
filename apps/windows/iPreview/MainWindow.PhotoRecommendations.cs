using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;

namespace IPreview;

public sealed partial class MainWindow
{
    private CancellationTokenSource? recommendationScan;
    private bool recommendationsPinned;

    private void CollapseRecommendations()
    {
        recommendationScan?.Cancel();
        recommendationsPinned = false;
        RecommendationRows.Visibility = Visibility.Collapsed;
        RecommendationRows.Children.Clear();
    }

    private void HoverRecommendations(object sender, Microsoft.UI.Xaml.Input.PointerRoutedEventArgs args)
    {
        if (!busy && RecommendationRows.Visibility != Visibility.Visible) ExpandRecommendations();
    }

    private void LeaveRecommendations(object sender, Microsoft.UI.Xaml.Input.PointerRoutedEventArgs args)
    {
        if (!recommendationsPinned) CollapseRecommendations();
    }

    private void ToggleRecommendations(object sender, RoutedEventArgs args)
    {
        if (busy) return;
        if (recommendationsPinned) CollapseRecommendations();
        else
        {
            recommendationsPinned = true;
            if (RecommendationRows.Visibility != Visibility.Visible) ExpandRecommendations();
        }
    }

    private void ExpandRecommendations()
    {
        RecommendationRows.Visibility = Visibility.Visible;
        PopulateRecommendations(RecommendationRows, null);
    }

    private async void PopulateRecommendations(StackPanel rows, Flyout? flyout)
    {
        if (busy || catalog == null) return;
        recommendationScan?.Cancel();
        using var request = new CancellationTokenSource();
        recommendationScan = request;
        void Add(PhotoRecommendation? group)
        {
            var button = new Button
            {
                Style = (Style)Root.Resources["LibrarySubtleButton"],
                HorizontalAlignment = HorizontalAlignment.Stretch,
                HorizontalContentAlignment = HorizontalAlignment.Stretch,
                Padding = new Thickness(8, 4, 8, 4)
            };
            var title = group?.Name ?? "全部照片";
            var line = new Grid();
            var titleBlock = new TextBlock { Text = title, TextTrimming = TextTrimming.CharacterEllipsis };
            var badge = new Border
            {
                HorizontalAlignment = HorizontalAlignment.Right, CornerRadius = new CornerRadius(9),
                Padding = new Thickness(6, 1, 6, 1),
                Background = new SolidColorBrush(Windows.UI.Color.FromArgb(32, 80, 145, 220)),
                Child = new TextBlock { Text = group?.Dimension ?? "筛选", FontSize = 11 }
            };
            var label = new TextBlock { Text = group == null ? "全部照片" : $"{group.Members.Count} 张", FontSize = 12 };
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
                flyout?.Hide();
                CollapseRecommendations();
                await ShowPhotos(group);
            };
            rows.Children.Add(button);
        }
        Add(null);
        void Display(List<PhotoRecommendation> groups)
        {
            while (rows.Children.Count > 2) rows.Children.RemoveAt(2);
            foreach (var group in groups) Add(group);
        }
        var status = new TextBlock { Text = "正在整理推荐…", FontSize = 12, TextWrapping = TextWrapping.Wrap };
        rows.Children.Add(status);
        void CancelOnClose(object? sender, object args) => request.Cancel();
        if (flyout != null) flyout.Closed += CancelOnClose;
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
            if (groups.Count == 0) status.Text = "暂无成组照片，可在全部照片中识别人物。";
            else rows.Children.Remove(status);
        }
        catch (OperationCanceledException) when (request.IsCancellationRequested) { }
        catch (Exception error) when (LibraryBackupFailure(error)) { status.Text = error.Message; }
        finally
        {
            if (flyout != null) flyout.Closed -= CancelOnClose;
            if (recommendationScan == request) recommendationScan = null;
        }
    }
}
