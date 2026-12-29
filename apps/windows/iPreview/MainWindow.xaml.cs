using System.Collections.ObjectModel;
using System.Globalization;
using System.Runtime.InteropServices;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Windows.ApplicationModel.DataTransfer;
using Windows.Media.Core;
using Windows.Media.Playback;
using Windows.Storage;
using Windows.Storage.FileProperties;
using Windows.System;

namespace IPreview;

public sealed partial class MainWindow : Window
{
    private sealed record Navigation(string Label, long? Source = null, string? Folder = null,
        long? Album = null, string Glyph = "\uE8B7", string Help = "", IReadOnlyList<Media>? Cover = null,
        string Caption = "", SidebarAlbumFavorite? Favorite = null, MusicAlbum? Music = null)
    {
        public Thickness SidebarIndent => Folder is null ? new() : new(14, 0, 0, 0);
        public Visibility FavoriteVisibility => Favorite is null ? Visibility.Collapsed : Visibility.Visible;
        public override string ToString() => Label;
    }

    private static readonly Navigation Library = new("媒体库", Glyph: "\uE8B9");
    private Catalog? catalog;
    private Navigation current = Library;
    private Dictionary<long, Source> sources = [];
    private List<Media> media = [];
    private List<Album> albums = [];
    private Dictionary<long, List<Media>> albumMembers = [];
    private long libraryDataVersion;
    private ObservableCollection<Tile> tiles = [];
    private bool busy;
    private int previewIndex = -1;
    private List<Tile> previewTiles = [];
    private BrowseLayout previewLayout;
    private int previewGeneration;
    private int previewImageGeneration;
    private bool previewVideoLocked;
    private readonly DispatcherTimer previewCopyTimer = new() { Interval = TimeSpan.FromSeconds(1.2) };
    private MediaPlayer? player;
    private MediaSource? videoSource;
    private readonly DispatcherTimer playbackClock = new() { Interval = TimeSpan.FromMilliseconds(200) };
    private readonly VideoSeek videoSeek = new();
    private bool settingPosition;
    private uint? timelinePointer;
    private double? timelineDraft;
    private long timelineInputRevision;

    public MainWindow()
    {
        InitializeComponent();
        InitializeImagePreviewControls();
        InitializePreviewNeighbors();
        Timeline.AddHandler(UIElement.PointerPressedEvent, new PointerEventHandler(TimelinePointerPressed), true);
        Timeline.AddHandler(UIElement.PointerReleasedEvent, new PointerEventHandler(TimelinePointerEnded), true);
        Timeline.AddHandler(UIElement.PointerCaptureLostEvent, new PointerEventHandler(TimelinePointerEnded), true);
        Timeline.AddHandler(UIElement.PointerCanceledEvent, new PointerEventHandler(TimelinePointerCanceled), true);
        SetBrowseMode(browseMode);
        InitializeMediaSort();
        InitializePlaybackSettings();
        DetailsList.ContainerContentChanging += MediaMetadataContainerChanging;
        Filmstrip.ContainerContentChanging += MediaMetadataContainerChanging;
        Gallery.ContainerContentChanging += MediaMetadataContainerChanging;
        PreviewWorkspace.AddHandler(UIElement.PointerPressedEvent, new PointerEventHandler(WorkPanePointerPressed), true);
        workMotionSettings.AnimationsEnabledChanged += WorkAnimationsChanged;
        InitializeSourceAlbumStars();
        SystemBackdrop = new MicaBackdrop();
        InitializeTitleBar();
        InitializeSidebar();
        RestoreTheme();
        RestoreShortcuts();
        RestoreSidebarPreference();
        AppWindow.Resize(new Windows.Graphics.SizeInt32(1180, 760));
        Root.Loaded += OpenCatalog;
        backupTimer.Tick += (_, _) => CheckAutomaticBackup();
        AppWindow.Closing += (_, args) =>
        {
            if (workspaceChangePending || photoLibraryOpen)
                args.Cancel = true;
        };
        Root.AddHandler(UIElement.PointerPressedEvent, new PointerEventHandler(DismissSourceActionsOnOutsideClick), true);
        Root.AddHandler(UIElement.PointerReleasedEvent, new PointerEventHandler(CommitTitleOnOutsideClick), true);
        playbackClock.Tick += (_, _) => UpdateTime(clockTick: true);
        musicClock.Tick += (_, _) => RenderMusic();
        imageSlideClock.Tick += (_, _) => AdvanceImageSlideshow();
        ImageSlideSeconds.ValueChanged += SetCustomImageSlideInterval;
        previewCopyTimer.Tick += (_, _) => ResetPreviewCopyFeedback();
        Closed += (_, _) =>
        {
            recommendationScan?.Cancel();
            CancelAlbumAdjustmentPointer();
            browserSort.Cancel();
            previewSort.Cancel();
            videoWorkSession?.CancelPhotoTasks();
            videoWorkSession = null;
            workTapeCoverRequest?.Cancel();
            CancelWorkOpening();
            workMotionSettings.AnimationsEnabledChanged -= WorkAnimationsChanged;
            StopWorkAura();
            CancelPreviewNeighborLoad();
            StopSidebarInteraction();
            previewCopyTimer.Stop();
            imageSlideClock.Stop();
            imageControlsClock.Stop();
            comicPageLoad?.Cancel();
            ClearComicImages();
            previewGeneration++;
            filmstripGeneration++;
            ResetMusicPreview();
            EndMusicSession();
            StopVideo();
            FinishLibraryBackup();
            StopSourceMonitoring();
            if (workspaceSession is not null)
                workspaceSession.Dispose();
            else
                catalog?.Dispose();
            isolatedWorkspaceLease?.Dispose();
        };
    }

    private Catalog Database => catalog ?? throw new InvalidOperationException("媒体库尚未打开。");
    private Tile? Selection => ActiveMediaBrowser.SelectedItem as Tile;

    private void Reload(long? selected = null, Navigation? destination = null)
    {
        CollapseRecommendations();
        BackFromVideoWork();
        var snapshot = Database.Read();
        current = destination ?? current;
        libraryDataVersion = snapshot.DataVersion;
        sources = snapshot.Sources;
        media = snapshot.Media;
        albums = snapshot.Albums;
        albumMembers = snapshot.AlbumMembers;
        sourceAlbumIndex = Database.ReadSourceAlbumIndex();
        sourceAlbumKeys = media.Where(item => item.Present).Select(SourceAlbumKey.FromMedia).ToHashSet();
        videoWorks = snapshot.VideoWorks;
        SyncSourceWatches();

        RevealSourceActions(null);
        AlbumNavigation.ItemsSource = albums.Select(album => new Navigation(album.Name, Album: album.Id,
            Glyph: "\uE7B8")).ToList();

        if (current.Source is long sourceId)
        {
            if (!sources.TryGetValue(sourceId, out var source))
                current = Library;
            else if (current.Folder is null)
                current = current with { Label = source.Name };
        }
        if (current.Album is long albumId)
            current = albums.Find(album => album.Id == albumId) is { } album
                ? new(album.Name, Album: albumId) : Library;
        UpdateNavigationSelection();
        ShowItems(selected);
        RefreshSearchTagsFromCatalog();
        RefreshMusicSessionFromCatalog();
        RefreshRecommendations();
    }

    private void UpdateNavigationSelection()
    {
        var sidebarFavorites = SourceNavigation.Items.OfType<Navigation>()
            .Select(item => item.Favorite).OfType<SidebarAlbumFavorite>()
            .ToDictionary(favorite => favorite.Key);
        var changedFavorites = sidebarFavorites.Values
            .Where(f => f.IsFavorite != sourceAlbumIndex.FavoriteAlbums.Contains(f.Key))
            .Select(f => f.Key).ToHashSet();
        var rows = SourceSidebarRows(sidebarFavorites).ToList();
        if (!SourceNavigation.Items.OfType<Navigation>().SequenceEqual(rows))
            UpdateSourceRows(rows, changedFavorites);
        var sourceRows = SourceNavigation.Items.OfType<Navigation>().Where(item => item.Source == current.Source);
        SourceNavigation.SelectedItem = sourceRows.FirstOrDefault(item => item.Folder == current.Folder)
            ?? sourceRows.FirstOrDefault();
        AlbumNavigation.SelectedItem = AlbumNavigation.Items.OfType<Navigation>()
            .FirstOrDefault(item => item.Album == current.Album);
        UpdateSidebarRailSelection();
    }

    private void UpdateSourceRows(List<Navigation> rows, HashSet<SourceAlbumKey> changedFavorites)
    {
        // Keep unaffected containers (including focused bookmarks) when an album moves or disappears.
        if (SourceNavigation.ItemsSource is not ObservableCollection<Navigation> shown)
        {
            SourceNavigation.ItemContainerTransitions = [];
            SourceNavigation.ItemsSource = new ObservableCollection<Navigation>(rows);
            return;
        }
        SourceNavigation.ItemContainerTransitions = workMotionSettings.AnimationsEnabled
            ? [new Microsoft.UI.Xaml.Media.Animation.AddDeleteThemeTransition(),
               new Microsoft.UI.Xaml.Media.Animation.RepositionThemeTransition()]
            : [];
        var desired = rows.ToHashSet();
        // Remove the moving source (including its children) or nested bookmark first.
        // Unpinning A in [A,B,C,D] then only inserts A at the end, leaving B/C/D intact.
        for (int i = shown.Count - 1; i >= 0; i--)
        {
            var row = shown[i];
            if (!desired.Contains(row) || row.Favorite is { } favorite && changedFavorites.Contains(favorite.Key)
                || row.Source is long source && changedFavorites.Contains(new(source, "")))
                shown.RemoveAt(i);
        }
        for (int i = 0; i < rows.Count; i++)
        {
            if (i < shown.Count && shown[i] == rows[i]) continue;
            // WinUI can translate Move into a reset. Insert/remove preserves the other rows.
            int old = i < shown.Count ? shown.IndexOf(rows[i]) : -1;
            if (old >= 0) shown.RemoveAt(old);
            shown.Insert(i, rows[i]);
        }
    }

    private IEnumerable<Navigation> SourceSidebarRows(
        IReadOnlyDictionary<SourceAlbumKey, SidebarAlbumFavorite> sidebarFavorites)
    {
        var favorites = sourceAlbumIndex.FavoriteAlbums.Where(sourceAlbumKeys.Contains).ToHashSet();
        var nestedFavorites = favorites.Where(album => album.RelativePath.Length != 0)
            .OrderBy(album => album.RelativePath, MediaSearch.NaturalName)
            .ThenBy(album => album.RelativePath, StringComparer.Ordinal)
            .ToLookup(album => album.SourceId);
        foreach (var source in sources.Values.OrderByDescending(source => favorites.Contains(new(source.Id, "")))
            .ThenBy(source => source.Name).ThenBy(source => source.Id))
        {
            var label = source.Available ? source.Name : $"{source.Name}（离线）";
            var glyph = source.Layout switch
            {
                Layout.MultiCreator => "\uE902",
                Layout.Creator => "\uE77B",
                _ => "\uE8B7"
            };
            var rootFavorite = AlbumKeyAt(source, null) is { } rootKey
                ? SidebarFavoriteFor(rootKey, label, sidebarFavorites) : null;
            yield return new Navigation(label, Source: source.Id, Glyph: glyph, Help: source.Path, Favorite: rootFavorite);

            foreach (var favorite in nestedFavorites[source.Id])
            {
                var path = favorite.RelativePath + "/";
                var title = sourceAlbumIndex.DisplayNames.GetValueOrDefault(favorite)
                    ?? SourceRename.SplitPath(favorite.RelativePath).Leaf;
                yield return new Navigation(title, Source: source.Id, Folder: path, Help: favorite.RelativePath,
                    Favorite: SidebarFavoriteFor(favorite, title, sidebarFavorites));
            }
            if (current.Source == source.Id && current.Folder is { } folder &&
                AlbumKeyAt(source, folder) is { } album && !favorites.Contains(album))
                yield return new Navigation(current.Label, Source: source.Id, Folder: folder,
                    Favorite: SidebarFavoriteFor(album, current.Label, sidebarFavorites));
        }
    }

    private void Navigate(object sender, ItemClickEventArgs args)
    {
        if (args.ClickedItem is Navigation target)
            NavigateFromContent(target);
    }

    private void NavigateTo(Navigation target, long? selectedMedia = null)
    {
        if (target != current) CollapseRecommendations();
        current = target;
        RevealSourceActions(null);
        Notice.IsOpen = false;
        UpdateNavigationSelection();
        ShowItems(selectedMedia);
    }

    private void OpenSourceFolder(object sender, ItemClickEventArgs args)
    {
        if (args.ClickedItem is Navigation target)
            NavigateFromContent(target);
    }

    private async void SourceFoldersKeyDown(object sender, KeyRoutedEventArgs args)
    {
        var action = Resolve(args, ShortcutScene.Library);
        var direction = BrowseArrow(action);
        if (action == Shortcut.None && IsBrowserKey(args))
            args.Handled = true;
        if (direction is { } toward)
        {
            args.Handled = true;
            var index = Math.Max(0, SourceFolders.SelectedIndex);
            var columns = GridColumns(SourceFolders);
            var layout = new BrowseLayout(BrowseMode.Icons, columns);
            if (layout.NeighborOf(index, SourceFolders.Items.Count, toward) is int destination)
                SelectSourceFolder(destination, columns);
            return;
        }
        if (action == Shortcut.Parent)
        {
            args.Handled = true;
            if (!args.KeyStatus.WasKeyDown)
                NavigateToSourceParent();
            return;
        }
        if (action is not (Shortcut.Rename or Shortcut.Open))
            return;
        args.Handled = true;
        if (!args.KeyStatus.WasKeyDown && SourceFolders.SelectedItem is Navigation target)
        {
            if (action == Shortcut.Open)
            {
                if (WorkAt(target) is { } work)
                    OpenVideoWork(work);
                else
                    NavigateFromContent(target);
            }
            else
                await RenameIndexedFolder(target);
        }
    }

    private void SelectSourceFolder(int destination, int columns)
    {
        SourceFolders.UpdateLayout();
        if (SourceFolders.ItemsPanelRoot is ItemsWrapGrid panel &&
            SourceFolderScrollOffset(panel, destination, columns) is { } position)
        {
            // WinUI can reveal the entire container while applying selection.
            // Measure first, then restore the offset required for the cover alone.
            position.Scroll.BringIntoViewOnFocusChange = false;
            SourceFolders.SelectedIndex = destination;
            SourceFolders.UpdateLayout();
            if (Math.Abs(position.Scroll.VerticalOffset - position.Offset) > 0.5)
                position.Scroll.ChangeView(null, position.Offset, null, true);
            return;
        }

        SourceFolders.SelectedIndex = destination;
    }

    private (ScrollViewer Scroll, double Offset)? SourceFolderScrollOffset(ItemsWrapGrid panel, int destination, int columns)
    {
        // A realized card gives the cover inset and row height even if the target row is virtualized.
        var anchor = panel.Children.OfType<GridViewItem>().FirstOrDefault(item =>
            SourceFolders.IndexFromContainer(item) >= 0 && FolderCover(item) is { ActualHeight: > 0 });
        if (anchor is null || FolderCover(anchor) is not { } cover)
            return null;

        ScrollContentPresenter? viewport = null;
        for (var parent = VisualTreeHelper.GetParent(panel); parent is not null && parent != SourceFolders;
             parent = VisualTreeHelper.GetParent(parent))
        {
            if (parent is ScrollContentPresenter presenter)
                viewport = presenter;
            if (parent is not ScrollViewer { ViewportHeight: > 0 } scroll || viewport is null)
                continue;

            var anchorRow = SourceFolders.IndexFromContainer(anchor) / columns;
            var top = cover.TransformToVisual(viewport).TransformPoint(default).Y
                + (destination / columns - anchorRow) * panel.ItemHeight;
            var bottom = top + cover.ActualHeight;
            var shift = top < 0 ? top : Math.Max(0, bottom - scroll.ViewportHeight);
            return (scroll, Math.Clamp(scroll.VerticalOffset + shift, 0, scroll.ScrollableHeight));
        }

        return null;
    }

    private static FrameworkElement? FolderCover(GridViewItem item) =>
        item.ContentTemplateRoot is Grid card ? card.Children.FirstOrDefault() as Border : null;

    private Source? VisibleSource => current.Source is long id ? sources[id] : null;

    private void GoBackToSourceFolder(object sender, RoutedEventArgs args) => NavigateToSourceParent();

    private void NavigateToSourceParent()
    {
        if (VisibleSource is not { } source || current.Folder is not { } path)
            return;
        var (parent, _) = SourceRename.SplitPath(path.TrimEnd('/'));
        var target = parent.Length == 0
            ? new Navigation(source.Name, Source: source.Id)
            : new Navigation(sourceAlbumIndex.DisplayNames.GetValueOrDefault(new(source.Id, parent))
                ?? SourceRename.SplitPath(parent).Leaf, Source: source.Id, Folder: parent + "/");
        NavigateTo(target);
        if (browsingFolders)
            FocusSourceFolder(path);
        else
            FocusSidebarSource(source.Id);
    }

    private void NavigateFromContent(Navigation target, string? restoringFolder = null)
    {
        NavigateTo(target);
        if (browsingFolders)
            FocusSourceFolder(restoringFolder);
        else
            FocusSelectedMedia();
    }

    private void FocusSourceFolder(string? restoringFolder = null)
    {
        var folders = SourceFolders.Items.OfType<Navigation>();
        var folder = folders.FirstOrDefault(item => item.Folder == restoringFolder) ?? folders.FirstOrDefault();
        SourceFolders.SelectedItem = folder;
        FocusBrowserItem(SourceFolders, folder, FocusState.Keyboard);
    }

    private bool ShowSourceFolders()
    {
        var source = VisibleSource;
        var path = current.Folder;
        var atAlbum = path is not null && path.IndexOf('/') != path.Length - 1;
        var browseFolders = WorkAt(current) is null && (source?.Layout switch
        {
            Layout.MultiCreator => !atAlbum,
            Layout.Creator => path is null,
            _ => false
        });
        BackToSourceFolder.Visibility = source is not null && path is not null ? Visibility.Visible : Visibility.Collapsed;
        SourceFolders.Visibility = browseFolders ? Visibility.Visible : Visibility.Collapsed;
        if (!browseFolders)
        {
            SourceFolders.ItemsSource = null;
            return false;
        }
        var prefix = path ?? "";
        var choosingCreator = source?.Layout == Layout.MultiCreator && path is null;
        var folders = MediaSearch.ByPath(media.Where(item => source is not null && item.Source.Id == source.Id &&
                item.Present && item.RelativePath.StartsWith(prefix, StringComparison.Ordinal)))
            .Where(item => item.RelativePath[prefix.Length..].Contains('/'))
            .GroupBy(item => item.RelativePath[prefix.Length..].Split('/')[0])
            .Select(group =>
            {
                var folder = prefix + group.Key + "/";
                var albumPath = folder.TrimEnd('/');
                var isCreator = choosingCreator && !group.Any(item => item.WorkAlbumPath == albumPath);
                var count = isCreator
                    ? group.Select(item => item.RelativePath[folder.Length..].Split('/')[0]).Distinct().Count()
                    : group.Count();
                var key = new SourceAlbumKey(source!.Id, albumPath);
                var title = sourceAlbumIndex.DisplayNames.GetValueOrDefault(key) ?? group.Key;
                var music = isCreator ? null : MusicAlbumFrom(title, group, albumPath);
                IReadOnlyList<Media> cover = isCreator ? [group.First()]
                    : LibraryCover(key, SourceAlbumMembers(key, group), music);
                return new Navigation(title, Source: source!.Id, Folder: folder,
                    Cover: cover, Caption: $"{count} {(isCreator ? "个专辑" : "项")}", Music: music);
            }).ToList();
        SourceFolders.ItemsSource = folders;
        if (SourceFolders.Items.Count > 0)
            SourceFolders.SelectedIndex = 0;
        return browseFolders;
    }

    private void ShowItems(long? selected = null, bool revealSelection = false)
    {
        if (catalog is null)
            return;
        browserSort.Cancel();
        browsingFolders = ShowSourceFolders();
        var scopedMedia = ScopeMedia();
        IEnumerable<Media> items = browsingFolders ? []
            : current.Album is not null ? scopedMedia : MediaSearch.ByPath(scopedMedia);

        var displayed = items.ToList();
        if (selectionAlbum is long selectedAlbum)
        {
            if (current.Album != selectedAlbum || displayed.Count == 0)
                ClearAlbumSelection();
            else
                albumRemovalIds.IntersectWith(displayed.Select(item => item.Id));
        }
        var order = SelectingAlbumMembers ? default : browserSort.Order;
        if (order.Field == MediaSortField.Name)
            displayed = order.Arrange(displayed, static item => item);
        tiles = new ObservableCollection<Tile>(displayed.Select((item, index) => new Tile(item, index)));
        RefreshMediaBrowser(selected);
        Heading.Text = current.Label;
        RefreshTitleEditor();
        ShowSourceAlbumControls(scopedMedia);
        ManageAlbumTags.Visibility = current == Library ? Visibility.Visible : Visibility.Collapsed;
        var choosingCreator = VisibleSource?.Layout == Layout.MultiCreator && current.Folder is null;
        CountLabel.Text = browsingFolders
            ? $"{SourceFolders.Items.Count}{(choosingCreator ? " 位创作者" : " 个专辑")}"
            : $"{tiles.Count} 项";
        var work = WorkAt(current);
        PreviewWorkButton.Visibility = work is null ? Visibility.Collapsed : Visibility.Visible;
        currentAlbumTrack = browsingFolders || current.Source is null ? null :
            displayed.Where(item => item.IsAudio && item.ParentRelativePath == (current.Folder ?? "").TrimEnd('/'))
                .OrderBy(item => item.FileName, MediaSearch.NaturalName).FirstOrDefault();
        PreviewMusicButton.Visibility = currentAlbumTrack is null ? Visibility.Collapsed : Visibility.Visible;
        if (VisibleSource is { } visibleSource)
            CountLabel.Text = (work is null ? MediaFiles.Display(visibleSource.Layout) : "视频作品") + " · " + CountLabel.Text;
        if (current.Source is long source && !sources[source].Available)
            CountLabel.Text += " · 媒体源离线";
        var showAlbum = current.Album is not null;
        var isEmptyAlbum = showAlbum && tiles.Count == 0;
        AlbumTools.Visibility = showAlbum ? Visibility.Visible : Visibility.Collapsed;
        AlbumPickerButton.Visibility = showAlbum && !isEmptyAlbum ? Visibility.Visible : Visibility.Collapsed;
        SelectAlbumMembersButton.Visibility = AlbumPickerButton.Visibility;
        EmptyAlbumPicker.Visibility = isEmptyAlbum ? Visibility.Visible : Visibility.Collapsed;
        EmptyLabel.Text = sources.Count == 0
                ? "导入文件夹后，媒体会显示在这里。" : "此处没有媒体项目。";
        if (browsingFolders)
            EmptyLabel.Text = choosingCreator ? "没有已索引的创作者。" : "没有已索引的专辑。";
        var visibleItemCount = browsingFolders ? SourceFolders.Items.Count : tiles.Count;
        EmptyLabel.Visibility = visibleItemCount == 0 && !isEmptyAlbum ? Visibility.Visible : Visibility.Collapsed;
        Rescan.Visibility = current.Source is not null ? Visibility.Visible : Visibility.Collapsed;
        Rescan.IsEnabled = !busy && sources.Count > 0;
        if (revealSelection)
            FocusSelectedMedia();
        if (order.NeedsFileFacts && tiles.Count > 1)
            SortBrowserByFileFacts(tiles);
    }

    private async void ChooseSource(object sender, RoutedEventArgs args)
    {
        if (busy)
            return;
        SetBusy(true);
        try
        {
            var directory = await PickSourceDirectoryAsync();
            if (directory is null)
                return;
            Database.CheckSourcePath(directory);
            var scanVersion = Database.DataVersion;
            var summary = await Task.Run(() => MediaFiles.Probe(directory));
            if (summary.Options.Count == 0)
            {
                ShowNotice("未找到支持的媒体", "请选择媒体所在目录，或包含创作者与专辑的文件夹。", InfoBarSeverity.Warning);
                return;
            }

            var layout = summary.Options.Keys.First();
            var displayName = new TextBox
            {
                Header = "显示名称",
                PlaceholderText = MediaFiles.FolderName(summary.Path)
            };
            var optionPicker = new StackPanel { Spacing = 10 };
            var scanDetails = new ContentControl { Content = ScanDetails(summary.Summaries[layout]) };
            optionPicker.Children.Add(displayName);
            foreach (var option in summary.Options)
            {
                var choice = new RadioButton
                {
                    GroupName = "Layout",
                    Content = $"{ImportLayoutName(option.Key, option.Value)} · {option.Value.Count} 项",
                    IsChecked = option.Key == layout
                };
                choice.Checked += (_, _) =>
                {
                    layout = option.Key;
                    scanDetails.Content = ScanDetails(summary.Summaries[layout]);
                };
                optionPicker.Children.Add(choice);
            }
            optionPicker.Children.Add(scanDetails);

            var result = await new ContentDialog
            {
                XamlRoot = Root.XamlRoot,
                RequestedTheme = Root.RequestedTheme,
                Title = $"导入 {MediaFiles.FolderName(summary.Path)}",
                Content = optionPicker,
                PrimaryButtonText = "导入",
                CloseButtonText = "取消",
                DefaultButton = ContentDialogButton.Primary
            }.ShowWithShortcutTipsAsync();

            if (result == ContentDialogResult.Primary)
            {
                var imported = Database.Import(summary.Path, layout, summary.Options[layout], scanVersion,
                    displayName.Text, summary.Summaries[layout].Issues);
                current = new Navigation(MediaFiles.FolderName(summary.Path), Source: imported);
                scanSummaries[imported] = summary.Summaries[layout];
                Notice.IsOpen = false;
                Reload();
                if (browsingFolders)
                    FocusSourceFolder();
            }
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or InvalidOperationException or COMException)
        {
            ShowNotice("无法导入文件夹", error.Message);
        }
        finally
        {
            SetBusy(false);
        }
    }

    private static string ImportLayoutName(Layout layout, List<ScannedMedia> files) =>
        layout == Layout.Flat && files.Any(file => file.VideoWork is VideoWorkMembership.Video)
            ? "视频作品" : MediaFiles.Display(layout);

    private async void RescanSources(object sender, RoutedEventArgs args) =>
        await RescanSourcesAsync(current.Source is long id ? [sources[id]] : sources.Values.ToList());

    private async Task RescanSourcesAsync(IReadOnlyList<Source> scanSources)
    {
        if (busy || catalog is null)
            return;
        SetBusy(true);
        var token = sourceMonitorLifetime.Token;
        try
        {
            var offline = new List<string>();
            var pending = new List<string>();
            foreach (var source in scanSources)
            {
                if (Database.HasPendingRename(source.Id))
                {
                    pending.Add(source.Name);
                    continue;
                }
                var scanVersion = libraryDataVersion;
                var scan = await ReadSourceScanAsync(source, token);
                token.ThrowIfCancellationRequested();
                if (scan is null)
                    offline.Add(source.Name);
                ApplySourceScan(source, scan, scanVersion);
            }
            if (pending.Count > 0)
            {
                var warning = $"待恢复重命名：{string.Join("、", pending)}";
                if (offline.Count > 0)
                    warning += $"。离线：{string.Join("、", offline)}";
                ShowNotice("部分媒体源暂未重扫", warning, InfoBarSeverity.Warning);
            }
            else if (offline.Count == 0)
                Notice.IsOpen = false;
            else
                ShowNotice("部分媒体源不可用", string.Join("、", offline), InfoBarSeverity.Warning);
            Reload(Selection?.Media.Id);
        }
        catch (OperationCanceledException) when (token.IsCancellationRequested) { }
        catch (InvalidOperationException error)
        {
            if (libraryDataVersion != Database.DataVersion)
                Reload(Selection?.Media.Id);
            ShowNotice("重新扫描失败", error.Message);
        }
        finally
        {
            if (!token.IsCancellationRequested)
                SetBusy(false);
        }
    }

    private void SetBusy(bool value)
    {
        if (value)
        {
            sourceOperationRevision++;
            HideTemporarySidebar();
        }
        busy = value;
        RecommendationStack.IsEnabled = !value && catalog != null;
        if (value)
        {
            recommendationScan?.Cancel();
            CollapseRecommendations();
        }
        else RefreshRecommendations();
        AddSourceButton.IsEnabled = !value && catalog is not null;
        SettingsButton.IsEnabled = AddSourceButton.IsEnabled;
        CreateAlbumButton.IsEnabled = !value && catalog is not null;
        DeleteAlbumButton.IsEnabled = !value && catalog is not null;
        ManageAlbumTags.IsEnabled = !value && catalog is not null;
        SourceAlbumCoverButton.IsEnabled = SourceAlbumFavorite.IsEnabled = !value;
        SourceAlbumMetadata.IsHitTestVisible = !value;
        SourceAlbumZeroRating.IsEnabled = SourceAlbumClearRating.IsEnabled = !value;
        BrowserSortButton.IsEnabled = !value && catalog is not null;
        Rescan.IsEnabled = !value && sources.Count > 0;
    }

    private async Task<string?> AskAlbumName(string title, string initial)
    {
        var entry = new TextBox { Header = "合集名称", Text = initial };
        var dialog = new ContentDialog
        {
            XamlRoot = Root.XamlRoot,
            RequestedTheme = Root.RequestedTheme,
            Title = title,
            Content = entry,
            PrimaryButtonText = "保存",
            CloseButtonText = "取消",
            DefaultButton = ContentDialogButton.Primary,
            IsPrimaryButtonEnabled = !string.IsNullOrWhiteSpace(initial)
        };
        entry.TextChanged += (_, _) => dialog.IsPrimaryButtonEnabled = !string.IsNullOrWhiteSpace(entry.Text);
        return await dialog.ShowWithShortcutTipsAsync() == ContentDialogResult.Primary ? entry.Text.Trim() : null;
    }

    private async void CreateAlbum(object sender, RoutedEventArgs args)
    {
        if (catalog is null)
            return;
        var name = await AskAlbumName("新建合集", "");
        if (name is null)
            return;
        try
        {
            current = new(name, Album: Database.CreateAlbum(name));
            Reload();
        }
        catch (InvalidOperationException error) { ShowNotice("无法创建合集", error.Message); }
    }

    private async void DeleteAlbum(object sender, RoutedEventArgs args)
    {
        if (catalog is null || busy || titleEdit is not null || current.Album is not long album)
            return;

        var expectedDataVersion = libraryDataVersion;
        var dialog = new ContentDialog
        {
            XamlRoot = Root.XamlRoot,
            Title = "删除合集",
            Content = new TextBlock
            {
                Text = $"将删除「{current.Label}」及其中的媒体引用。原始媒体文件会保留。",
                TextWrapping = TextWrapping.Wrap
            },
            PrimaryButtonText = "删除合集",
            CloseButtonText = "取消",
            DefaultButton = ContentDialogButton.Close
        };
        if (await dialog.ShowWithShortcutTipsAsync() != ContentDialogResult.Primary)
            return;

        try
        {
            try
            {
                Database.DeleteAlbum(album, expectedDataVersion);
            }
            catch (AlbumDeletionChangedException)
            {
                Reload(Selection?.Media.Id);
                throw;
            }
            Reload(destination: Library);
            Notice.IsOpen = false;
            if (!LibraryHomeButton.Focus(FocusState.Programmatic))
                FocusSelectedMedia();
        }
        catch (InvalidOperationException error)
        {
            ShowNotice("无法删除合集", error.Message);
        }
    }

    private void SelectionChanged(object sender, SelectionChangedEventArgs args)
    {
        if (updatingBrowser || !ReferenceEquals(sender, ActiveMediaBrowser))
            return;
        Tile? changed = null;
        if (SelectingAlbumMembers)
        {
            foreach (var tile in args.RemovedItems.OfType<Tile>())
            {
                albumRemovalIds.Remove(tile.Media.Id);
                tile.SetAlbumRemovalSelection(false);
                changed = tile;
            }
            foreach (var tile in args.AddedItems.OfType<Tile>())
            {
                albumRemovalIds.Add(tile.Media.Id);
                tile.SetAlbumRemovalSelection(true);
                changed = tile;
            }
        }
        UpdateSelection();
        UpdateFilmstripPreview(changed);
    }

    private void UpdateSelection()
    {
        if (AlbumSelectionTools is null)
            return;
        UpdateAlbumSelectionTools();
    }

    private void ShowNotice(string title, string message, InfoBarSeverity severity = InfoBarSeverity.Error)
    {
        Notice.Title = title;
        Notice.Message = message;
        Notice.Severity = severity;
        Notice.IsOpen = true;
    }

    private void LoadThumbnail(object sender, RoutedEventArgs args) => LoadThumbnail((Image)sender);
    private void UpdateThumbnail(FrameworkElement sender, DataContextChangedEventArgs args)
    {
        if (sender.IsLoaded)
            LoadThumbnail((Image)sender);
    }

    private async void LoadThumbnail(Image image)
    {
        image.Source = null;
        if (image.DataContext is not Tile { Media: { Available: true } } tile)
            return;
        try
        {
            var thumbnail = tile.Media.Kind switch
            {
                MediaKind.Audio => await (tile.MusicArtworkRequest ??= ReadTrackMusicCover(tile.Media, 320)),
                MediaKind.Video => await DecodeVideoThumbnail(tile.Media),
                _ => await DecodeImage(tile.Media, 320, false)
            };
            if (image.IsLoaded && ReferenceEquals(tile, image.DataContext))
                image.Source = thumbnail;
        }
        catch (Exception error) when (MediaFailure(error))
        {
            // Missing and damaged media retain their labelled card and report the reason in preview.
        }
    }

    private static async Task<BitmapImage> DecodeImage(Media media, int width, bool animated,
        ExceptionRoutedEventHandler? imageFailed = null, CancellationToken cancellationToken = default)
    {
        var file = await OpenMediaFile(media, cancellationToken);
        using var stream = await file.OpenReadAsync().AsTask(cancellationToken);
        var bitmap = new BitmapImage { DecodePixelWidth = width, AutoPlay = animated };
        if (imageFailed is not null)
            bitmap.ImageFailed += imageFailed;
        await bitmap.SetSourceAsync(stream).AsTask(cancellationToken);
        return bitmap;
    }

    private static async Task<BitmapImage?> DecodeVideoThumbnail(Media media, uint width = 320,
        CancellationToken cancellationToken = default)
    {
        using var stream = await OpenVideoThumbnail(media, width, cancellationToken);
        if (stream is null)
            return null;
        var bitmap = new BitmapImage();
        await bitmap.SetSourceAsync(stream).AsTask(cancellationToken);
        return bitmap;
    }

    private static async Task<StorageFile> OpenMediaFile(Media media, CancellationToken cancellationToken = default)
    {
        var path = await Task.Run(() => MediaFiles.OpenPath(media), cancellationToken);
        cancellationToken.ThrowIfCancellationRequested();
        return await StorageFile.GetFileFromPathAsync(path).AsTask(cancellationToken);
    }

    private static bool MediaFailure(Exception error) =>
        error is IOException or UnauthorizedAccessException or COMException or ArgumentException;

    private void PreviewDoubleTapped(object sender, DoubleTappedRoutedEventArgs args) => OpenPreview();

    // Avoid native ListView/GridView activation on a replaced, unmodified key.
    private static bool IsBrowserKey(KeyRoutedEventArgs args) =>
        Chord(args) is "↑" or "↓" or "←" or "→" or "Space" or "Enter";

    private static BrowseDirection? BrowseArrow(Shortcut action) => action switch
    {
        Shortcut.BrowseLeft or Shortcut.PreviewLeft => BrowseDirection.Left,
        Shortcut.BrowseRight or Shortcut.PreviewRight => BrowseDirection.Right,
        Shortcut.BrowseUp or Shortcut.PreviewUp => BrowseDirection.Up,
        Shortcut.BrowseDown or Shortcut.PreviewDown => BrowseDirection.Down,
        _ => null
    };

    private async void GalleryKeyDown(object sender, KeyRoutedEventArgs args)
    {
        var action = Resolve(args, SelectingAlbumMembers ? ShortcutScene.Selection : ShortcutScene.Library);
        var browser = ActiveMediaBrowser;
        var focused = FocusManager.GetFocusedElement(Root.XamlRoot) as Microsoft.UI.Xaml.Controls.Primitives.SelectorItem;
        var index = focused is null ? browser.SelectedIndex : browser.IndexFromContainer(focused);
        if (BrowseArrow(action) is { } arrow)
        {
            // Preserve native ListView/GridView navigation unless the user recorded a replacement.
            if (IsBrowserKey(args))
                return;
            args.Handled = true;
            if (new BrowseLayout(browseMode, Columns).NeighborOf(Math.Max(0, index), tiles.Count, arrow) is int next)
            {
                if (!SelectingAlbumMembers) browser.SelectedIndex = next;
                FocusBrowserItem(browser, tiles[next], FocusState.Keyboard);
            }
            return;
        }
        if (action == Shortcut.None && IsBrowserKey(args))
            args.Handled = true;
        if (SelectingAlbumMembers)
        {
            if (action == Shortcut.Mark)
            {
                if (args.Key == VirtualKey.Space && !args.KeyStatus.WasKeyDown)
                    return;
                args.Handled = true;
                if (!args.KeyStatus.WasKeyDown && index >= 0 && index < tiles.Count)
                {
                    var tile = tiles[index];
                    if (browser.SelectedItems.Contains(tile)) browser.SelectedItems.Remove(tile);
                    else browser.SelectedItems.Add(tile);
                }
            }
            return;
        }
        if (action == Shortcut.Metadata && Selection is { } target)
        {
            args.Handled = true;
            if (!args.KeyStatus.WasKeyDown) await ShowMediaMetadataAsync(target.Media);
            return;
        }
        if (action is Shortcut.Remove or Shortcut.Rename && browser.SelectedItems.Count > 1)
        {
            args.Handled = true;
            return;
        }
        if (action == Shortcut.Remove && current.Album is long album)
        {
            args.Handled = true;
            if (!args.KeyStatus.WasKeyDown && Selection is { } member)
                RemoveAlbumMember(album, member.Media.Id);
            return;
        }
        if (action == Shortcut.Parent && VisibleSource is not null && current.Folder is not null)
        {
            args.Handled = true;
            if (!args.KeyStatus.WasKeyDown)
                NavigateToSourceParent();
            return;
        }
        if (action == Shortcut.Rename)
        {
            args.Handled = true;
            if (!args.KeyStatus.WasKeyDown && Selection is { } tile)
                await RenameSourceItem(tile.Media.Source.Id, tile.Media.RelativePath, tile.Media.Available,
                    isDirectory: false, expectedMediaId: tile.Media.Id);
            return;
        }
        if (action != Shortcut.Open)
            return;
        args.Handled = true;
        if (!args.KeyStatus.WasKeyDown)
            OpenPreview();
    }

    private void OpenPreview()
    {
        var browser = ActiveMediaBrowser;
        if (SelectingAlbumMembers || browser.SelectedIndex < 0)
            return;
        if (browseMode == BrowseMode.Icons)
            Gallery.UpdateLayout();
        previewBrowser = browser;
        OpenPreview(tiles.ToList(), browser.SelectedIndex, new(browseMode, Columns));
    }

    private void OpenPreview(List<Tile> items, int selectedIndex, BrowseLayout layout,
        BitmapImage? poster = null)
    {
        var work = BrowsingVideoWork;
        originalPreviewTiles = items;
        previewTiles = items;
        previewSort.Order = default;
        PreviewSortButton.IsEnabled = items.Count > 1;
        IndexLabel.Visibility = work ? Visibility.Collapsed : Visibility.Visible;
        VideoLock.Visibility = work ? Visibility.Collapsed : Visibility.Visible;
        var closeName = work ? "返回作品总览" : "退出预览";
        AutomationProperties.SetName(PreviewCloseAction, closeName);
        ToolTipService.SetToolTip(PreviewCloseAction, $"{closeName}（{shortcuts[work ? Shortcut.LeaveWork : Shortcut.Exit]}）");
        previewLayout = layout;
        PreviewOverlay.XYFocusKeyboardNavigation = work
            ? XYFocusKeyboardNavigationMode.Disabled : XYFocusKeyboardNavigationMode.Auto;
        PreviewTopRail.Height = PreviewBottomRail.Height = new GridLength(work || layout.Mode == BrowseMode.Gallery ? 0 : 36);
        PreviewLeftRail.Width = PreviewRightRail.Width = new GridLength(work || layout.Mode == BrowseMode.List ? 0 : 44);
        PreviewOverlay.Visibility = Visibility.Visible;
        var thumbnail = ThumbnailOf(items[selectedIndex].Media.Id);
        LibraryView.IsHitTestVisible = false;
        LibraryHost.IsEnabled = false;
        ShowPreview(selectedIndex, poster ?? thumbnail?.Image);
        if (!work && musicPreview is null)
            AnimatePreview(thumbnail, opening: true, complete: null);
        if (!work && !PreviewCanvas.Focus(FocusState.Programmatic))
            DispatcherQueue.TryEnqueue(() => PreviewCanvas.Focus(FocusState.Programmatic));
    }

    private int Columns => browseMode == BrowseMode.Icons ? GridColumns(Gallery) : 1;

    private void ClosePreviewButton(object sender, RoutedEventArgs args) => ClosePreview();

    private void ClosePreview()
    {
        if (previewClosing || PreviewOverlay.Visibility != Visibility.Visible)
            return;
        SetImageSlideState(ImageSlideState.Stopped);
        if (previewMoving)
        {
            afterPreviewMotion = ClosePreview;
            return;
        }
        previewClosing = true;
        playbackSettingsMenu.Hide();
        CancelPreviewNeighborLoad();
        comicPageLoad?.Cancel();
        StopNativeVideoVerification();
        previewSort.Cancel();
        ResetPreviewCopyFeedback();
        RestoreSettledComicFrame();
        var selectedId = (musicPreview is null ? null : musicTrack?.Id) ??
            comicDisplayed?.ActivePage ?? previewTiles[previewIndex].Media.Id;
        if (player?.PlaybackSession.CanPause == true)
            player.Pause();
        if (fallbackVideo?.State == LibVlcNative.State.Playing)
            fallbackVideo.Pause();
        if (!searchOpen && videoWorkSession is null)
        {
            var browser = ActiveMediaBrowser;
            var selected = tiles.FirstOrDefault(tile => tile.Media.Id == selectedId) ?? Selection ?? tiles.FirstOrDefault();
            browser.SelectedItem = selected;
            if (selected is not null)
            {
                browser.ScrollIntoView(selected);
                browser.UpdateLayout();
            }
        }
        if (BrowsingVideoWork || musicPreview is not null)
            FinishClosePreview(selectedId);
        else
            AnimatePreview(ThumbnailOf(selectedId), opening: false, complete: () => FinishClosePreview(selectedId));
    }

    private void FinishClosePreview(long? selectedId)
    {
        previewBrowser = null;
        previewGeneration++;
        previewIndex = -1;
        originalPreviewTiles = [];
        previewTiles = [];
        PreviewOverlay.Visibility = Visibility.Collapsed;
        if (videoWorkSession is null)
            LibraryHost.IsEnabled = true;
        StopVideo();
        ResetPlaybackSettings(video: false);
        ResetMusicPreview();
        if (!RestoreVideoWorkAfterMediaPreview() && !RestoreSearchAfterPreview(selectedId))
        {
            FocusSelectedMedia();
            LibraryView.IsHitTestVisible = true;
        }
        MainImage.Source = null;
        ResetImagePreview();
        comicCoverSingle = true;
        ComicCoverToggle.IsChecked = true;
        ComicCoverLabel.Text = "首页单页";
        ImageSlideSeconds.Value = 2;
        NeighborLeft.Source = NeighborRight.Source = NeighborTop.Source = NeighborBottom.Source = null;
        previewClosing = false;
    }

    private void CopyPreviewFilename(object sender, DoubleTappedRoutedEventArgs args)
    {
        if (previewIndex < 0 || previewClosing)
            return;

        var tile = previewTiles[previewIndex];
        ResetPreviewCopyFeedback();
        var content = new DataPackage();
        content.SetText(musicPreview is not null && musicTrack is { } track ? track.FileName : tile.FileName);
        args.Handled = true;
        if (!Clipboard.SetContentWithOptions(content, null))
        {
            PreviewHint.Text = "剪贴板正忙，请双击文件名重试。";
            return;
        }
        // Clipboard.Flush can lose the race for the clipboard after SetContentWithOptions succeeds.
        const int cannotOpenClipboard = unchecked((int)0x800401D0);
        const int cannotCloseClipboard = unchecked((int)0x800401D4);
        try
        {
            Clipboard.Flush();
        }
        catch (ExternalException error) when (error.HResult is cannotOpenClipboard or cannotCloseClipboard)
        {
            PreviewHint.Text = "剪贴板正忙，请双击文件名重试。";
            return;
        }
        if (musicPreview is null)
            SetPreviewVideoLock(previewVideoLocked);
        if (tile.Media.IsImage || tile.Media.IsVideo)
        {
            PreviewTitle.Visibility = Visibility.Collapsed;
            PreviewCopyFeedback.Visibility = Visibility.Visible;
            AnimatePreviewCopyFeedback();
            previewCopyTimer.Start();
        }
    }

    private void ResetPreviewCopyFeedback()
    {
        previewCopyTimer.Stop();
        PreviewCopyFeedback.Visibility = Visibility.Collapsed;
        PreviewTitle.Visibility = Visibility.Visible;
    }

    private async void PreviewKeyDown(object sender, KeyRoutedEventArgs args)
    {
        if (HandlePlaybackSettingsEscape(args) || playbackSettingsMenu.IsOpen)
            return;
        RenewImageControls();
        if (BrowsingVideoWork)
        {
            WorkWorkspaceKeyDown(args);
            return;
        }
        var focus = FocusManager.GetFocusedElement(Root.XamlRoot);
        if (focus is TextBox || IsWithin(focus as DependencyObject, ImageSlideSeconds))
            return;
        var scene = previewVideoLocked || musicLocked ? ShortcutScene.Locked :
            ReferenceEquals(focus, Timeline) ? ShortcutScene.Timeline : ShortcutScene.Preview;
        var action = Resolve(args, scene);
        if (action == Shortcut.Exit)
        {
            args.Handled = true;
            if (!args.KeyStatus.WasKeyDown)
                ClosePreview();
            return;
        }
        if (previewIndex < 0 || previewClosing || HandleMusicPreviewKey(args, action))
            return;
        if (action == Shortcut.Metadata)
        {
            args.Handled = true;
            if (!args.KeyStatus.WasKeyDown) await ShowMediaMetadataAsync(previewTiles[previewIndex].Media);
            return;
        }
        if (ReferenceEquals(focus, PlaybackSettingsButton))
            return;
        if (action == Shortcut.Lock && VideoControls.Visibility == Visibility.Visible)
        {
            if (ReferenceEquals(focus, PreviewCloseAction) || ReferenceEquals(focus, PreviewSortButton))
                return;
            args.Handled = true;
            if (!args.KeyStatus.WasKeyDown)
                ChangePreviewVideoLock(!previewVideoLocked);
            return;
        }
        if (scene == ShortcutScene.Timeline)
        {
            HandleTimelineShortcut(args, action);
            return;
        }
        if (previewVideoLocked && action is Shortcut.Play or Shortcut.Back or Shortcut.Forward or Shortcut.PreviousTrack or Shortcut.NextTrack)
        {
            args.Handled = true;
            if (args.KeyStatus.WasKeyDown)
                return;
            if (action == Shortcut.Play)
                ToggleVideo();
            else if (action == Shortcut.Back)
                SeekVideoBy(-VideoSeekInterval);
            else if (action == Shortcut.Forward)
                SeekVideoBy(VideoSeekInterval);
            return;
        }
        if (previewVideoLocked && ReferenceEquals(focus, Timeline) && args.Key is VirtualKey.Left or VirtualKey.Right)
            args.Handled = true;
        if (!ReferenceEquals(focus, PreviewCanvas))
            return;
        if (action == Shortcut.CloseCanvas)
        {
            args.Handled = true;
            if (!args.KeyStatus.WasKeyDown)
                ClosePreview();
            return;
        }
        if (BrowseArrow(action) is not { } arrow)
            return;
        args.Handled = true;
        MovePreview(arrow);
    }

    private void HandleTimelineShortcut(KeyRoutedEventArgs args, Shortcut action)
    {
        if (action is Shortcut.FineBack or Shortcut.FineForward or Shortcut.WorkFineBack or Shortcut.WorkFineForward)
        {
            args.Handled = true;
            var backward = action is Shortcut.FineBack or Shortcut.WorkFineBack;
            Timeline.Value = Math.Clamp(Timeline.Value + (backward ? -Timeline.SmallChange : Timeline.SmallChange),
                Timeline.Minimum, Timeline.Maximum);
        }
        else if (args.Key is VirtualKey.Left or VirtualKey.Right)
            args.Handled = true;
    }

    private async void ShowPreview(int index, BitmapImage? poster, bool? turningForward = null)
    {
        previewIndex = index;
        var generation = ++previewGeneration;
        StopVideo();
        var tile = previewTiles[index];
        ResetPlaybackSettings(tile.Media.IsVideo);
        if (tile.Media.IsAudio)
        {
            ResetPreviewCopyFeedback();
            ShowMusicTrack(tile.Media);
            return;
        }
        ResetMusicPreview();
        var imagePreview = tile.Media.IsImage && !BrowsingVideoWork;
        var spread = PrepareImagePreview(imagePreview);
        ResetPreviewCopyFeedback();
        PreviewTitle.Text = tile.FileName;
        UpdateImagePreviewIndex(spread);
        PreviewError.Visibility = Visibility.Collapsed;
        // Hold the last usable frame while the current item is being decoded.
        if (poster is not null && spread is null)
            SetPreviewImage(poster, generation);
        MainImage.Visibility = ComicPages.Visibility == Visibility.Collapsed ? Visibility.Visible : Visibility.Collapsed;
        VideoSurface.Visibility = Visibility.Collapsed;
        PlayPause.IsEnabled = false;
        SetPreviewSeekEnabled(false);
        if (tile.Media.IsVideo)
            TimeLabel.Text = DurationLabel.Text = "0:00";
        VideoControls.Visibility = tile.Media.IsVideo ? Visibility.Visible : Visibility.Collapsed;
        SetPreviewVideoLock(false);
        RefreshPreviewNeighbors();

        try
        {
            if (tile.Media.IsVideo)
            {
                await OpenPreviewVideo(tile.Media, generation);
                return;
            }

            if (spread is { } spreadToShow)
            {
                await LoadComicSpread(spreadToShow, turningForward, generation);
                return;
            }

            var image = await DecodeImage(tile.Media, 0, true, (_, error) =>
            {
                if (CanUpdatePreview(generation))
                    ShowPreviewError("无法解码此图片。", error.ErrorMessage);
            });
            if (CanUpdatePreview(generation) && PreviewError.Visibility == Visibility.Collapsed)
                SetPreviewImage(image, generation);
        }
        catch (Exception error) when (MediaFailure(error))
        {
            if (CanUpdatePreview(generation))
                ShowPreviewError(tile.Media.IsVideo ? "无法打开此视频。" : "无法解码此图片。", error.Message);
        }
        finally
        {
            if (imagePreview && CanUpdatePreview(generation))
            {
                imageSlideReady = true;
                RestartImageSlideClock();
            }
        }
    }

    private bool CanUpdatePreview(int generation) => generation == previewGeneration && !previewClosing;

    private void SetPreviewImage(BitmapImage image, int generation)
    {
        MainImage.Source = image;
        previewImageGeneration = generation;
        MainImage.Visibility = Visibility.Visible;
        ClearComicImages();
        PositionPreviewNeighbors();
    }

    private void StartMedia(StorageFile file, Media media, int generation)
    {
        var mediaPlayer = new MediaPlayer();
        player = mediaPlayer;
        var canFallback = media.IsVideo && LibVlcVideoPlayback.Supports(media.RelativePath);
        mediaPlayer.CommandManager.IsEnabled = false;
        mediaPlayer.MediaOpened += (_, _) => DispatcherQueue.TryEnqueue(() =>
        {
            if (!CanUpdatePreview(generation) || !ReferenceEquals(player, mediaPlayer))
                return;
            if (media.IsVideo)
            {
                nativeVideoOpened = true;
                RefreshNativeSubtitles();
                if (canFallback)
                    awaitingNativeVideo = (media, generation);
                MainImage.Visibility = Visibility.Collapsed;
                if (previewImageGeneration != generation)
                    VideoSurface.PosterSource = null;
            }
            PlayPause.IsEnabled = true;
            UpdateTime();
        });
        mediaPlayer.MediaFailed += (_, details) =>
        {
            var message = details.ErrorMessage;
            DispatcherQueue.TryEnqueue(async () =>
            {
                if (!CanUpdatePreview(generation) || !ReferenceEquals(player, mediaPlayer))
                    return;
                await RecoverSystemVideo(media, generation, "系统无法播放此视频。", message);
            });
        };

        if (canFallback)
        {
            mediaPlayer.MediaEnded += (_, _) => DispatcherQueue.TryEnqueue(() =>
            {
                if (ReferenceEquals(player, mediaPlayer))
                    RecoverIfNativeVideoMissing(mediaPlayer.PlaybackSession, playbackConfirmed: true);
            });
        }

        if (media.IsVideo)
        {
            VideoSurface.PosterSource = MainImage.Source;
            VideoSurface.SetMediaPlayer(mediaPlayer);
            VideoSurface.Visibility = Visibility.Visible;
        }
        videoSource = MediaSource.CreateFromStorageFile(file);
        nativeVideoItem = new MediaPlaybackItem(videoSource);
        nativeVideoItem.TimedMetadataTracksChanged += NativeSubtitleTracksChanged;
        mediaPlayer.Source = nativeVideoItem;
        mediaPlayer.Play();
        playbackClock.Start();
        if (canFallback)
            _ = VerifyNativeVideo(file.Path, media, mediaPlayer, generation);
    }

    private void StopVideo()
    {
        playbackClock.Stop();
        videoSeek.Reset();
        timelinePointer = null;
        timelineDraft = null;
        timelineInputRevision++;
        awaitingNativeVideo = null;
        nativePausedByUser = false;
        deferredNativeVideoRecovery = null;
        nativeVideoOpened = false;
        nativeRatePending = false;
        if (nativeVideoItem is { } item)
        {
            item.TimedMetadataTracksChanged -= NativeSubtitleTracksChanged;
            nativeVideoItem = null;
        }
        StopNativeVideoVerification();
        StopFallbackVideo();
        if (player is not { } active)
            return;

        player = null;
        var source = videoSource;
        videoSource = null;
        try
        {
            if (active.PlaybackSession.CanPause)
                active.Pause();
            active.Source = null;
        }
        finally
        {
            VideoSurface.SetMediaPlayer(null);
            VideoSurface.PosterSource = null;
            using (active)
            {
                source?.Dispose();
            }
        }
    }

    private void ShowPreviewError(string title, string detail)
    {
        StopVideo();
        PlaybackSettingsButton.IsEnabled = false;
        playbackSettingsMenu.Hide();
        ClearComicImages();
        MainImage.Visibility = Visibility.Collapsed;
        PositionPreviewNeighbors();
        VideoSurface.Visibility = Visibility.Collapsed;
        PlayPause.IsEnabled = false;
        SetPreviewSeekEnabled(false);
        PreviewError.Text = string.IsNullOrWhiteSpace(detail) ? title : $"{title}\n{detail}";
        PreviewError.Visibility = Visibility.Visible;
        VideoControls.Visibility = Visibility.Collapsed;
        SetPreviewVideoLock(false);
        if (!BrowsingVideoWork)
            PreviewCanvas.Focus(FocusState.Programmatic);
    }

    private void UpdateTime(bool clockTick = false)
    {
        if (fallbackVideo is { } fallback)
        {
            UpdateFallbackTime(fallback);
            return;
        }
        if (player is { } active)
        {
            var session = active.PlaybackSession;
            var position = session.Position;
            var playing = !nativePausedByUser && session.PlaybackState == MediaPlaybackState.Playing;
            if (clockTick && playing && nativeVideoOpened && nativeRatePending)
            {
                // Wait for playback to resume before changing the native pipeline's rate.
                nativeRatePending = false;
                ApplyNativePlaybackRate(active);
            }
            // Let initial video setup settle before treating an advancing audio-only session as failed.
            if (RecoverIfNativeVideoMissing(session, playing && position >= TimeSpan.FromSeconds(1)))
                return;
            UpdateVideoTime(position, session.NaturalDuration, session.CanSeek, playing, session.PlaybackRate);
        }
    }

    private void UpdateVideoTime(TimeSpan position, TimeSpan duration, bool canSeek, bool isPlaying, double rate)
    {
        var enabled = canSeek && duration > TimeSpan.Zero;
        SetPreviewSeekEnabled(enabled);
        if (enabled && videoSeek.Observe(position.TotalSeconds, SeekClock, isPlaying, rate) is double next)
            SubmitVideoSeek(next);
        var seconds = timelineDraft ?? (timelinePointer is null ? videoSeek.Target ?? position.TotalSeconds : Timeline.Value);
        DisplayVideoTime(seconds, duration);
        PlayPause.Content = isPlaying ? "暂停" : "播放";
    }

    private void DisplayVideoTime(double seconds, TimeSpan duration)
    {
        var shown = Math.Clamp(seconds, 0, duration.TotalSeconds);
        settingPosition = true;
        Timeline.Maximum = duration > TimeSpan.Zero ? duration.TotalSeconds : 1;
        Timeline.Value = shown;
        settingPosition = false;
        TimeLabel.Text = FormatTime(TimeSpan.FromSeconds(shown));
        DurationLabel.Text = FormatTime(duration);
    }

    private static string FormatTime(TimeSpan time) =>
        time.TotalHours >= 1
            ? FormattableString.Invariant($"{(long)time.TotalHours}:{time.Minutes:00}:{time.Seconds:00}")
            : time.ToString(@"m\:ss", CultureInfo.InvariantCulture);

    private const int VideoSeekInterval = 15;

    private void MovePreviewLeft(object sender, RoutedEventArgs args) => MovePreview(BrowseDirection.Left);
    private void MovePreviewRight(object sender, RoutedEventArgs args) => MovePreview(BrowseDirection.Right);
    private void MovePreviewUp(object sender, RoutedEventArgs args) => MovePreview(BrowseDirection.Up);
    private void MovePreviewDown(object sender, RoutedEventArgs args) => MovePreview(BrowseDirection.Down);

    private void MovePreview(BrowseDirection direction)
    {
        if (previewIndex < 0 || previewVideoLocked || musicLocked || previewMoving || previewClosing ||
            PreviewDestination(direction) is not int next)
            return;
        ShowPreview(next, ThumbnailOf(previewTiles[next].Media.Id)?.Image, next > previewIndex);
        PreviewCanvas.Focus(FocusState.Programmatic);
    }

    private void ToggleVideoLock(object sender, RoutedEventArgs args) => ChangePreviewVideoLock(VideoLock.IsChecked == true);

    private void ChangePreviewVideoLock(bool locked)
    {
        SetPreviewVideoLock(locked);
        PreviewCanvas.Focus(FocusState.Programmatic);
    }

    private void SetPreviewVideoLock(bool locked)
    {
        previewVideoLocked = locked;
        VideoLock.IsChecked = locked;
        VideoLock.Content = locked ? "已锁定" : "未锁定";
        UpdateVideoShortcutTips();

        UpdatePreviewNavigation();

        if (locked)
        {
            PreviewHint.Text = $"{shortcuts[Shortcut.Back]} / {shortcuts[Shortcut.Forward]} 跳转 15 秒    {shortcuts[Shortcut.Play]} 播放或暂停    {shortcuts[Shortcut.Lock]} 解锁    {shortcuts[Shortcut.Exit]} 退出";
            return;
        }
        if (BrowsingVideoWork)
        {
            PreviewHint.Text = VideoControls.Visibility == Visibility.Visible
                ? $"{shortcuts[Shortcut.WorkBack]} / {shortcuts[Shortcut.WorkForward]} 跳转 15 秒    {shortcuts[Shortcut.WorkPlay]} 播放或暂停    {shortcuts[Shortcut.LeaveWork]} 返回"
                : "";
            return;
        }
        var lockHint = VideoControls.Visibility == Visibility.Visible ? $"    {shortcuts[Shortcut.Lock]} 锁定" : "";
        PreviewHint.Text = $"{PreviewNavigationHint()}    {shortcuts[Shortcut.CloseCanvas]} / {shortcuts[Shortcut.Exit]} 退出{lockHint}";
    }

    private string PreviewNavigationHint()
    {
        var horizontal = $"{shortcuts[Shortcut.PreviewLeft]} / {shortcuts[Shortcut.PreviewRight]}";
        var vertical = $"{shortcuts[Shortcut.PreviewUp]} / {shortcuts[Shortcut.PreviewDown]}";
        return ComicReadingActive ? $"{horizontal} 翻页" : previewLayout.Mode switch
        {
            BrowseMode.List => $"{vertical} 切换媒体",
            BrowseMode.Gallery => $"{horizontal} 切换媒体",
            _ => $"{horizontal} / {vertical} 切换媒体"
        };
    }

    private void UpdateVideoShortcutTips()
    {
        var videoKeysActive = BrowsingVideoWork ? workVideoActive : previewVideoLocked;
        var seekContext = BrowsingVideoWork ? "，进度条未聚焦" : "";
        var playContext = BrowsingVideoWork ? "，视频画布或进度条" : "";
        ToolTipService.SetToolTip(VideoBack, videoKeysActive ? $"后退 15 秒（{shortcuts[BrowsingVideoWork ? Shortcut.WorkBack : Shortcut.Back]}{seekContext}）" : "后退 15 秒");
        ToolTipService.SetToolTip(PlayPause, videoKeysActive ? $"播放或暂停（{shortcuts[BrowsingVideoWork ? Shortcut.WorkPlay : Shortcut.Play]}{playContext}）" : "播放或暂停");
        ToolTipService.SetToolTip(VideoForward, videoKeysActive ? $"前进 15 秒（{shortcuts[BrowsingVideoWork ? Shortcut.WorkForward : Shortcut.Forward]}{seekContext}）" : "前进 15 秒");
    }

    private void UpdatePreviewNavigation()
    {
        var spread = CurrentComicSpread;
        UpdateDirection(PreviewLeft, NeighborLeft, BrowseDirection.Left);
        UpdateDirection(PreviewRight, NeighborRight, BrowseDirection.Right);
        UpdateDirection(PreviewUp, NeighborTop, BrowseDirection.Up);
        UpdateDirection(PreviewDown, NeighborBottom, BrowseDirection.Down);

        void UpdateDirection(Button button, Image neighbor, BrowseDirection direction)
        {
            var available = !musicLocked && !previewVideoLocked && PreviewDestination(direction, spread) is not null;
            button.Visibility = available ? Visibility.Visible : Visibility.Collapsed;
            neighbor.Visibility = available && musicPreview is null && spread is null ? Visibility.Visible : Visibility.Collapsed;
        }
    }

    private void TogglePlayback(object sender, RoutedEventArgs args) => ToggleVideo();

    private void ToggleVideo()
    {
        if (fallbackVideo is { } fallback)
        {
            ToggleFallbackVideo(fallback);
            return;
        }
        if (player is not { } active)
            return;
        if (!nativePausedByUser && active.PlaybackSession.PlaybackState == MediaPlaybackState.Playing)
        {
            nativePausedByUser = true;
            active.Pause();
            UpdateTime();
            return;
        }

        nativePausedByUser = false;
        if (deferredNativeVideoRecovery is { } recovery)
        {
            if (CanUpdatePreview(recovery.Generation))
                _ = RecoverSystemVideo(recovery.Media, recovery.Generation, recovery.Title, recovery.SystemError);
            return;
        }

        active.Play();
        UpdateTime();
    }

    private void SetPreviewSeekEnabled(bool enabled)
    {
        Timeline.IsEnabled = enabled;
        VideoBack.IsEnabled = VideoForward.IsEnabled = enabled;
    }

    private void SeekVideoBack(object sender, RoutedEventArgs args) => SeekVideoBy(-VideoSeekInterval);

    private void SeekVideoForward(object sender, RoutedEventArgs args) => SeekVideoBy(VideoSeekInterval);

    private void SeekVideoBy(int seconds)
    {
        var position = fallbackVideo?.Position ?? player?.PlaybackSession.Position;
        if (position is { } current)
            SeekVideoTo((timelineDraft ?? videoSeek.Target ?? current.TotalSeconds) + seconds);
    }

    private void Seek(object sender, Microsoft.UI.Xaml.Controls.Primitives.RangeBaseValueChangedEventArgs args)
    {
        if (settingPosition || !Timeline.IsEnabled)
            return;

        timelineDraft = args.NewValue;
        TimeLabel.Text = FormatTime(TimeSpan.FromSeconds(args.NewValue));
        if (timelinePointer is null)
            QueueTimelineSeek();
    }

    private void TimelinePointerPressed(object sender, PointerRoutedEventArgs args)
    {
        if (Timeline.IsEnabled && args.GetCurrentPoint(Timeline).Properties.IsLeftButtonPressed)
            timelinePointer = args.Pointer.PointerId;
    }

    private void TimelinePointerEnded(object sender, PointerRoutedEventArgs args)
    {
        if (timelinePointer != args.Pointer.PointerId)
            return;

        timelinePointer = null;
        QueueTimelineSeek();
    }

    private void TimelinePointerCanceled(object sender, PointerRoutedEventArgs args)
    {
        if (timelinePointer != args.Pointer.PointerId)
            return;

        timelinePointer = null;
        timelineDraft = null;
        timelineInputRevision++;
    }

    private void QueueTimelineSeek()
    {
        // A native slider can change value before its pressed or released event bubbles here.
        var revision = ++timelineInputRevision;
        DispatcherQueue.TryEnqueue(() =>
        {
            if (revision == timelineInputRevision && timelinePointer is null && timelineDraft is double target)
            {
                timelineDraft = null;
                SeekVideoTo(target);
            }
        });
    }

    private void SeekVideoTo(double seconds)
    {
        if (!Timeline.IsEnabled)
            return;

        var duration = fallbackVideo?.Duration ?? player?.PlaybackSession.NaturalDuration ?? TimeSpan.Zero;
        if (duration <= TimeSpan.Zero)
            return;

        timelineDraft = null;
        timelineInputRevision++;
        var target = Math.Clamp(seconds, 0, duration.TotalSeconds);
        DisplayVideoTime(target, duration);
        if (videoSeek.RequestPosition(target, SeekClock) is double first)
            SubmitVideoSeek(first);
    }

    private static double SeekClock => Environment.TickCount64 / 1000.0;

    private void SubmitVideoSeek(double seconds)
    {
        var position = TimeSpan.FromSeconds(seconds);
        if (fallbackVideo is { } fallback)
        {
            fallback.Seek(position);
        }
        else if (player is { } native)
        {
            native.PlaybackSession.Position = position;
        }
    }
}
