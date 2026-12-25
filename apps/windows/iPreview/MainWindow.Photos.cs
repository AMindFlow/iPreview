using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Windows.System;

namespace IPreview;

public sealed partial class MainWindow
{
    private bool photoLibraryOpen;

    private async void OpenPhotoLibrary(object sender, RoutedEventArgs args)
    {
        if (busy || catalog == null) return;
        photoLibraryOpen = true;
        SetBusy(true);
        try
        {
            var browser = new PhotoBrowser(Database, Root, media.Where(m => m.IsImage).ToList());
            await browser.Show();
            Reload();
        }
        catch (Exception error) when (LibraryBackupFailure(error)) { ShowNotice("照片分类", error.Message); }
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
    private readonly ContentDialog dialog;
    private readonly StackPanel body = new() { Spacing = 10 };
    private readonly TextBlock status = Note("");
    private readonly double height;
    private List<Photo> all = [];
    private List<PhotoChange> undo = [];
    private string date = "", place = "", tags = "", search = "";
    private PhotoPlace? nearby;
    private bool peopleMode;
    private long? personId;
    private int offset;
    private const int PageSize = 60;
    private CancellationTokenSource? scan;
    private bool working;
    private Action? back;

    public PhotoBrowser(Catalog db, FrameworkElement root, List<Media> images)
    {
        this.db = db;
        this.images = images;
        height = Math.Clamp(root.ActualHeight-210,280,760);
        var layout = Column(status,body);
        dialog = new ContentDialog
        {
            XamlRoot = root.XamlRoot, RequestedTheme = root.RequestedTheme, CloseButtonText = "关闭",
            Content = new ScrollViewer { Content = layout, MaxHeight=height, Width=Math.Clamp(root.ActualWidth-125,340,900),
                HorizontalScrollMode=ScrollMode.Enabled, HorizontalScrollBarVisibility=ScrollBarVisibility.Auto }
        };
        dialog.Resources["ContentDialogMaxWidth"] = 1000d;
        dialog.Closing += (_, e) =>
        {
            if (working) { e.Cancel = true; scan?.Cancel(); }
            else if (back != null) { e.Cancel = true; back(); }
        };
        dialog.Opened += async (_,_) => await Run(() => Load(true));
    }

    internal async Task Show() => await dialog.ShowWithShortcutTipsAsync();

    private static TextBlock Note(string text) => new() { Text=text, TextWrapping=TextWrapping.Wrap, IsTextSelectionEnabled=true };
    private static TextBox Input(string title,string text="",double width=200) =>
        new() { Header=title,Text=text, Width=width, HorizontalAlignment=HorizontalAlignment.Left };
    private static StackPanel Column(params UIElement[] children)
    {
        var panel = new StackPanel { Spacing=8 };
        foreach (var child in children) panel.Children.Add(child);
        return panel;
    }
    private static StackPanel Row(params UIElement[] children)
    {
        var panel = Column(children);
        panel.Orientation = Orientation.Horizontal;
        return panel;
    }
    private static ComboBox Menu(string label, string[] items) => new()
        { Header=label,ItemsSource=items,SelectedIndex=0,MinWidth=156 };

    private void Page(string title,Action? previous,params UIElement[] elements)
    {
        dialog.Title = title;
        back = previous;
        dialog.CloseButtonText = previous == null ? "关闭" : "返回";
        status.Text = "";
        body.Children.Clear();
        foreach (var element in elements) body.Children.Add(element);
        ((ScrollViewer)dialog.Content).ChangeView(0,0,null,true);
    }

    private async Task Run(Func<Task> action)
    {
        if (working) return;
        working = true;
        body.IsHitTestVisible=false;
        try { await action(); }
        catch (Exception e) when (e is IOException or InvalidDataException or UnauthorizedAccessException or
            InvalidOperationException or FormatException or ArgumentException or System.Runtime.InteropServices.COMException or
            System.Text.Json.JsonException or HttpRequestException or TimeoutException or OperationCanceledException or
            System.Text.RegularExpressions.RegexMatchTimeoutException or NotSupportedException)
        { status.Text = e is OperationCanceledException ? "操作已取消或超时。" : e.Message; }
        finally { working=false; body.IsHitTestVisible=true; }
    }
    private Button ButtonFor(string text,Func<Task> action)
    {
        var button = new Button { Content=text, VerticalAlignment=VerticalAlignment.Bottom };
        button.Click += async (_,_) => await Run(action);
        return button;
    }
    private Button ButtonFor(string text,Action action) => ButtonFor(text,() => { action(); return Task.CompletedTask; });

    private async Task Load(bool analyze)
    {
        using var cancellation = new CancellationTokenSource();
        scan = cancellation;
        Page(peopleMode ? "人物" : "照片分类",null,new ProgressBar { IsIndeterminate=true });
        dialog.CloseButtonText = "停止扫描";
        status.Text = $"正在核对 {images.Count} 张照片…";
        int failed=0;
        try
        {
            var token = cancellation.Token;
            all = await Task.Run(() => db.IndexPhotos(images,PhotoVision.Read,token));
            if (analyze)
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
                            var (labels,faces) = await vision.Analyze(photo.Media);
                            db.CacheAnalysis(photo,labels,faces,known,peopleMode && !scanned.ContainsKey(photo.Media.Id),0.82);
                        }
                        catch (Exception e) when (e is IOException or UnauthorizedAccessException or ArgumentException or
                            System.Runtime.InteropServices.COMException or NotSupportedException) { failed++; }
                        ((IProgress<int>)progress).Report(++n);
                    }
                });
                if (pending.Count > 0) all = await Task.Run(() => db.IndexPhotos(images,PhotoVision.Read,default));
            }
        }
        catch (OperationCanceledException) when (cancellation.IsCancellationRequested) { }
        finally { scan = null; dialog.CloseButtonText="关闭"; }
        Browse();
        if (failed > 0) status.Text = $"{failed} 张未完成本机识别，已保留库内修正。";
        if (cancellation.IsCancellationRequested) status.Text = "已停止。再次打开会继续扫描。";
    }

    private static string[] Labels(string s) => s.Split([',','，','、',';','；'],StringSplitOptions.TrimEntries|StringSplitOptions.RemoveEmptyEntries);
    private static Image Thumbnail(Photo photo,int size)
    {
        var image = new Image { Width=size, Height=size, Stretch=Stretch.Uniform };
        if (photo.Stamp != null)
        {
            try { image.Source=new BitmapImage { DecodePixelWidth=size*2, UriSource=new Uri(MediaFiles.OpenPath(photo.Media)) }; }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException or UriFormatException)
            { AutomationProperties.SetName(image,"照片不可用"); }
        }
        return image;
    }

    private void Browse()
    {
        var people = peopleMode ? db.People().Where(p => p.ToString().Contains(search,StringComparison.OrdinalIgnoreCase)).ToList() : [];
        var person = people.FirstOrDefault(p => p.Id==personId) ?? people.FirstOrDefault();
        personId = person?.Id;
        var faces = person?.Faces.ToDictionary(f => f.MediaId);
        var results = all.Where(p => peopleMode ? faces?.ContainsKey(p.Media.Id)==true :
            p.Fields.Matches(date,place,Labels(tags),nearby)).OrderByDescending(p=>p.Fields.Taken).ThenBy(p=>p.Media.Id).ToList();
        offset = offset >= results.Count ? 0 : Math.Max(offset,0);
        var list = new ListView { SelectionMode=ListViewSelectionMode.Multiple, Height=Math.Max(180,height-270) };
        AutomationProperties.SetName(list,"分类结果");
        var count = Note("");
        bool everything = false;
        List<Photo> Selection() => everything ? results :
            list.SelectedItems.Cast<ListViewItem>().Select(item => (Photo)item.Tag).ToList();
        void Counts() => count.Text = $"{results.Count} / {all.Count} 张　已选 {Selection().Count} 张　" +
            (results.Count == 0 ? "" : $"第 {offset/PageSize+1} / {(results.Count+PageSize-1)/PageSize} 页");
        list.SelectionChanged += (_,_) => { everything=false; Counts(); };
        for (int i=offset; i<Math.Min(results.Count,offset+PageSize);i++)
        {
            int index=i;
            var photo = results[index];
            var text = Note(photo.Media.FileName + (photo.Stamp==null ? " · 离线" : "") + "\n" + photo.Fields);
            text.IsTextSelectionEnabled = false;
            text.MaxLines = 4;
            text.Width = 440;
            var line = Row(Thumbnail(photo,68),text,ButtonFor("预览",()=>Preview(results,index)));
            if (!peopleMode && photo.Fields.Location.Latitude != null)
                line.Children.Add(ButtonFor("附近 1 公里",()=> { nearby=photo.Fields.Location; place=""; offset=0; Browse(); }));
            if (faces?.TryGetValue(photo.Media.Id,out var face)==true)
                line.Children.Add(Note($"面孔中心\n{face.Box.X+face.Box.Width/2:P0} 横\n{face.Box.Y+face.Box.Height/2:P0} 纵"));
            list.Items.Add(new ListViewItem { Tag=photo, Content=line });
        }
        Counts();
        var mode = ButtonFor(peopleMode ? "全部照片" : "人物",async () =>
        {
            peopleMode=!peopleMode; offset=0; await Load(peopleMode);
        });
        var toolbar = Row(mode);
        if (peopleMode) PeopleTools(toolbar,people,person,Selection);
        else
        {
            var d=Input("拍摄日期",date,150); d.PlaceholderText="年 / 年-月 / 未知日期";
            var l=Input("地名",place,140); l.PlaceholderText="地名或未知地点";
            var t=Input("标签（同时匹配）",tags); t.PlaceholderText="逗号分隔";
            toolbar.Children.Add(Row(d,l,t,ButtonFor("筛选",()=> {date=d.Text.Trim(); place=l.Text.Trim(); tags=t.Text; offset=0; Browse();}),
                ButtonFor("清除",()=>{date=place=tags=""; nearby=null; offset=0; Browse();})));
        }
        var actions = Row(ButtonFor("全选结果",()=>{ list.SelectAll(); everything=true; Counts(); }),
            ButtonFor("修正所选",()=>Editor(Selection())),
            ButtonFor("从当前结果创建合集",()=>Album(results)),
            ButtonFor("撤销上批修正",async () =>
            {
                if (undo.Count==0) throw new IOException("本次窗口没有可撤销的修正。");
                await Task.Run(()=>db.SavePhotos(undo));
                undo.Clear();
                await Load(false);
                status.Text="已撤销库内修正，原文件未改动。";
            }));
        if (offset>0) actions.Children.Add(ButtonFor("上一页",()=>{offset-=PageSize; Browse();}));
        if (offset+PageSize<results.Count) actions.Children.Add(ButtonFor("下一页",()=>{offset+=PageSize; Browse();}));
        Page(peopleMode ? "人物" : "照片分类",null,toolbar,actions,count,list);
        if (nearby!=null && !peopleMode) status.Text="附近 1 公里 · "+nearby;
        if (peopleMode && people.Count==0) status.Text="未找到匹配的人物。";
    }

    private void Album(List<Photo> results)
    {
        var name=Input("合集名称","",350);
        Page("从当前结果创建合集",Browse,Note($"保留当前 {results.Count} 张的引用，后续不会自动加入新照片。"),name,
            ButtonFor("创建",()=> { db.PhotoAlbum(name.Text,results); Browse(); status.Text="合集已创建。"; }));
    }

    private void Preview(List<Photo> photos,int index)
    {
        var photo=photos[index];
        var image=Thumbnail(photo,(int)Math.Max(180,height-200));
        var info=Note(photo.Media.DisplayPath+"\n"+photo.Fields);
        if (photo.Stamp!=null)
            info.Text+="\n文件修改时间　"+File.GetLastWriteTime(MediaFiles.OpenPath(photo.Media)).ToString("g");
        var buttons=Row(ButtonFor("返回列表",Browse));
        void Step(int delta)
        {
            int next=index+delta;
            if (next>=0 && next<photos.Count) Preview(photos,next);
        }
        if (index>0) buttons.Children.Add(ButtonFor("上一张",()=>Step(-1)));
        if (index+1<photos.Count) buttons.Children.Add(ButtonFor("下一张",()=>Step(1)));
        buttons.KeyDown+=(_,e)=>
        {
            if (e.Key is VirtualKey.Left or VirtualKey.Right)
            { e.Handled=true; Step(e.Key==VirtualKey.Left ? -1 : 1); }
        };
        Page($"预览　{index+1} / {photos.Count}",Browse,buttons,image,info);
        ((Button)buttons.Children[0]).Focus(FocusState.Programmatic);
    }
}
