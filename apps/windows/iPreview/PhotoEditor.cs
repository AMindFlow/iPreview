using System.Globalization;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Windows.System;

namespace IPreview;

internal sealed partial class PhotoBrowser
{
    private void PeopleTools(Panel toolbar, List<PhotoPerson> people, PhotoPerson? person, Func<List<Photo>> selection)
    {
        var query = Input("姓名或编号", search, 130);
        toolbar.Children.Add(Row(query, ButtonFor("搜索", () => { search = query.Text.Trim(); offset = 0; Browse(); })));
        if (person == null) return;
        var picker = new ComboBox { Header = "人物", ItemsSource = people, SelectedItem = person, Width = 180 };
        picker.SelectionChanged += (_, _) =>
        {
            if (picker.SelectedItem is PhotoPerson p && p.Id != personId)
            { personId = p.Id; offset = 0; Browse(); }
        };
        toolbar.Children.Add(picker);
        toolbar.Children.Add(ButtonFor("命名", () =>
        {
            var name = Input("姓名（留空恢复编号）", person.Name, 280);
            Page("命名人物", Browse, name, ButtonFor("保存", () =>
            { db.NamePerson(person.Id, name.Text); search = ""; Browse(); }));
        }));
        toolbar.Children.Add(ButtonFor("拆出所选", () =>
        {
            var ids = selection().Select(p => p.Media.Id).ToHashSet();
            var faces = person.Faces.Where(f => ids.Contains(f.MediaId)).Select(f => f.Id).ToArray();
            Page("拆分人物", Browse, Note($"只将所选 {faces.Length} 张中属于 {person} 的面孔移入新组。"),
                ButtonFor("确认拆出", () => { db.SplitPerson(person, faces); Browse(); }));
        }));
        toolbar.Children.Add(ButtonFor("合并", () =>
        {
            var other = new ComboBox { Header = "要并入的人物", ItemsSource = db.People().Where(p => p.Id != person.Id).ToList(), Width = 300 };
            Page("合并人物", Browse, Note($"将另一组并入 {person}，保留当前组名称。"), other,
                ButtonFor("确认合并", () =>
                {
                    if (other.SelectedItem is not PhotoPerson selected) throw new IOException("请选择要合并的人物。");
                    db.MergePeople(person.Id, selected.Id); Browse();
                }));
        }));
    }

    private void Editor(List<Photo> selected, Action? returnToPreview = null)
    {
        if (selected.Count == 0) throw new IOException("请先选择照片。");
        var first = selected[0];
        bool single = selected.Count == 1;
        var time = Menu("拍摄时间", ["不变", "仅补缺失日期", "设置或清空", "统一偏移（分钟）"]);
        var value = Input("yyyy-MM-dd 或 yyyy-MM-dd HH:mm:ss ±HH:mm", "", 390);
        time.SelectionChanged += (_, _) =>
        {
            value.Header = time.SelectedIndex == 3 ? "偏移分钟数（可为负数）" : "yyyy-MM-dd 或 yyyy-MM-dd HH:mm:ss ±HH:mm";
            value.Text = time.SelectedIndex == 2 && single ? first.Fields.Taken : "";
        };
        var changePlace = new CheckBox { Content = "修正地点" };
        var fill = new CheckBox { Content = "仅补空白", IsChecked = true };
        var name = Input("地名");
        var lat = Input("纬度", width: 135);
        var lon = Input("经度", width: 135);
        var tagMode = Menu("标签", ["不变", "添加", "移除", "替换"]);
        var labels = Input("用逗号分隔", "", 360);
        tagMode.SelectionChanged += (_, _) => labels.Text = tagMode.SelectedIndex == 3 && single ? string.Join("，", first.Fields.Tags) : "";
        var write = new CheckBox { Content = "同时写入原文件（仅本机 NTFS JPEG 的完整时刻、时区与 GPS）" };
        var source = Input("来源网址", first.Fields.Source, 470);
        var page = first.Fields.Page;
        var evidence = Note(page?.ToString() ?? "");
        source.TextChanged += (_, _) => { if (page?.Url != source.Text.Trim()) { page = null; evidence.Text = ""; } };
        var panel = Column(Note(single ? first.Media.FileName + "\n" + first.Fields : $"已选 {selected.Count} 张。保存前逐张核对差异。"),
            Row(time, value), Row(changePlace, fill), Row(name, lat, lon), Row(tagMode, labels));
        void Return() => Page("照片信息", editingDirectly ? null : returnToPreview ?? Browse, panel);
        if (single)
        {
            panel.Children.Add(Row(source, ButtonFor("网页来源与搜图", () =>
                Sources(first, source.Text, Return, p => { source.Text = p.Url; page = p; evidence.Text = p.ToString(); }))));
            panel.Children.Add(evidence);
        }
        panel.Children.Add(write);
        panel.Children.Add(Note("默认只改资料库。写入前自动备份，旧 EXIF 字节可能保留，不用于去敏。"));
        static double? Number(TextBox box) => string.IsNullOrWhiteSpace(box.Text) ? null :
            double.Parse(box.Text, NumberStyles.Float, CultureInfo.InvariantCulture);
        var buttons = Row(ButtonFor("预览修正", async () =>
        {
            var place = changePlace.IsChecked == true ? new PhotoPlace(name.Text.Trim(), Number(lat), Number(lon)) : null;
            if (place?.Valid == false) throw new IOException("请同时填写有效经纬度，或只填地名。");
            string? url = single && (source.Text.Trim() != first.Fields.Source || page != first.Fields.Page) ? source.Text.Trim() : null;
            var edit = new PhotoEdit((PhotoTime)time.SelectedIndex, value.Text.Trim(), place, fill.IsChecked == true,
                (PhotoTags)tagMode.SelectedIndex, Labels(labels.Text), url, url == null ? null : page);
            await Review(selected, edit, write.IsChecked == true, Return);
        }), ButtonFor("恢复原片信息和自动标签", () => Review(selected, new(Reset: true), false, Return)));
        if (single) buttons.Children.Add(ButtonFor("恢复原件…", async () =>
        {
            var plan = await Task.Run(() => db.PlanPhoto(new(first, first.Saved), PhotoVision.SamePixels, true));
            if (plan.Edit == null) throw new IOException(plan.Summary);
            Page("确认恢复原件", Return, Note(first.Media.DisplayPath + "\n" + plan.Summary),
                ButtonFor("备份当前文件并恢复", () => Apply([], [plan])));
        }));
        panel.Children.Add(buttons);
        Return();
    }

    private async Task Review(List<Photo> selected, PhotoEdit edit, bool write, Action previous)
    {
        var changes = selected.Select(edit.Preview).Where(c => c.Next != c.Before.Saved).ToList();
        if (changes.Count == 0) throw new IOException("没有需要保存的修正。");
        status.Text = "正在检查将要写入的内容…";
        List<PhotoWrite> plans = write ? await Task.Run(() => changes.Select(c => db.PlanPhoto(c, PhotoVision.SamePixels)).ToList()) : [];
        int writable = plans.Count(p => p.Edit != null);
        var rows = changes.Select((c, i) => c.Before.Media.DisplayPath + "\n原片　" + c.Before.Original + "\n当前　" + c.Before.Fields +
            "\n修正　" + c.After.Fields + (write ? "\n原件　" + plans[i].Summary : "")).ToArray();
        Page("确认修正", previous, Note($"库内修正 {changes.Count} 张　原件可写 {writable} 张\n" +
            (write ? "先保存库内修正。原件逐张备份、校验与替换，跳过或失败仍保留修正。" : "仅更新资料库，不改原件。")),
            ButtonFor(writable > 0 ? $"保存修正并写入 {writable} 张原件" : "确认保存库内修正", () => Apply(changes, plans)),
            Note(string.Join("\n\n", rows)));
    }

    private async Task Apply(List<PhotoChange> changes, List<PhotoWrite> plans)
    {
        status.Text = "正在保存，请勿移动文件…";
        if (changes.Count > 0)
        {
            await Task.Run(() => db.SavePhotos(changes));
            undo = changes.Select(c => new PhotoChange(c.After, c.Before.Saved)).ToList();
        }
        List<string> lines = [];
        string? folder = null;
        foreach (var plan in plans)
        {
            string result = plan.Summary;
            if (plan.Edit != null)
            {
                try
                {
                    folder = await Task.Run(() => db.WritePhoto(plan));
                    result = "原件已更新，备份　" + folder;
                    var stamp = Catalog.PhotoStamp(plan.Target.Media);
                    undo = undo.Select(c => c.Id == plan.Target.Media.Id ?
                        c with { Before = c.Before with { Stamp = stamp } } : c).ToList();
                }
                catch (Exception e) when (e is IOException or InvalidDataException or UnauthorizedAccessException or InvalidOperationException)
                { result = "写入失败　" + e.Message; }
            }
            lines.Add(plan.Target.Media.FileName + "　" + result);
        }
        if (members != null) ClearGroupFilters();
        await Load(false);
        if (!editingDirectly && plans.Count == 0) { status.Text = "已保存库内修正。"; return; }
        var panel = Column(Note(changes.Count > 0 ? $"库内已保存 {changes.Count} 张。撤销库内修正不会恢复原件。" : "库内修正保持不变。"));
        if (!editingDirectly) panel.Children.Add(ButtonFor("返回列表", Browse));
        else if (undo.Count > 0) panel.Children.Add(ButtonFor("撤销上批修正", UndoChanges));
        if (folder != null) panel.Children.Add(ButtonFor("查看备份目录", async () =>
            await Launcher.LaunchFolderPathAsync(Path.GetDirectoryName(folder)!)));
        panel.Children.Add(Note(string.Join("\n\n", lines)));
        Page(plans.Count > 0 ? "原件处理结果" : "已保存照片信息", editingDirectly ? null : Browse, panel);
    }

    private void Sources(Photo photo, string address, Action previous, Action<PhotoPage> accept)
    {
        var url = Input("候选网页网址", address, 580);
        var html = Input("离线粘贴网页 HTML 源码", "", 580);
        html.AcceptsReturn = true;
        html.Height = 128;
        var panel = Column(url);
        void Return() => Page("网页来源与搜图", previous, panel);
        void Candidate(PhotoPage page) => Page("核对候选来源", Return, Note(page.ToString()),
            Note("请核对页面与图片的对应关系。网页发布日期不计入拍摄日期。"),
            ButtonFor("采纳候选来源", () => { accept(page); previous(); }));
        panel.Children.Add(Row(ButtonFor("提取网页信息", () =>
        {
            string target = url.Text.Trim();
            Page("确认访问公开 HTTPS 网页", Return, Note(target),
                Note("只读取这一页，网址和查询参数会发给该网站。不带登录凭据，不跟随跳转，不发送照片。"),
                ButtonFor("确认读取", async () => Candidate(await PhotoPage.Fetch(target, default))));
        }), ButtonFor("查找图片来源", () =>
        {
            Page("确认打开 Google 图片", Return, Note(photo.Media.FileName),
                Note("iPreview 不发送图片。在系统浏览器中手动选择获准分享的这一张交给 Google Lens。将候选网页网址粘贴回来确认。"),
                ButtonFor("打开系统浏览器", async () =>
                {
                    if (!await Launcher.LaunchUriAsync(new Uri("https://images.google.com/")))
                        throw new IOException("无法打开系统浏览器。");
                    Return();
                }));
        })));
        panel.Children.Add(html);
        panel.Children.Add(ButtonFor("从源码提取", () => Candidate(PhotoPage.Extract(url.Text.Trim(), html.Text))));
        Return();
    }
}
