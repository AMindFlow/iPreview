using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Windows.System;
using Windows.Foundation;

namespace IPreview;

public sealed partial class MainWindow
{
    private bool photoLibraryOpen;

    private async Task ShowPhotos(PhotoRecommendation? group, List<Media>? selection = null)
    {
        if (busy || catalog == null) return;
        CollapseRecommendations();
        photoLibraryOpen = true;
        SetBusy(true);
        try
        {
            var browser = new PhotoBrowser(Database, Root, selection ?? media.Where(m => m.IsImage).ToList(),
                group, albums, selection != null, args => Resolve(args, ShortcutScene.Library) == Shortcut.Metadata);
            await browser.Show();
            if (browser.SavedAlbum is long id)
                Reload(destination: new Navigation("", Album: id));
        }
        catch (Exception error) when (LibraryBackupFailure(error)) { ShowNotice("全部照片", error.Message); }
        finally
        {
            photoLibraryOpen = false;
            SetBusy(false);
            CheckAutomaticBackup();
        }
    }
}

internal sealed partial class PhotoBrowser
{
    private readonly Catalog db;
    private readonly List<Media> images;
    private readonly List<Album> albums;
    private readonly PhotoRecommendation? group;
    private readonly bool editingDirectly;
    private readonly Func<KeyRoutedEventArgs, bool> metadataKey;
    private HashSet<long>? members;
    private string draftName;
    private bool adding;
    private long? currentPhoto;
    internal long? SavedAlbum { get; private set; }
    private readonly ContentDialog dialog;
    private readonly StackPanel body = new() { Spacing = 10 };
    private readonly TextBlock status = Note("");
    private readonly double height, width;
    private List<Photo> all = [];
    private List<PhotoChange> undo = [];
    private string date = "", place = "", tags = "", search = "";
    private PhotoPlace? nearby;
    private readonly HashSet<string> selectedTags = [];
    private bool peopleMode;
    private long? personId;
    private int offset;
    private const int PageSize = 60;
    private CancellationTokenSource? scan;
    private bool working;
    private Action? back;

    public PhotoBrowser(Catalog db, FrameworkElement root, List<Media> images,
        PhotoRecommendation? group, List<Album> albums, bool editingDirectly, Func<KeyRoutedEventArgs, bool> metadataKey)
    {
        this.db = db;
        this.images = images;
        this.albums = albums;
        this.group = group;
        this.editingDirectly = editingDirectly;
        this.metadataKey = metadataKey;
        members = group == null ? null : [.. group.Members];
        draftName = group?.Name ?? "";
        height = Math.Clamp(root.ActualHeight - 210, 280, 760);
        width = Math.Clamp(root.ActualWidth - 125, 320, 900);
        status.Visibility = Visibility.Collapsed;
        status.RegisterPropertyChangedCallback(TextBlock.TextProperty, (_, _) =>
            status.Visibility = string.IsNullOrEmpty(status.Text) ? Visibility.Collapsed : Visibility.Visible);
        var layout = Column(status, body);
        dialog = new ContentDialog
        {
            XamlRoot = root.XamlRoot,
            RequestedTheme = root.RequestedTheme,
            CloseButtonText = "关闭",
            Content = new ScrollViewer
            {
                Content = layout,
                MaxHeight = height,
                Width = width,
                HorizontalScrollMode = ScrollMode.Disabled,
                HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled
            }
        };
        dialog.Resources["ContentDialogMaxWidth"] = 1000d;
        dialog.Closing += (_, e) =>
        {
            if (working) { e.Cancel = true; scan?.Cancel(); }
            else if (back != null) { e.Cancel = true; back(); }
        };
        dialog.Opened += async (_, _) => await Run(async () =>
        {
            await Load(!editingDirectly);
            if (editingDirectly) Editor(all);
        });
    }

    internal async Task Show() => await dialog.ShowWithShortcutTipsAsync();

    private static TextBlock Note(string text) => new() { Text = text, TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true };
    private TextBox Input(string title, string text = "", double width = 200) =>
        new() { Header = title, Text = text, Width = Math.Min(width, this.width - 12), HorizontalAlignment = HorizontalAlignment.Left };
    private static StackPanel Column(params UIElement[] children)
    {
        var panel = new StackPanel { Spacing = 8 };
        foreach (var child in children) panel.Children.Add(child);
        return panel;
    }
    private static Panel Row(params UIElement[] children)
    {
        var row = new PhotoRow();
        foreach (var child in children) row.Children.Add(child);
        return row;
    }

    private static ComboBox Menu(string label, string[] items) => new()
    { Header = label, ItemsSource = items, SelectedIndex = 0, MinWidth = 156 };

    private void Page(string title, Action? previous, params UIElement[] elements)
    {
        dialog.Title = title;
        back = previous;
        dialog.CloseButtonText = previous == null ? "关闭" : "返回";
        status.Text = "";
        body.Children.Clear();
        foreach (var element in elements) body.Children.Add(element);
        ((ScrollViewer)dialog.Content).ChangeView(0, 0, null, true);
    }

    private async Task Run(Func<Task> action)
    {
        if (working) return;
        working = true;
        body.IsHitTestVisible = false;
        try { await action(); }
        catch (Exception e) when (e is IOException or InvalidDataException or UnauthorizedAccessException or
            InvalidOperationException or FormatException or ArgumentException or System.Runtime.InteropServices.COMException or
            System.Text.Json.JsonException or HttpRequestException or TimeoutException or OperationCanceledException or
            System.Text.RegularExpressions.RegexMatchTimeoutException or NotSupportedException)
        { status.Text = e is OperationCanceledException ? "操作已取消或超时。" : e.Message; }
        finally { working = false; body.IsHitTestVisible = true; }
    }
    private Button ButtonFor(string text, Func<Task> action)
    {
        var button = new Button { Content = text, VerticalAlignment = VerticalAlignment.Bottom };
        button.Click += async (_, _) => await Run(action);
        return button;
    }
    private Button ButtonFor(string text, Action action) => ButtonFor(text, () => { action(); return Task.CompletedTask; });

    private async Task Load(bool analyze)
    {
        using var cancellation = new CancellationTokenSource();
        scan = cancellation;
        Page(editingDirectly ? "照片信息" : peopleMode ? "人物" : "全部照片", null, new ProgressBar { IsIndeterminate = true });
        dialog.CloseButtonText = "停止扫描";
        status.Text = $"正在核对 {images.Count} 张照片…";
        int failed = 0;
        try
        {
            var token = cancellation.Token;
            all = await Task.Run(() => db.IndexPhotos(images, PhotoVision.Read, token));
            bool canGroup = Windows.Media.FaceAnalysis.FaceDetector.IsSupported;
            if (analyze && (!peopleMode || canGroup))
            {
                var scanned = db.ScannedFaces();
                var pending = all.Where(p => p.Cache != null && p.Stamp != null &&
                    (!p.Cache.Analyzed || (peopleMode && scanned.GetValueOrDefault(p.Media.Id) != p.Stamp))).ToList();
                var progress = new Progress<int>(n => { if (scan == cancellation) status.Text = $"正在本机分析 {n} / {pending.Count}，可停止并稍后继续。"; });
                await Task.Run(async () =>
                {
                    var vision = new PhotoVision();
                    var known = peopleMode ? db.FaceFeatures() : [];
                    int n = 0;
                    foreach (var photo in pending)
                    {
                        if (token.IsCancellationRequested) break;
                        try
                        {
                            var (labels, faces) = await vision.Analyze(photo.Media, peopleMode);
                            db.CacheAnalysis(photo, labels, faces, known, peopleMode && !scanned.ContainsKey(photo.Media.Id), 0.58);
                        }
                        catch (Exception e) when (e is IOException or UnauthorizedAccessException or ArgumentException or
                            System.Runtime.InteropServices.COMException or NotSupportedException)
                        { failed++; }
                        ((IProgress<int>)progress).Report(++n);
                    }
                });
                if (pending.Count > 0) all = await Task.Run(() => db.IndexPhotos(images, PhotoVision.Read, default));
            }
        }
        catch (OperationCanceledException) when (cancellation.IsCancellationRequested) { }
        finally { scan = null; dialog.CloseButtonText = "关闭"; }
        if (editingDirectly) return;
        Browse();
        if (failed > 0) status.Text = $"{failed} 张未完成本机识别，已保留库内修正。";
        if (cancellation.IsCancellationRequested) status.Text = "已停止。再次打开会继续扫描。";
    }

    private static string[] Labels(string s) => s.Split([',', '，', '、', ';', '；'], StringSplitOptions.TrimEntries | StringSplitOptions.RemoveEmptyEntries);
    private static Image Thumbnail(Photo photo, int size)
    {
        var image = new Image { Width = size, Height = size, Stretch = Stretch.Uniform };
        if (photo.Stamp != null)
        {
            try { image.Source = new BitmapImage { DecodePixelWidth = size * 2, UriSource = new Uri(MediaFiles.OpenPath(photo.Media)) }; }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException or UriFormatException)
            { AutomationProperties.SetName(image, "照片不可用"); }
        }
        return image;
    }

    private void ClearGroupFilters()
    {
        date = place = "";
        nearby = null;
        selectedTags.Clear();
        offset = 0;
    }

    private void GroupFilters(Panel toolbar, RecommendationFilter options)
    {
        void FilterMenu(string title, string label, IEnumerable<string> choices, Action<string> apply, bool multi = false)
        {
            var menu = new MenuFlyout();
            void Add(string value)
            {
                var item = multi && value != ""
                    ? new ToggleMenuFlyoutItem { IsChecked = selectedTags.Contains(value) }
                    : new MenuFlyoutItem();
                item.Text = value == "" ? title : value;
                item.Click += (_, _) => { apply(value); offset = 0; Browse(); };
                menu.Items.Add(item);
            }
            Add("");
            foreach (var choice in choices) Add(choice);
            toolbar.Children.Add(new DropDownButton
            {
                Content = label.Length == 0 ? title : label, Flyout = menu, MaxWidth = Math.Min(200, width - 12),
                IsEnabled = menu.Items.Count > 1 || label.Length > 0
            });
        }
        FilterMenu("全部日期", date, options.Dates.Reverse(), value => date = value);
        FilterMenu("全部地点", nearby == null ? place : "附近 1 公里", options.Places, value => { place = value; nearby = null; });
        FilterMenu("全部标签", string.Join(" + ", selectedTags), options.Tags.Union(selectedTags), value =>
        {
            if (value == "") selectedTags.Clear();
            else if (!selectedTags.Remove(value)) selectedTags.Add(value);
        }, true);
        toolbar.Children.Add(ButtonFor("清除筛选", () => { ClearGroupFilters(); Browse(); }));
    }

    private async Task UndoChanges()
    {
        if (undo.Count == 0) throw new IOException("本次窗口没有可撤销的修正。");
        await Task.Run(() => db.SavePhotos(undo));
        undo.Clear();
        if (members != null) ClearGroupFilters();
        await Load(false);
        if (editingDirectly) Editor(all);
        status.Text = "已撤销库内修正，原文件未改动。";
    }

    private void Browse()
    {
        var people = peopleMode ? db.People().Where(p => p.ToString().Contains(search, StringComparison.OrdinalIgnoreCase)).ToList() : [];
        var person = people.FirstOrDefault(p => p.Id == personId) ?? people.FirstOrDefault();
        personId = person?.Id;
        var faces = person?.Faces.ToDictionary(f => f.MediaId);
        var options = members == null ? null : new RecommendationFilter(all, members, adding, date, place, selectedTags, nearby);
        var labels = Labels(tags);
        var filtered = options?.Results ?? all.Where(p => peopleMode ? faces?.ContainsKey(p.Media.Id) == true :
            p.Fields.Matches(date, place, labels, nearby));
        var results = filtered.OrderByDescending(p => p.Fields.Taken).ThenBy(p => p.Media.Id).ToList();
        offset = offset >= results.Count ? 0 : Math.Max(offset, 0);
        var list = new ListView { SelectionMode = ListViewSelectionMode.Multiple, HorizontalContentAlignment = HorizontalAlignment.Stretch };
        AutomationProperties.SetName(list, "分类结果");
        var count = Note("");
        bool everything = false;
        List<Photo> Selection() => everything ? results :
            list.SelectedItems.Cast<ListViewItem>().Select(item => (Photo)item.Tag).ToList();
        void Counts() => count.Text = $"{results.Count} / {options?.Total ?? all.Count} 张　已选 {Selection().Count} 张　" +
            (results.Count == 0 ? "" : $"第 {offset / PageSize + 1} / {(results.Count + PageSize - 1) / PageSize} 页");
        list.SelectionChanged += (_, _) => { everything = false; Counts(); };
        list.PreviewKeyDown += async (_, e) =>
        {
            if (metadataKey(e))
            {
                e.Handled = true;
                if (!e.KeyStatus.WasKeyDown) await Run(() => { Editor(Selection()); return Task.CompletedTask; });
                return;
            }
            if (e.Key != VirtualKey.Space || working || results.Count == 0) return;
            e.Handled = true;
            if (e.KeyStatus.WasKeyDown) return;
            var index = list.SelectedIndex;
            if (FocusManager.GetFocusedElement(dialog.XamlRoot) is ListViewItem focused && list.IndexFromContainer(focused) >= 0)
                index = list.IndexFromContainer(focused);
            Preview(results, offset + Math.Max(0, index));
        };
        for (int i = offset; i < Math.Min(results.Count, offset + PageSize); i++)
        {
            int index = i;
            var photo = results[index];
            var text = Note(photo.Media.FileName + (photo.Stamp == null ? " · 离线" : "") + "\n" + photo.Fields);
            text.IsTextSelectionEnabled = false;
            text.MaxLines = 4;
            text.Width = Math.Clamp(width - 330, 160, 440);
            var image = Thumbnail(photo, 68);
            var line = Row(image, text);
            image.DoubleTapped += (_, e) =>
            {
                e.Handled = true;
                if (!working) Preview(results, index);
            };
            line.MaxWidth = width - 80;
            if (!peopleMode && photo.Fields.Location.Latitude != null)
                line.Children.Add(ButtonFor("附近 1 公里", () => { nearby = photo.Fields.Location; place = ""; offset = 0; Browse(); }));
            if (faces?.TryGetValue(photo.Media.Id, out var face) == true)
            {
                var mark = new Border
                {
                    BorderBrush = new SolidColorBrush(Windows.UI.Color.FromArgb(255, 255, 215, 0)),
                    BorderThickness = new Thickness(2),
                    HorizontalAlignment = HorizontalAlignment.Left,
                    VerticalAlignment = VerticalAlignment.Top,
                    Visibility = Visibility.Collapsed
                };
                image.ImageOpened += (_, _) =>
                {
                    if (image.Source is not BitmapImage bitmap || bitmap.PixelWidth <= 0 || bitmap.PixelHeight <= 0) return;
                    double scale = 68.0 / Math.Max(bitmap.PixelWidth, bitmap.PixelHeight);
                    double w = bitmap.PixelWidth * scale, h = bitmap.PixelHeight * scale;
                    mark.Width = face.Box.Width * w;
                    mark.Height = face.Box.Height * h;
                    mark.Margin = new Thickness((68 - w) / 2 + w * face.Box.X, (68 - h) / 2 + h * face.Box.Y, 0, 0);
                    mark.Visibility = Visibility.Visible;
                };
                line.Children.RemoveAt(0);
                line.Children.Insert(0, new Grid { Width = 68, Height = 68, Children = { image, mark } });
            }
            list.Items.Add(new ListViewItem { Tag = photo, Content = line });
        }
        if (currentPhoto is long previous)
        {
            var target = list.Items.OfType<ListViewItem>().FirstOrDefault(row => ((Photo)row.Tag).Media.Id == previous);
            if (target != null)
            {
                list.SelectedItem = target;
                list.Loaded += (_, _) => list.DispatcherQueue.TryEnqueue(() =>
                {
                    if (!list.IsLoaded) return;
                    list.ScrollIntoView(target);
                    list.UpdateLayout();
                    target.Focus(FocusState.Keyboard);
                });
            }
            currentPhoto = null;
        }
        Counts();
        var mode = ButtonFor(peopleMode ? "全部照片" : "人物", async () =>
        {
            peopleMode = !peopleMode; offset = 0; await Load(peopleMode);
        });
        var toolbar = group == null && !editingDirectly ? Row(mode) : Row();
        if (peopleMode) PeopleTools(toolbar, people, person, Selection);
        else if (options != null) GroupFilters(toolbar, options);
        else
        {
            var d = Input("拍摄日期", date, 150); d.PlaceholderText = "年 / 年-月 / 未知日期";
            var l = Input("地名", place, 140); l.PlaceholderText = "地名或未知地点";
            var t = Input("标签（同时匹配）", tags); t.PlaceholderText = "逗号分隔";
            var apply = ButtonFor("筛选", () => { date = d.Text.Trim(); place = l.Text.Trim(); tags = t.Text; offset = 0; Browse(); });
            if (width < 740)
                toolbar.Children.Add(ButtonFor("日期、地点与标签…", () => Page("筛选照片", Browse, d, l, t, apply)));
            else
                foreach (var field in new UIElement[] { d, l, t, apply }) toolbar.Children.Add(field);
            toolbar.Children.Add(ButtonFor("清除", () => { date = place = tags = ""; nearby = null; offset = 0; Browse(); }));
        }
        var actions = Row(ButtonFor("全选结果", () => { list.SelectAll(); everything = true; Counts(); }),
            ButtonFor("修正所选", () => Editor(Selection())),
            ButtonFor("撤销上批修正", UndoChanges));
        if (!adding && !editingDirectly)
        {
            actions.Children.Add(ButtonFor("从当前结果创建合集", () => Album(results)));
            if (albums.Count > 0) actions.Children.Add(ButtonFor("并入合集…", () => Merge(results)));
        }
        if (offset > 0) actions.Children.Add(ButtonFor("上一页", () => { offset -= PageSize; Browse(); }));
        if (offset + PageSize < results.Count) actions.Children.Add(ButtonFor("下一页", () => { offset += PageSize; Browse(); }));
        if (group != null)
        {
            void ChangeMode(bool add)
            {
                adding = add;
                ClearGroupFilters();
                Browse();
            }
            var name = Input("合集名称", draftName, 225);
            name.TextChanged += (_, _) => draftName = name.Text;
            var draft = adding
                ? Row(ButtonFor("取消添加", () => ChangeMode(false)), ButtonFor("添加所选", () =>
                {
                    members!.UnionWith(Selection().Select(p => p.Media.Id));
                    ChangeMode(false);
                }))
                : Row(name, ButtonFor("添加照片…", () => ChangeMode(true)), ButtonFor("移出推荐", () =>
                {
                    members!.ExceptWith(Selection().Select(p => p.Media.Id));
                    ClearGroupFilters();
                    Browse();
                }), ButtonFor("重置", () =>
                {
                    members = [.. group.Members];
                    draftName = group.Name;
                    ChangeMode(false);
                }));
            Page($"✦ 推荐合集 · {group.Dimension}", null, draft,
                Note(adding ? "选择要补入的照片。" : "仅调整本次推荐，关闭时丢弃未建合集的成员调整。"),
                toolbar, actions, count, list);
        }
        else Page(peopleMode ? "人物" : editingDirectly ? "照片信息" : "全部照片", null, toolbar, actions, count, list);
        if (!peopleMode)
            status.Text = string.Join("  ·  ", new[] { date, place, options == null ? tags : string.Join(" + ", selectedTags), nearby == null ? "" : "附近 1 公里 · " + nearby }.Where(s => s != ""));
        if (peopleMode && people.Count == 0) status.Text = "未找到匹配的人物。";
        if (peopleMode && !Windows.Media.FaceAnalysis.FaceDetector.IsSupported)
            status.Text = "此设备不支持系统人脸检测，仅可查看已有分组。";
    }

    private void Album(List<Photo> results)
    {
        var name = Input("合集名称", draftName, 350);
        Page("从当前结果创建合集", Browse, Note($"保留当前 {results.Count} 张的引用，后续不会自动加入新照片。"), name,
            ButtonFor("创建", () => FinishAlbum(db.PhotoAlbum(name.Text, results))));
    }

    private void Merge(List<Photo> results)
    {
        if (results.Count == 0) throw new IOException("当前结果为空。");
        var target = Menu("目标合集", albums.Select(a => a.Name).ToArray());
        Page("并入已有合集", Browse, target, Note($"将当前结果的 {results.Count} 张照片加入目标合集，已有成员不会重复添加。"),
            ButtonFor("确认并入", () =>
            {
                var album = albums[target.SelectedIndex];
                db.AppendToAlbum(album.Id, results.Select(p => p.Media.Id).ToList());
                FinishAlbum(album.Id);
            }));
    }

    private void FinishAlbum(long id)
    {
        SavedAlbum = id;
        back = null;
        working = false;
        dialog.Hide();
    }

    private void Preview(List<Photo> photos, int index)
    {
        var photo = photos[index];
        var image = Thumbnail(photo, (int)Math.Min(width - 20, Math.Max(180, height - 200)));
        var info = Note(photo.Media.DisplayPath + "\n" + photo.Fields);
        if (photo.Stamp != null)
            info.Text += "\n文件修改时间　" + File.GetLastWriteTime(MediaFiles.OpenPath(photo.Media)).ToString("g");
        currentPhoto = photo.Media.Id;
        offset = index / PageSize * PageSize;
        var buttons = Row(ButtonFor("返回列表", Browse));
        void Step(int delta)
        {
            int next = index + delta;
            if (next >= 0 && next < photos.Count) Preview(photos, next);
        }
        if (index > 0) buttons.Children.Add(ButtonFor("上一张", () => Step(-1)));
        if (index + 1 < photos.Count) buttons.Children.Add(ButtonFor("下一张", () => Step(1)));
        buttons.PreviewKeyDown += (_, e) =>
        {
            if (metadataKey(e))
            {
                e.Handled = true;
                if (!e.KeyStatus.WasKeyDown && !working) Editor([photo], () => Preview(photos, index));
                return;
            }
            if (e.Key is VirtualKey.Space or VirtualKey.Escape)
            {
                e.Handled = true;
                if (!e.KeyStatus.WasKeyDown) Browse();
                return;
            }
            if (e.Key is VirtualKey.Left or VirtualKey.Right)
            { e.Handled = true; Step(e.Key == VirtualKey.Left ? -1 : 1); }
        };
        buttons.Loaded += (_, _) => buttons.DispatcherQueue.TryEnqueue(() =>
        {
            if (buttons.IsLoaded) ((Button)buttons.Children[0]).Focus(FocusState.Programmatic);
        });
        Page($"预览　{index + 1} / {photos.Count}", Browse, buttons, image, info);
    }
}

// Wrap related controls at the actual dialog width, including high-DPI windows.
internal sealed partial class PhotoRow : Panel
{
    protected override Size MeasureOverride(Size availableSize) => LayoutRow(availableSize.Width, false);
    protected override Size ArrangeOverride(Size finalSize)
    {
        LayoutRow(finalSize.Width, true);
        return finalSize;
    }

    private Size LayoutRow(double width, bool arrange)
    {
        double x = 0, y = 0, height = 0, right = 0;
        foreach (var child in Children)
        {
            if (!arrange) child.Measure(new Size(width, double.PositiveInfinity));
            var size = child.DesiredSize;
            if (x > 0 && x + size.Width > width)
            {
                x = 0;
                y += height + 8;
                height = 0;
            }
            if (arrange) child.Arrange(new Rect(x, y, size.Width, size.Height));
            right = Math.Max(right, x + size.Width);
            x += size.Width + 8;
            height = Math.Max(height, size.Height);
        }
        return new Size(Math.Min(width, right), y + height);
    }
}
