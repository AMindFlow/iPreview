using System.Text.Json;
using static IPreview.Shortcut;
using static IPreview.ShortcutScene;

namespace IPreview;

[Flags]
internal enum ShortcutScene
{
    Library = 1, Selection = 2, Sidebar = 4, Search = 8,
    Preview = 16, Locked = 32, Timeline = 64,
    Overview = 128, Photos = 256, Video = 512, VideoTimeline = 1024, VideoSettings = 2048,
    Tags = 4096, Recent = 8192, Migration = 16384,
    Work = Overview | Photos | Video | VideoTimeline | VideoSettings
}

internal enum Shortcut
{
    None, Find, FindAll, Metadata, ListView, GalleryView, Icons, Open, Rename, Parent, Remove, Mark, CancelSelection,
    BrowseLeft, BrowseRight, BrowseUp, BrowseDown, ExpandAlbums,
    Domain, Files, Directories, PreviousResult, NextResult, Visit, PreviewResult, CloseSearch,
    Exit, CloseCanvas, PreviewLeft, PreviewRight, PreviewUp, PreviewDown, Slide, Lock, Play, Back, Forward,
    PreviousTrack, NextTrack, FineBack, FineForward,
    LeaveWork, SwitchPane, SwitchPaneReverse, Start, StartAlternate, PileLeft, PileRight, PileGroup,
    PhotoLeft, PhotoRight, PhotoGroup, PhotoSort, WorkPlay, WorkBack, WorkForward, FocusTimeline, FocusSettings,
    LeaveTimeline, LeaveSettings, WorkFineBack, WorkFineForward,
    PreviousTag, NextTag, AddTag, FinishTags, OpenRecent, CancelMigration
}

internal sealed record ShortcutDefinition(Shortcut Id, string Group, string Title, ShortcutScene Scenes, string Default);

internal sealed class Shortcuts
{
    private const string Browse = "媒体库、侧栏与合集";
    private const string Query = "搜索";
    private const string Media = "独立预览";
    private const string Immersive = "视频作品沉浸模式";
    public const string Editing = "编辑、对话框与工作区";
    public const string Native = "系统与编辑保留键包括 Alt+Tab 切换应用、Alt+F4 关闭窗口、Ctrl+C 复制和 Ctrl+V 粘贴 · Enter 提交名称或执行默认动作 · Esc 取消编辑或关闭对话框 · Tab / Shift+Tab 移动控件焦点";
    private const ShortcutScene Browsers = Library | Selection;
    private const ShortcutScene AllPreview = Preview | Locked | Timeline;

    public static readonly ShortcutDefinition[] Actions =
    [
        new(Metadata, Browse, "媒体元信息", Library | Preview, "Ctrl+I"),
        new(ListView, Browse, "列表视图", Browsers | Sidebar, "Ctrl+1"),
        new(GalleryView, Browse, "画廊视图", Browsers | Sidebar, "Ctrl+2"),
        new(Icons, Browse, "图标视图", Browsers | Sidebar, "Ctrl+3"),
        new(BrowseLeft, Browse, "向左选择", Browsers, "←"),
        new(BrowseRight, Browse, "向右选择", Browsers, "→"),
        new(BrowseUp, Browse, "向上选择", Browsers, "↑"),
        new(BrowseDown, Browse, "向下选择", Browsers, "↓"),
        new(Open, Browse, "打开目录、作品或媒体", Library, "Space"),
        new(Rename, Browse, "重命名", Library, "Enter"),
        new(Parent, Browse, "返回上一层", Library, "Esc"),
        new(ExpandAlbums, Browse, "简洁侧栏展开专辑", Sidebar, "→"),
        new(Remove, Browse, "从合集移除引用", Library, "Delete"),
        new(Mark, Browse, "调整合集时勾选", Selection, "Space"),
        new(CancelSelection, Browse, "取消调整合集", Selection, "Esc"),

        new(Find, Query, "搜索当前范围", Library | Search | Sidebar, "Ctrl+F"),
        new(FindAll, Query, "全局搜索", Library | Search | Sidebar, "Ctrl+Shift+F"),
        new(Domain, Query, "切换搜索范围", Search, "Ctrl+0"),
        new(Files, Query, "仅文件，再按恢复全部", Search, "Ctrl+1"),
        new(Directories, Query, "仅目录，再按恢复全部", Search, "Ctrl+2"),
        new(PreviousResult, Query, "上一结果或标签", Search, "↑"),
        new(NextResult, Query, "下一结果或标签", Search, "↓"),
        new(Visit, Query, "前往或应用标签", Search, "Enter"),
        new(PreviewResult, Query, "结果区预览文件", Search, "Space"),
        new(CloseSearch, Query, "逐步关闭搜索", Search, "Esc"),

        new(Exit, Media, "退出预览", AllPreview, "Esc"),
        new(CloseCanvas, Media, "未锁定画布退出", Preview, "Space"),
        new(PreviewLeft, Media, "向左切换媒体或漫画翻页", Preview, "←"),
        new(PreviewRight, Media, "向右切换媒体或漫画翻页", Preview, "→"),
        new(PreviewUp, Media, "向上切换媒体", Preview, "↑"),
        new(PreviewDown, Media, "向下切换媒体", Preview, "↓"),
        new(Slide, Media, "图片或漫画自动播放／暂停", Preview, "Ctrl+P"),
        new(Shortcut.Lock, Media, "锁定或解锁视频、音频", AllPreview, "Enter"),
        new(Play, Media, "锁定后播放／暂停", Locked, "Space"),
        new(Back, Media, "锁定后后退 15 秒", Locked, "←"),
        new(Forward, Media, "锁定后前进 15 秒", Locked, "→"),
        new(PreviousTrack, Media, "锁定音频上一曲", Locked, "↑"),
        new(NextTrack, Media, "锁定音频下一曲", Locked, "↓"),
        new(FineBack, Media, "未锁定视频时间轴向后微调", Timeline, "←"),
        new(FineForward, Media, "未锁定视频时间轴向前微调", Timeline, "→"),

        new(LeaveWork, Immersive, "逐层返回", Work, "Esc"),
        new(SwitchPane, Immersive, "有图册时切换视频和照片", Work, "Tab"),
        new(SwitchPaneReverse, Immersive, "有图册时切换视频和照片（备用）", Work, "Shift+Tab"),
        new(Start, Immersive, "总览进入播放", Overview, "Space"),
        new(StartAlternate, Immersive, "总览进入播放（备用）", Overview, "Enter"),
        new(PileLeft, Immersive, "总览照片堆上一张", Overview, "←"),
        new(PileRight, Immersive, "总览照片堆下一张", Overview, "→"),
        new(PileGroup, Immersive, "总览聚焦图片组", Overview, "↓"),
        new(PhotoLeft, Immersive, "照片侧上一张", Photos, "←"),
        new(PhotoRight, Immersive, "照片侧下一张", Photos, "→"),
        new(PhotoGroup, Immersive, "照片侧聚焦图片组", Photos, "↑"),
        new(PhotoSort, Immersive, "照片侧聚焦排序", Photos, "↓"),
        new(WorkPlay, Immersive, "视频画布或时间轴播放／暂停", Video | VideoTimeline, "Space"),
        new(WorkBack, Immersive, "视频画布后退 15 秒", Video, "←"),
        new(WorkForward, Immersive, "视频画布前进 15 秒", Video, "→"),
        new(FocusTimeline, Immersive, "视频画布聚焦时间轴", Video, "↓"),
        new(FocusSettings, Immersive, "视频画布聚焦播放设置", Video, "↑"),
        new(LeaveTimeline, Immersive, "时间轴回画布", VideoTimeline, "↑"),
        new(LeaveSettings, Immersive, "播放设置回画布", VideoSettings, "↓"),
        new(WorkFineBack, Immersive, "时间轴向后微调", VideoTimeline, "←"),
        new(WorkFineForward, Immersive, "时间轴向前微调", VideoTimeline, "→"),

        new(PreviousTag, Editing, "上一标签建议", Tags, "↑"),
        new(NextTag, Editing, "下一标签建议", Tags, "↓"),
        new(AddTag, Editing, "添加标签", Tags, "Enter"),
        new(FinishTags, Editing, "完成标签编辑", Tags, "Esc"),
        new(OpenRecent, Editing, "打开所选最近工作区", Recent, "Enter"),
        new(CancelMigration, Editing, "取消迁移", Migration, "Esc")
    ];

    private static readonly Dictionary<Shortcut, ShortcutDefinition> Definitions = Actions.ToDictionary(a => a.Id);
    private readonly Dictionary<Shortcut, string> overrides = [];

    public string this[Shortcut action] => overrides.GetValueOrDefault(action, Definitions[action].Default);

    public bool Matches(ShortcutDefinition action, string query) =>
        action.Group.Contains(query) || action.Title.Contains(query) ||
        this[action.Id].Equals(query, StringComparison.OrdinalIgnoreCase);

    public static bool IsLookupCombination(string chord) => Allowed(chord, Search);

    public Shortcut Resolve(ShortcutScene scene, string chord)
    {
        foreach (var action in Actions)
            if ((scene & action.Scenes) != 0 && this[action.Id] == chord)
                return action.Id;
        return None;
    }

    // Only admit combinations that cannot type text, invoke the shell, or edit an active query.
    private static bool Allowed(string chord, ShortcutScene scenes)
    {
        if (chord is "F2" or "F3" or "F5" or "F6" or "F7" or "F8" or "F9") return true;
        if (!chord.StartsWith("Ctrl+", StringComparison.Ordinal)) return false;
        var key = chord.StartsWith("Ctrl+Shift+", StringComparison.Ordinal) ? chord[11..] : chord[5..];
        if (key is "↑" or "↓" or "←" or "→")
            return (scenes & (Search | Tags)) == 0;
        return key.Length == 1 && "0123456789DEFGHIJKLMNOPQRSTUW".Contains(key[0]);
    }

    public string? Change(Shortcut id, string chord)
    {
        var action = Definitions[id];
        var other = Resolve(action.Scenes, chord);
        if (other != None && other != id)
            return $"与「{Definitions[other].Title}」冲突，原键位已保留。";
        if (chord != action.Default && !Allowed(chord, action.Scenes))
            return "系统保留、编辑键或不支持的组合。请使用 Ctrl+K 等组合或 F2 等功能键。";
        if (chord == action.Default) overrides.Remove(id);
        else overrides[id] = chord;
        return null;
    }

    public Shortcuts Copy()
    {
        var result = new Shortcuts();
        foreach (var (id, chord) in overrides)
            result.overrides.Add(id, chord);
        return result;
    }

    public string Save() => JsonSerializer.Serialize(overrides.ToDictionary(pair => pair.Key.ToString(), pair => pair.Value));

    public static Shortcuts Load(string json)
    {
        var stored = JsonSerializer.Deserialize<Dictionary<string, string>>(json) ?? throw new JsonException();
        var result = new Shortcuts();
        foreach (var (name, chord) in stored)
        {
            if (!Enum.TryParse<Shortcut>(name, out var id) || id.ToString() != name ||
                !Definitions.TryGetValue(id, out var action) || chord is null || !Allowed(chord, action.Scenes))
                throw new JsonException("快捷键无效");
            result.overrides[id] = chord;
        }
        foreach (var action in Actions)
            if (result.Resolve(action.Scenes, result[action.Id]) != action.Id)
                throw new JsonException("快捷键冲突");
        return result;
    }
}
