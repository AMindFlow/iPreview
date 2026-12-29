using Microsoft.UI.Composition;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Hosting;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;

namespace IPreview;

public sealed partial class MainWindow
{
    private CancellationTokenSource? recommendationScan;
    private StackPanel? railSuggestions;
    private List<PhotoRecommendation> suggestions = [];
    private string recommendationStatus = "";
    private bool recommendationsPinned;
    private int hoverRevision;

    private void SetRecommendationVisibility(bool expanded)
    {
        var visibility = expanded ? Visibility.Visible : Visibility.Collapsed;
        if (RecommendationRows.Visibility == visibility) return;
        if (expanded && RecommendationRows.Children.Count == 0) RenderRecommendations(RecommendationRows);

        bool animate = workMotionSettings.AnimationsEnabled;
        RecommendationChevron.CenterPoint = new(7, 7, 0);
        RecommendationChevron.RotationTransition = animate ? new ScalarTransition { Duration = TimeSpan.FromMilliseconds(220) } : null;
        RecommendationChevron.Rotation = expanded ? 90 : 0;
        // Animate the surface as a unit. The scroll viewer lays out the rows just once.
        CompositionAnimationGroup? motion = null;
        if (animate)
        {
            ElementCompositionPreview.SetIsTranslationEnabled(RecommendationRows, true);
            var compositor = ElementCompositionPreview.GetElementVisual(RecommendationRows).Compositor;
            var settle = compositor.CreateCubicBezierEasingFunction(new(.20f, .68f), new(.26f, 1));
            var duration = TimeSpan.FromMilliseconds(expanded ? 240 : 150);
            motion = compositor.CreateAnimationGroup();
            var slide = compositor.CreateVector3KeyFrameAnimation();
            slide.Target = "Translation";
            slide.Duration = duration;
            slide.InsertKeyFrame(0, new(0, expanded ? -8 : 0, 0));
            slide.InsertKeyFrame(1, new(0, expanded ? 0 : -8, 0), settle);
            motion.Add(slide);
            var fade = compositor.CreateScalarKeyFrameAnimation();
            fade.Target = "Opacity";
            fade.Duration = duration;
            fade.InsertKeyFrame(0, expanded ? 0 : 1);
            fade.InsertKeyFrame(1, expanded ? 1 : 0, settle);
            motion.Add(fade);
        }
        if (expanded) ElementCompositionPreview.SetImplicitShowAnimation(RecommendationRows, motion);
        else ElementCompositionPreview.SetImplicitHideAnimation(RecommendationRows, motion);
        RecommendationRows.Visibility = visibility;
    }

    private void CollapseRecommendations()
    {
        recommendationsPinned = false;
        SetRecommendationVisibility(false);
    }

    private void PeekRecommendations(object sender, PointerRoutedEventArgs args)
    {
        hoverRevision++;
        if (!busy && args.Pointer.PointerDeviceType == Microsoft.UI.Input.PointerDeviceType.Mouse)
            SetRecommendationVisibility(true);
    }

    private async void LeaveRecommendations(object sender, PointerRoutedEventArgs args)
    {
        int revision = ++hoverRevision;
        await Task.Delay(180);
        if (revision == hoverRevision && !recommendationsPinned) CollapseRecommendations();
    }

    private void OpenRecommendations(object sender, RoutedEventArgs args)
    {
        if (busy) return;
        if (recommendationsPinned) CollapseRecommendations();
        else
        {
            recommendationsPinned = true;
            SetRecommendationVisibility(true);
        }
    }

    private void UpdateRecommendationRows()
    {
        if (RecommendationRows.Visibility == Visibility.Visible) RenderRecommendations(RecommendationRows);
        else RecommendationRows.Children.Clear();
        if (railSuggestions != null && SidebarRailAlbumsMenu.IsOpen)
            RenderRecommendations(railSuggestions, SidebarRailAlbumsMenu);
    }

    private async void RefreshRecommendations()
    {
        recommendationScan?.Cancel();
        if (busy || catalog == null) return;
        using var request = new CancellationTokenSource();
        recommendationScan = request;
        suggestions = [];
        recommendationStatus = "正在本机分析…";
        UpdateRecommendationRows();
        try
        {
            await Task.Delay(200, request.Token);
            var managed = albumMembers.Values.SelectMany(items => items).Select(m => m.Id).ToHashSet();
            var vision = new PhotoVision();
            var groups = await Database.Recommendations(media, managed, PhotoVision.Read, request.Token,
                vision.Analyze, partial =>
                {
                    if (request.IsCancellationRequested) return;
                    suggestions = partial;
                    UpdateRecommendationRows();
                }, Windows.Media.FaceAnalysis.FaceDetector.IsSupported);
            if (request.IsCancellationRequested) return;
            suggestions = groups;
            recommendationStatus = suggestions.Count == 0 ? "暂无推荐合集" : "";
            UpdateRecommendationRows();
        }
        catch (OperationCanceledException) when (request.IsCancellationRequested) { }
        catch (Exception error) when (LibraryBackupFailure(error) || error is NotSupportedException)
        {
            if (request.IsCancellationRequested) return;
            recommendationStatus = error.Message;
            UpdateRecommendationRows();
        }
        finally
        {
            if (recommendationScan == request) recommendationScan = null;
        }
    }

    private Button RecommendationButton(string title, RoutedEventHandler click)
    {
        var button = new Button
        {
            Style = (Style)Root.Resources["LibrarySubtleButton"],
            HorizontalAlignment = HorizontalAlignment.Stretch,
            HorizontalContentAlignment = HorizontalAlignment.Stretch,
            Padding = new Thickness(15, 5, 6, 5),
            Content = title
        };
        AutomationProperties.SetName(button, title);
        button.Click += click;
        return button;
    }

    private void RenderRecommendations(StackPanel rows, Flyout? flyout = null)
    {
        // A progress update can add people ahead of the focused result. Match by identity, not row index.
        string? focusedKey = null;
        if (rows.XamlRoot is { } root &&
            FocusManager.GetFocusedElement(root) is Button { FocusState: FocusState.Keyboard, Tag: ValueTuple<StackPanel, string> tag }
            && tag.Item1 == rows)
            focusedKey = tag.Item2;
        Button? nextFocus = null;
        rows.Children.Clear();
        void Close()
        {
            flyout?.Hide();
            CollapseRecommendations();
        }
        foreach (var group in suggestions)
        {
            var line = new Grid { ColumnSpacing = 5 };
            foreach (var width in new[] { GridLength.Auto, new GridLength(1, GridUnitType.Star), GridLength.Auto })
                line.ColumnDefinitions.Add(new ColumnDefinition { Width = width });
            line.Children.Add(new TextBlock { Text = "✦", Foreground = RecommendationIcon.Foreground });
            var title = new TextBlock { Text = group.Name, TextTrimming = TextTrimming.CharacterEllipsis, Opacity = .82 };
            Grid.SetColumn(title, 1);
            line.Children.Add(title);
            var badge = new Border
            {
                CornerRadius = new CornerRadius(9), Padding = new Thickness(5, 1, 5, 1),
                Background = new SolidColorBrush(Windows.UI.Color.FromArgb(28, 80, 145, 220)),
                Child = new TextBlock { Text = $"{group.Members.Count} · {group.Dimension}", FontSize = 11 }
            };
            line.ColumnDefinitions[2].MinWidth = 52;
            badge.HorizontalAlignment = HorizontalAlignment.Right;
            Grid.SetColumn(badge, 2);
            line.Children.Add(badge);
            var button = RecommendationButton($"{group.Name} · {group.Members.Count} 张 · {group.Dimension}", async (_, _) =>
            {
                Close();
                await ShowPhotos(group);
            });
            button.Tag = (rows, group.Id);
            if (group.Id == focusedKey) nextFocus = button;
            button.Content = line;
            ToolTipService.SetToolTip(button, group.Name);
            var row = new Grid();
            row.Children.Add(button);
            void Hide()
            {
                if (busy) return;
                try
                {
                    Database.HideRecommendation(group);
                    RefreshRecommendations();
                }
                catch (Exception error) when (LibraryBackupFailure(error)) { ShowNotice("隐藏推荐", error.Message); }
            }
            async Task Merge()
            {
                Close();
                await MergeRecommendation(group);
            }
            var actions = new StackPanel
            {
                Orientation = Orientation.Horizontal, Spacing = 2, HorizontalAlignment = HorizontalAlignment.Right,
                Margin = new Thickness(0, 0, 6, 0), Opacity = 0, IsHitTestVisible = false, Translation = new(18, 0, 0)
            };
            void ActionButton(string label, UIElement icon, RoutedEventHandler click)
            {
                var action = RecommendationButton(label, click);
                action.Content = icon;
                action.Tag = button.Tag;
                action.MinWidth = action.MinHeight = 0;
                action.Width = 25;
                action.Height = 28;
                action.Padding = new Thickness(0);
                action.HorizontalContentAlignment = HorizontalAlignment.Center;
                action.IsTabStop = false;
                ToolTipService.SetToolTip(action, label);
                actions.Children.Add(action);
            }
            if (albums.Count > 0)
                ActionButton("并入已有合集…", new FontIcon { Glyph = "\uE8B5", FontSize = 13 }, async (_, _) => await Merge());
            ActionButton("隐藏这条推荐，可在设置中恢复", new Border
            {
                Width = 15, Height = 15, CornerRadius = new CornerRadius(8),
                Background = new SolidColorBrush(Windows.UI.Color.FromArgb(255, 213, 46, 51)),
                Child = new FontIcon { Glyph = "\uE711", FontSize = 9, Foreground = new SolidColorBrush(Microsoft.UI.Colors.White) }
            }, (_, _) => Hide());
            AutomationProperties.SetAccessibilityView(actions, AccessibilityView.Raw);
            row.Children.Add(actions);
            void Actions(bool show)
            {
                bool animate = workMotionSettings.AnimationsEnabled;
                badge.OpacityTransition = animate ? new ScalarTransition { Duration = TimeSpan.FromMilliseconds(110) } : null;
                actions.OpacityTransition = animate ? new ScalarTransition { Duration = TimeSpan.FromMilliseconds(150) } : null;
                actions.TranslationTransition = animate ? new Vector3Transition { Duration = TimeSpan.FromMilliseconds(180) } : null;
                badge.Opacity = show ? 0 : 1;
                actions.IsHitTestVisible = show;
                actions.Opacity = show ? 1 : 0;
                actions.Translation = new(show ? 0 : 18, 0, 0);
                AutomationProperties.SetAccessibilityView(actions, show ? AccessibilityView.Control : AccessibilityView.Raw);
            }
            row.PointerEntered += (_, _) => Actions(true);
            row.PointerExited += (_, _) => Actions(false);
            var menu = new MenuFlyout();
            if (albums.Count > 0)
            {
                var item = new MenuFlyoutItem { Text = "并入已有合集…" };
                item.Click += async (_, _) => await Merge();
                menu.Items.Add(item);
            }
            var remove = new MenuFlyoutItem { Text = "隐藏这条推荐" };
            remove.Click += (_, _) => Hide();
            menu.Items.Add(remove);
            button.ContextFlyout = menu;
            rows.Children.Add(row);
        }
        if (recommendationStatus.Length > 0)
            rows.Children.Add(new TextBlock { Text = recommendationStatus, Margin = new Thickness(15, 3, 5, 3),
                FontSize = 12, Opacity = .7, TextWrapping = TextWrapping.Wrap });
        var all = RecommendationButton(flyout == null ? "全部照片" : "推荐合集 · 全部照片", async (_, _) =>
        {
            Close();
            await ShowPhotos(null);
        });
        all.Tag = (rows, "all");
        rows.Children.Add(all);
        if (focusedKey != null) (nextFocus ?? all).Focus(FocusState.Keyboard);
    }

    private async Task MergeRecommendation(PhotoRecommendation group)
    {
        if (busy || catalog == null) return;
        var picker = new ComboBox { Header = "目标合集", ItemsSource = albums, DisplayMemberPath = nameof(Album.Name),
            PlaceholderText = "选择合集…", HorizontalAlignment = HorizontalAlignment.Stretch };
        var dialog = new ContentDialog
        {
            XamlRoot = Root.XamlRoot, RequestedTheme = Root.RequestedTheme, Title = "并入已有合集",
            Content = new StackPanel { Spacing = 12, Children = {
                new TextBlock { Text = $"将「{group.Name}」的 {group.Members.Count} 张照片加入所选合集，已有成员不会重复添加。",
                    TextWrapping = TextWrapping.Wrap }, picker } },
            PrimaryButtonText = "并入", CloseButtonText = "取消", IsPrimaryButtonEnabled = false
        };
        picker.SelectionChanged += (_, _) => dialog.IsPrimaryButtonEnabled = picker.SelectedItem is Album;
        SetBusy(true);
        try
        {
            if (await dialog.ShowWithShortcutTipsAsync() != ContentDialogResult.Primary || picker.SelectedItem is not Album album) return;
            Database.AppendToAlbum(album.Id, media.Where(m => group.Members.Contains(m.Id)).Select(m => m.Id).ToList());
            Reload(destination: new Navigation(album.Name, Album: album.Id));
        }
        catch (Exception error) when (LibraryBackupFailure(error)) { ShowNotice("并入已有合集", error.Message); }
        finally { SetBusy(false); }
    }

    private FrameworkElement HiddenRecommendationSettings(Catalog db)
    {
        var panel = new StackPanel { Spacing = 6 };
        panel.Children.Add(new TextBlock { Text = "已隐藏的推荐合集", FontWeight = Microsoft.UI.Text.FontWeights.SemiBold });
        var empty = new TextBlock { Text = "暂无隐藏的推荐", Opacity = .7 };
        panel.Children.Add(empty);
        foreach (var group in db.HiddenRecommendations())
        {
            empty.Visibility = Visibility.Collapsed;
            var row = new Grid();
            row.Children.Add(new TextBlock { Text = $"{group.Name} · {group.Dimension} · {group.Count} 张",
                VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 0, 75, 0),
                TextTrimming = TextTrimming.CharacterEllipsis });
            var restore = new Button { Content = "恢复", HorizontalAlignment = HorizontalAlignment.Right };
            restore.Click += (_, _) =>
            {
                try
                {
                    db.RestoreRecommendation(group.Key);
                    panel.Children.Remove(row);
                    if (panel.Children.Count == 2) empty.Visibility = Visibility.Visible;
                    RefreshRecommendations();
                }
                catch (Exception error) when (LibraryBackupFailure(error)) { ShowNotice("恢复推荐", error.Message); }
            };
            row.Children.Add(restore);
            panel.Children.Add(row);
        }
        return panel;
    }
}
