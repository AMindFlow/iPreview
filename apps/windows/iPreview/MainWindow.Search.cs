using System.Numerics;
using Microsoft.UI.Input;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Hosting;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Data;
using Windows.System;
using Windows.UI.Core;
using Windows.UI.ViewManagement;

namespace IPreview;

public sealed partial class MainWindow
{
    private bool searchOpen;
    private bool searchAllSources;
    private bool searchExact;
    private bool updatingSearchInput;
    private int searchRevision;
    private GlobalSearchScope searchResultKind;
    private List<GlobalSearchHit> searchHits = [];
    private List<SourceAlbumTag> searchTagSuggestions = [];
    private readonly List<long> searchTagIds = [];
    private bool suggestingTags;
    private HoverFlyout? searchTagOptions;
    private HoverFlyout SearchTagOptions => searchTagOptions ??= new(SearchTagStack, SearchTagsFlyout);

    private sealed class SearchResultGroup(SearchResultCategory category, IEnumerable<GlobalSearchHit> hits)
        : List<GlobalSearchHit>(hits)
    {
        public string Key { get; } = category switch
        {
            SearchResultCategory.Creator => "创作者",
            SearchResultCategory.Album => "专辑",
            SearchResultCategory.Directory => "目录",
            _ => "文件"
        };
    }
    private Control? searchReturnFocus;
    private TextBox? composingInput;

    private bool IsComposingText => composingInput is { FocusState: not FocusState.Unfocused };

    private IEnumerable<Media> ScopeMedia()
    {
        var location = current;
        if (location.Album is long album)
            return albumMembers.GetValueOrDefault(album) ?? [];
        return media.Where(item => item.Present
            && (location.Source is null || item.Source.Id == location.Source)
            && (location.Folder is null || item.RelativePath.StartsWith(location.Folder, StringComparison.Ordinal)));
    }

    private void GoToLibrary(object sender, RoutedEventArgs args)
    {
        if (current == Library) FocusSelectedMedia();
        else NavigateFromContent(Library);
    }

    private void FindInLibrary(KeyRoutedEventArgs args)
    {
        var action = Resolve(args, ShortcutScene.Library);
        if (action is not (Shortcut.Find or Shortcut.FindAll) || catalog is null || busy || titleEdit is not null ||
            SelectingAlbumMembers || IsComposingText)
            return;

        args.Handled = true;
        if (!args.KeyStatus.WasKeyDown)
            OpenSearch(allSources: action == Shortcut.FindAll);
    }

    private static bool KeyIsDown(VirtualKey key) =>
        (InputKeyboardSource.GetKeyStateForCurrentThread(key) & CoreVirtualKeyStates.Down) != 0;

    private void TextCompositionStarted(TextBox sender, TextCompositionStartedEventArgs args) => composingInput = sender;

    private void TextCompositionEnded(TextBox sender, TextCompositionEndedEventArgs args)
    {
        if (ReferenceEquals(sender, composingInput))
            composingInput = null;
        if (ReferenceEquals(sender, SearchInput) && searchOpen)
            DispatcherQueue.TryEnqueue(CommitSearchInput);
    }

    private void ShowGlobalSearch(object sender, RoutedEventArgs args) => OpenSearch(allSources: true);

    private async void OpenSearch(bool allSources)
    {
        if (catalog is null || busy || titleEdit is not null || SelectingAlbumMembers)
            return;
        if (!searchOpen)
        {
            searchReturnFocus = FocusManager.GetFocusedElement(Root.XamlRoot) as Control;
            searchResultKind = GlobalSearchScope.All;
            SearchFiles.IsChecked = SearchDirectories.IsChecked = false;
            SearchInput.Text = "";
            searchExact = false;
            searchTagIds.Clear();
            UpdateSearchTagStack();
            UpdateSearchExactIndicator();
            searchOpen = true;
            SearchOverlay.Visibility = Visibility.Visible;
            LibraryView.IsHitTestVisible = false;
        }

        var refresh = ChangeSearchDomain(allSources);
        if (!SearchInput.Focus(FocusState.Programmatic))
        {
            DispatcherQueue.TryEnqueue(() =>
            {
                if (SearchOverlay.Visibility == Visibility.Visible)
                    SearchInput.Focus(FocusState.Programmatic);
            });
        }
        await refresh;
    }

    private Task ChangeSearchDomain(bool allSources)
    {
        searchAllSources = allSources;
        var label = allSources ? "搜索所有媒体源" : "搜索当前范围";
        SearchInput.PlaceholderText = label;
        AutomationProperties.SetName(SearchInput, label);
        SearchDomain.Content = $"{shortcuts[Shortcut.Domain]} {(allSources ? "全局" : "当前范围")}";
        ToolTipService.SetToolTip(SearchDomain, $"{(allSources ? "切换到当前范围" : "切换到全局")}（{shortcuts[Shortcut.Domain]}）");
        return RefreshSearch();
    }

    private async void SwitchSearchDomainClick(object sender, RoutedEventArgs args)
    {
        if (searchOpen)
            await SwitchSearchDomain();
    }

    private Task SwitchSearchDomain()
    {
        SearchInput.Focus(FocusState.Programmatic);
        return ChangeSearchDomain(!searchAllSources);
    }

    private void CloseSearchButton(object sender, RoutedEventArgs args) => CloseSearch();
    private void DismissSearchFromBackdrop(object sender, TappedRoutedEventArgs args) => CloseSearch();

    private void CloseSearch(bool restoreFocus = true)
    {
        searchOpen = false;
        searchRevision++;
        HideSearchTags();
        SearchOverlay.Visibility = Visibility.Collapsed;
        LibraryView.IsHitTestVisible = true;
        SetSearchHits([]);
        SetTagSuggestions(null);
        SearchStatus.Visibility = Visibility.Collapsed;
        var previousFocus = searchReturnFocus;
        searchReturnFocus = null;
        if (!restoreFocus)
            return;
        if (previousFocus is { IsEnabled: true, IsLoaded: true, Visibility: Visibility.Visible } &&
            previousFocus.Focus(FocusState.Programmatic))
            return;

        if (browsingFolders)
            FocusSourceFolder();
        else if (Selection is not null)
            FocusSelectedMedia();
        else
            LibraryHomeButton.Focus(FocusState.Programmatic);
    }

    private void SearchEdited(object sender, TextChangedEventArgs args)
    {
        if (!updatingSearchInput)
            CommitSearchInput();
    }

    private async void CommitSearchInput()
    {
        if (!searchOpen || IsComposingText)
            return;

        var input = SearchInput.Text;
        var parsed = GlobalSearchTerm.Parse(input);
        if (!searchExact && parsed.Exact)
        {
            searchExact = true;
            updatingSearchInput = true;
            var prefixLength = input.TrimEnd().Length - parsed.Text.Length;
            var caret = Math.Clamp(SearchInput.SelectionStart - prefixLength, 0, parsed.Text.Length);
            SearchInput.Text = parsed.Text;
            SearchInput.SelectionStart = caret;
            updatingSearchInput = false;
            UpdateSearchExactIndicator();
        }
        await RefreshSearch();
    }

    private void UpdateSearchExactIndicator()
    {
        SearchExactBadge.Visibility = searchExact ? Visibility.Visible : Visibility.Collapsed;
        UpdateSearchKeyHelp();
    }

    private void UpdateSearchKeyHelp()
    {
        if (SearchTagsFlyout.IsOpen)
        {
            SearchKeyHelp.Text = $"{shortcuts[Shortcut.CloseSearch]} 收起已选标签";
            return;
        }
        if (suggestingTags)
        {
            SearchKeyHelp.Text = $"{shortcuts[Shortcut.PreviousResult]} / {shortcuts[Shortcut.NextResult]} 选标签 · {shortcuts[Shortcut.Visit]} 应用 · {shortcuts[Shortcut.CloseSearch]} 退出标签联想";
            return;
        }

        var exit = $"{shortcuts[Shortcut.CloseSearch]} {(searchExact ? "退出精确匹配" : "关闭")}";
        SearchKeyHelp.Text = $"{shortcuts[Shortcut.PreviousResult]} / {shortcuts[Shortcut.NextResult]} 选结果 · {shortcuts[Shortcut.Visit]} 前往 · 结果区 {shortcuts[Shortcut.PreviewResult]} 预览所选文件 · {exit}";
    }

    private async Task RefreshSearch()
    {
        var generation = ++searchRevision;
        var input = SearchInput.Text;
        var query = new GlobalSearchTerm(input.Trim(), searchExact);
        SetSearchHits([]);
        if (SearchTagTrigger(input) is int marker)
        {
            SetTagSuggestions(SourceAlbumTag.Suggestions(input[(marker + 1)..], sourceAlbumIndex.Tags));
            SearchStatus.Visibility = searchTagSuggestions.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
            SearchStatus.Text = "没有匹配标签";
            return;
        }
        SetTagSuggestions(null);
        var taggedAlbums = searchTagIds.Count == 0 ? null
            : sourceAlbumIndex.AlbumsMatchingAnyTagIds(searchTagIds.ToHashSet());
        var hasQuery = query.Text.Length > 0 || taggedAlbums is not null;
        SearchStatus.Visibility = hasQuery ? Visibility.Visible : Visibility.Collapsed;
        if (!hasQuery)
            return;

        SearchStatus.Text = "正在搜索…";
        await Task.Delay(100);
        if (generation != searchRevision)
            return;

        var kind = searchResultKind;
        IEnumerable<Source> searchSources = sources.Values;
        IEnumerable<Media> searchMedia = media;
        string? folderRoot = null;
        if (!searchAllSources)
        {
            searchMedia = ScopeMedia();
            if (current.Album is not null)
            {
                if (kind == GlobalSearchScope.Directories)
                {
                    SearchStatus.Text = "没有匹配结果";
                    return;
                }
                kind = GlobalSearchScope.Files;
            }
            else if (current.Source is long source)
            {
                searchSources = [sources[source]];
                folderRoot = current.Folder;
            }
        }
        try
        {
            var hits = await Task.Run(() => MediaSearch.Find(searchSources, searchMedia, query, kind, folderRoot, taggedAlbums));
            if (generation != searchRevision)
                return;
            SetSearchHits(hits);
            SearchStatus.Visibility = hits.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
            SearchStatus.Text = "没有匹配结果";
        }
        catch (Exception error) when (error is InvalidOperationException or EntryPointNotFoundException or DllNotFoundException)
        {
            if (generation == searchRevision)
                SearchStatus.Text = error.Message;
        }
    }

    private void SetSearchHits(List<GlobalSearchHit> hits)
    {
        var groups = hits.GroupBy(hit => hit.Category).OrderBy(group => group.Key)
            .Select(group => new SearchResultGroup(group.Key, group)).ToList();
        searchHits = groups.SelectMany(group => group).ToList();
        SearchResults.ItemsSource = groups.Count == 0 ? null
            : new CollectionViewSource { Source = groups, IsSourceGrouped = true }.View;
        SearchResults.SelectedItem = searchHits.FirstOrDefault();
        SearchResults.Visibility = searchHits.Count == 0 ? Visibility.Collapsed : Visibility.Visible;
        UpdateSearchMatchesHeight();
    }

    private void SetTagSuggestions(List<SourceAlbumTag>? suggestions)
    {
        suggestingTags = suggestions is not null;
        UpdateSearchKeyHelp();
        searchTagSuggestions = suggestions ?? [];
        SearchTagSuggestions.ItemsSource = searchTagSuggestions;
        SearchTagSuggestions.SelectedIndex = -1;
        SearchTagSuggestions.Visibility = searchTagSuggestions.Count == 0 ? Visibility.Collapsed : Visibility.Visible;
        UpdateSearchMatchesHeight();
    }

    private void UpdateSearchMatchesHeight()
    {
        SearchMatchesRow.Height = searchHits.Count > 0 || searchTagSuggestions.Count > 0
            ? new GridLength(2, GridUnitType.Star)
            : GridLength.Auto;
    }

    private async void ChooseTagSuggestion(object sender, ItemClickEventArgs args)
    {
        if (args.ClickedItem is SourceAlbumTag tag)
            await ApplySearchTag(tag);
    }

    private static int? SearchTagTrigger(string input)
    {
        for (var index = input.Length - 1; index >= 0; index--)
        {
            if ((input[index] is '#' or '＃') && (index == 0 || char.IsWhiteSpace(input[index - 1])))
                return index;
        }
        return null;
    }

    private bool RemoveSearchTagTrigger()
    {
        if (SearchTagTrigger(SearchInput.Text) is not int marker)
            return false;
        updatingSearchInput = true;
        SearchInput.Text = SearchInput.Text[..marker];
        SearchInput.SelectionStart = marker;
        updatingSearchInput = false;
        return true;
    }

    private void UpdateSearchTagStack()
    {
        var tagsById = sourceAlbumIndex.Tags.ToDictionary(tag => tag.Id);
        searchTagIds.RemoveAll(id => !tagsById.ContainsKey(id));
        var tags = searchTagIds.Select(id => tagsById[id]).ToArray();
        SearchActiveTags.ItemsSource = tags.Reverse().ToArray();
        SearchTagStack.Visibility = tags.Length == 0 ? Visibility.Collapsed : Visibility.Visible;
        var depth = Math.Clamp(tags.Length - 1, 0, 2);
        SearchTagRearCard.Visibility = depth == 2 ? Visibility.Visible : Visibility.Collapsed;
        SearchTagMiddleCard.Visibility = depth >= 1 ? Visibility.Visible : Visibility.Collapsed;
        SearchTagMiddleCard.Margin = depth == 2 ? new(5, 4, 5, 4) : new(5, 4, 0, 0);
        SearchTagFrontCard.Margin = new(0, 0, depth * 5, depth * 4);
        SearchTagName.Text = tags.LastOrDefault()?.Name ?? "";
        AutomationProperties.SetName(SearchTagStack, "标签筛选 " + string.Join("、", tags.Select(tag => tag.Name)));
    }

    private void RefreshSearchTagsFromCatalog()
    {
        if (!searchOpen)
            return;
        UpdateSearchTagStack();
        if (SearchOverlay.Visibility == Visibility.Visible)
            _ = RefreshSearch();
    }

    private void PeekSearchTags(object sender, PointerRoutedEventArgs args)
    {
        if (searchTagIds.Count > 0)
            SearchTagOptions.Peek(args);
    }

    private void OpenSearchTags(object sender, RoutedEventArgs args) => SearchTagOptions.Open();

    private void HideSearchTags() => SearchTagOptions.Hide();

    private void SearchTagsOpened(object sender, object args)
    {
        UpdateSearchKeyHelp();
        var continuing = SearchTagArtwork.Opacity == 0;
        SearchTagArtwork.Opacity = 0;
        if (continuing)
            return;

        SearchTagsScroll.ChangeView(null, 0, null, disableAnimation: true);
        SearchActiveTags.UpdateLayout();
        AnimateStack(SearchActiveTags.Items.Count, i => SearchActiveTags.ContainerFromIndex(i) as FrameworkElement,
            SearchTagsScroll.ViewportHeight, SearchTagFrontCard.ActualWidth, fromLeft: false);
    }

    private static void AnimateStack(int count, Func<int, FrameworkElement?> container, double viewportHeight,
        double cardWidth, bool fromLeft)
    {
        if (!new UISettings().AnimationsEnabled)
            return;

        if (container(0) is not FrameworkElement firstRow)
            return;

        var compositor = ElementCompositionPreview.GetElementVisual(firstRow).Compositor;
        var settle = compositor.CreateCubicBezierEasingFunction(new(.20f, .67f), new(.27f, 1));
        var stackDepth = Math.Min(count - 1, 2);
        for (var index = 0; index < count; index++)
        {
            if (container(index) is not FrameworkElement row ||
                row.ActualOffset.Y >= viewportHeight)
                break;

            var depth = Math.Min(index, stackDepth);
            var width = (float)row.ActualWidth;
            row.CenterPoint = new(fromLeft ? 0 : width, 0, 0);
            Canvas.SetZIndex(row, count - index);
            var startScale = Math.Clamp((float)cardWidth / Math.Max(width, 1), .35f, 1);
            var duration = TimeSpan.FromMilliseconds(190);
            var slide = compositor.CreateVector3KeyFrameAnimation();
            slide.Target = "Translation";
            slide.Duration = duration;
            slide.InsertKeyFrame(0, new((fromLeft ? depth : depth - stackDepth) * 5, firstRow.ActualOffset.Y + depth * 4 - row.ActualOffset.Y, 0));
            slide.InsertKeyFrame(1, Vector3.Zero, settle);
            row.StartAnimation(slide);

            var stretch = compositor.CreateVector3KeyFrameAnimation();
            stretch.Target = "Scale";
            stretch.Duration = duration;
            stretch.InsertKeyFrame(0, new(startScale, 1, 1));
            stretch.InsertKeyFrame(1, Vector3.One, settle);
            row.StartAnimation(stretch);
        }
    }

    private void SearchTagsClosed(object sender, object args)
    {
        // A transient flyout closes and immediately reopens when the anchor is clicked.
        DispatcherQueue.TryEnqueue(() =>
        {
            if (!SearchTagOptions.IsOpen)
                SearchTagArtwork.Opacity = 1;
            UpdateSearchKeyHelp();
        });
    }

    private void SearchTagsKeyDown(object sender, KeyRoutedEventArgs args)
    {
        if (Resolve(args, ShortcutScene.Search) != Shortcut.CloseSearch)
            return;
        args.Handled = true;
        if (!args.KeyStatus.WasKeyDown)
            DismissSearchTagsToInput();
    }

    private void DismissSearchTagsToInput()
    {
        HideSearchTags();
        SearchInput.Focus(FocusState.Programmatic);
    }

    private async void RemoveSearchTag(object sender, RoutedEventArgs args)
    {
        if (sender is not FrameworkElement { DataContext: SourceAlbumTag tag })
            return;
        searchTagIds.Remove(tag.Id);
        DismissSearchTagsToInput();
        UpdateSearchTagStack();
        await RefreshSearch();
    }

    private Task ApplySearchTag(SourceAlbumTag tag)
    {
        RemoveSearchTagTrigger();
        if (!searchTagIds.Contains(tag.Id))
            searchTagIds.Add(tag.Id);
        UpdateSearchTagStack();
        SearchInput.Focus(FocusState.Programmatic);
        return RefreshSearch();
    }

    private async void ResultKindClicked(object sender, RoutedEventArgs args) =>
        await ChangeResultKind(ReferenceEquals(sender, SearchFiles) ? GlobalSearchScope.Files : GlobalSearchScope.Directories);

    private Task ChangeResultKind(GlobalSearchScope kind)
    {
        searchResultKind = searchResultKind == kind ? GlobalSearchScope.All : kind;
        SearchFiles.IsChecked = searchResultKind == GlobalSearchScope.Files;
        SearchDirectories.IsChecked = searchResultKind == GlobalSearchScope.Directories;
        SearchInput.Focus(FocusState.Programmatic);
        return RefreshSearch();
    }

    private async void SearchKeyDown(object sender, KeyRoutedEventArgs args)
    {
        var editingQuery = SearchInput.FocusState != FocusState.Unfocused;
        if (editingQuery && IsComposingText)
            return;
        var action = Resolve(args, ShortcutScene.Search);
        if (action is Shortcut.Domain or Shortcut.Files or Shortcut.Directories)
        {
            args.Handled = true;
            if (args.KeyStatus.WasKeyDown) return;
            if (action == Shortcut.Domain)
                await SwitchSearchDomain();
            else
                await ChangeResultKind(action == Shortcut.Files ? GlobalSearchScope.Files : GlobalSearchScope.Directories);
            return;
        }
        if (action is Shortcut.Find or Shortcut.FindAll)
        {
            args.Handled = true;
            if (!args.KeyStatus.WasKeyDown)
                OpenSearch(allSources: action == Shortcut.FindAll);
            return;
        }
        var focused = FocusManager.GetFocusedElement(Root.XamlRoot);
        var focusedResult = focused is ListViewItem row ? SearchResults.ItemFromContainer(row) as GlobalSearchHit : null;
        var resultFocused = focusedResult is not null;
        if (action == Shortcut.None && resultFocused && Chord(args) is "↑" or "↓" or "Space" or "Enter")
        {
            // Do not let ListView activate or navigate the result using a replaced default key.
            args.Handled = true;
            return;
        }
        switch (action)
        {
            case Shortcut.PreviousResult when editingQuery || resultFocused:
            case Shortcut.NextResult when editingQuery || resultFocused:
                if (suggestingTags)
                {
                    if (searchTagSuggestions.Count == 0)
                        return;
                    args.Handled = true;
                    int delta = action == Shortcut.PreviousResult ? -1 : 1;
                    var currentSuggestion = SearchTagSuggestions.SelectedIndex;
                    var next = currentSuggestion < 0 && delta < 0 ? searchTagSuggestions.Count - 1
                        : Math.Clamp(currentSuggestion + delta, 0, searchTagSuggestions.Count - 1);
                    SearchTagSuggestions.SelectedIndex = next;
                    SearchTagSuggestions.ScrollIntoView(searchTagSuggestions[next]);
                    return;
                }
                if (searchHits.Count == 0)
                    return;
                args.Handled = true;
                var direction = action == Shortcut.PreviousResult ? -1 : 1;
                var index = editingQuery
                    ? direction < 0 ? searchHits.Count - 1 : 0
                    : Math.Clamp(searchHits.IndexOf(focusedResult!) + direction, 0, searchHits.Count - 1);
                FocusSearchResult(searchHits[index]);
                break;
            case Shortcut.Visit when editingQuery || resultFocused:
                if (suggestingTags)
                {
                    args.Handled = true;
                    if (!args.KeyStatus.WasKeyDown && searchTagSuggestions.Count > 0)
                        await ApplySearchTag(searchTagSuggestions[Math.Max(0, SearchTagSuggestions.SelectedIndex)]);
                    return;
                }
                if (SearchResults.SelectedItem is not GlobalSearchHit result)
                    return;
                args.Handled = true;
                if (!args.KeyStatus.WasKeyDown)
                    OpenSearchResult(result);
                break;
            case Shortcut.PreviewResult when resultFocused:
                if (SearchResults.SelectedItem is not GlobalSearchHit { Media: { } item })
                    return;
                args.Handled = true;
                if (!args.KeyStatus.WasKeyDown)
                    OpenSearchPreview(item);
                break;
            case Shortcut.CloseSearch:
                args.Handled = true;
                if (args.KeyStatus.WasKeyDown)
                    return;
                if (SearchTagOptions.IsOpen)
                {
                    DismissSearchTagsToInput();
                    return;
                }
                if (suggestingTags && RemoveSearchTagTrigger())
                {
                    await RefreshSearch();
                    return;
                }
                if (!searchExact)
                {
                    CloseSearch();
                    return;
                }
                searchExact = false;
                UpdateSearchExactIndicator();
                SearchInput.Focus(FocusState.Programmatic);
                await RefreshSearch();
                break;
        }
    }

    private void FocusSearchResult(GlobalSearchHit result)
    {
        SearchResults.SelectedItem = result;
        FocusBrowserItem(SearchResults, result, FocusState.Keyboard);
    }

    private void OpenSearchResult(GlobalSearchHit result)
    {
        var target = current;
        if (searchAllSources || current.Album is null)
        {
            var folder = result.Media?.WorkAlbumPath is { } work ? (work.Length == 0 ? null : work + "/") : result.Folder;
            var label = folder is null ? result.Source.Name : SourceRename.SplitPath(folder.TrimEnd('/')).Leaf;
            target = new Navigation(label, Source: result.Source.Id, Folder: folder);
        }
        CloseSearch(restoreFocus: false);
        NavigateTo(target, result.Media?.Id);
        if (browsingFolders)
            FocusSourceFolder();
        else
            FocusSelectedMedia();
    }

    private void OpenSearchPreview(Media item)
    {
        var files = searchHits.Select(hit => hit.Media).OfType<Media>();
        var results = files.Select((media, index) => new Tile(media, index)).ToList();
        var selected = results.FindIndex(tile => tile.Media.Id == item.Id);
        HideSearchTags();
        SearchOverlay.Visibility = Visibility.Collapsed;
        OpenPreview(results, selected, new(BrowseMode.List, 1));
    }

    private bool RestoreSearchAfterPreview(long? selectedId)
    {
        if (!searchOpen)
            return false;
        SearchOverlay.Visibility = Visibility.Visible;
        if (searchHits.Find(hit => hit.Media?.Id == selectedId && hit.Media is not null) is { } result)
            FocusSearchResult(result);
        else
            SearchInput.Focus(FocusState.Programmatic);
        return true;
    }
}
