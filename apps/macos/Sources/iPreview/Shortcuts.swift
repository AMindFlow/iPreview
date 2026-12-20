import AppKit
import SwiftUI

enum ShortcutGroup: String, CaseIterable {
    case app = "应用与媒体库"
    case search = "搜索"
    case browse = "浏览、侧栏与合集"
    case preview = "独立预览与音乐"
    case work = "视频作品沉浸模式"
    case edit = "编辑、对话框与工作区"

    var actions: [ShortcutAction] { ShortcutAction.allCases.filter { $0.definition.group == self } }

    var fixedKeys: String? {
        switch self {
        case .edit: "系统与编辑保留键包括 ⌘Tab 切换应用、⌘Q 退出、⌘C 复制和 ⌘V 粘贴 · 编辑名称时 ↩ 提交、Esc 取消 · 对话框 ↩ 确认、Esc 关闭或取消 · Tab / ⇧Tab 移动控件焦点"
        default: nil
        }
    }
}

// The persisted ID is independent of display text, keyboard layout and the default binding.
enum ShortcutAction: String, CaseIterable {
    case settings, importFolder, toggleSidebar, metadata, browseList, browseGallery, browseIcons, immersive
    case undo, redo, removeMedia
    case searchLocal, searchGlobal, searchScope, searchFiles, searchFolders
    case searchUp, searchDown, searchConfirm, searchPreview, searchInput, searchExit
    case browseLeft, browseRight, browseUp, browseDown, browseOpen, browseBack, rename
    case railReturn, railSpace, immersiveReturn, immersiveSpace
    case railExpand, railClose, railDismiss, railUp, railDown, removalToggle, removalCancel
    case previewExit, previewDismiss, previewLeft, previewRight, previewUp, previewDown, slideshow
    case previewLock, previewCanvas, previewCanvasBack, previewPlay, previewBackward, previewForward
    case previousTrack, nextTrack, timelineBackward, timelineForward
    case workBack, workSwitch, workSwitchBack, workOpen, pilePrevious, pileNext, pileAlbumPrevious, pileAlbumNext
    case workPlay, workBackward, workForward, workPreviousPhoto, workNextPhoto, workAlbums, workSort
    case ratingConfirm, ratingUp, ratingDown, ratingClose, tagUp, tagDown, tagAdd, tagFinish, workspaceOpen, cancelMigration

    struct Definition {
        let group: ShortcutGroup
        let title: String
        let initial: KeyboardShortcut

        init(_ group: ShortcutGroup, _ title: String, _ key: KeyEquivalent, _ modifiers: EventModifiers = []) {
            self.group = group
            self.title = title
            initial = KeyboardShortcut(key, modifiers: modifiers)
        }
    }

    var definition: Definition {
        switch self {
        case .settings: .init(.app, "设置", ",", .command)
        case .importFolder: .init(.app, "导入文件夹", "o", .command)
        case .toggleSidebar: .init(.app, "开合侧栏", "s", [.command, .shift])
        case .metadata: .init(.app, "查看所选媒体元信息", "i", .command)
        case .browseList: .init(.app, "列表视图", "1", .command)
        case .browseGallery: .init(.app, "画廊视图", "2", .command)
        case .browseIcons: .init(.app, "图标视图", "3", .command)
        case .immersive: .init(.app, "打开所选视频作品的沉浸模式", .return, .command)
        case .undo: .init(.app, "撤销媒体库操作", "z", .command)
        case .redo: .init(.app, "重做媒体库操作", "z", [.command, .shift])
        case .removeMedia: .init(.app, "将文件移到废纸篓／从当前合集移除", .delete, .command)
        case .searchLocal: .init(.search, "当前范围搜索", "f", .command)
        case .searchGlobal: .init(.search, "全局搜索", "f", [.command, .shift])
        case .searchScope: .init(.search, "切换搜索范围", "0", .command)
        case .searchFiles: .init(.search, "仅文件，再按恢复全部", "1", .command)
        case .searchFolders: .init(.search, "仅目录，再按恢复全部", "2", .command)
        case .searchUp: .init(.search, "上一条结果或标签建议", .upArrow)
        case .searchDown: .init(.search, "下一条结果或标签建议", .downArrow)
        case .searchConfirm: .init(.search, "前往结果或应用标签", .return)
        case .searchPreview: .init(.search, "结果区预览文件", .space)
        case .searchInput: .init(.search, "结果区回到输入框", .tab)
        case .searchExit: .init(.search, "逐步关闭搜索", .escape)
        case .browseLeft: .init(.browse, "按布局向左选择", .leftArrow)
        case .browseRight: .init(.browse, "按布局向右选择", .rightArrow)
        case .browseUp: .init(.browse, "按布局向上选择", .upArrow)
        case .browseDown: .init(.browse, "按布局向下选择", .downArrow)
        case .browseOpen: .init(.browse, "打开所选目录、作品或媒体", .space)
        case .browseBack: .init(.browse, "返回上一级", .escape)
        case .rename: .init(.browse, "重命名所选真实文件或目录", .return)
        case .railReturn: .init(.browse, "简洁侧栏按钮打开列表", .return)
        case .railSpace: .init(.browse, "简洁侧栏按钮打开列表（备用）", .space)
        case .immersiveReturn: .init(.browse, "聚焦沉浸模式按钮时打开", .return)
        case .immersiveSpace: .init(.browse, "聚焦沉浸模式按钮时打开（备用）", .space)
        case .railExpand: .init(.browse, "简洁侧栏展开列表", .rightArrow)
        case .railClose: .init(.browse, "简洁侧栏收起列表", .leftArrow)
        case .railDismiss: .init(.browse, "关闭侧栏浮层", .escape)
        case .railUp: .init(.browse, "简洁侧栏上一项", .upArrow)
        case .railDown: .init(.browse, "简洁侧栏下一项", .downArrow)
        case .removalToggle: .init(.browse, "批量移除时切换标选", .space)
        case .removalCancel: .init(.browse, "退出批量移除", .escape)
        case .previewExit: .init(.preview, "退出预览", .escape)
        case .previewDismiss: .init(.preview, "未锁定时关闭预览", .space)
        case .previewLeft: .init(.preview, "未锁定时向左切换媒体／漫画翻页", .leftArrow)
        case .previewRight: .init(.preview, "未锁定时向右切换媒体／漫画翻页", .rightArrow)
        case .previewUp: .init(.preview, "未锁定时向上切换媒体", .upArrow)
        case .previewDown: .init(.preview, "未锁定时向下切换媒体", .downArrow)
        case .slideshow: .init(.preview, "图片或漫画自动播放／暂停、开始播放音频", "p", .command)
        case .previewLock: .init(.preview, "锁定或解锁视频、音频", .return)
        case .previewCanvas: .init(.preview, "视频回到画布", .tab)
        case .previewCanvasBack: .init(.preview, "视频反向回到画布", .tab, .shift)
        case .previewPlay: .init(.preview, "锁定后播放／暂停", .space)
        case .previewBackward: .init(.preview, "锁定后快退 15 秒", .leftArrow)
        case .previewForward: .init(.preview, "锁定后快进 15 秒", .rightArrow)
        case .previousTrack: .init(.preview, "音频锁定后上一曲", .upArrow)
        case .nextTrack: .init(.preview, "音频锁定后下一曲", .downArrow)
        case .timelineBackward: .init(.preview, "音频及后台音乐时间轴焦点下微调后退", .leftArrow)
        case .timelineForward: .init(.preview, "音频及后台音乐时间轴焦点下微调前进", .rightArrow)
        case .workBack: .init(.work, "逐层返回", .escape)
        case .workSwitch: .init(.work, "有图册时切换视频和照片", .tab)
        case .workSwitchBack: .init(.work, "有图册时反向切换视频和照片", .tab, .shift)
        case .workOpen: .init(.work, "总览进入播放", .space)
        case .pilePrevious: .init(.work, "总览照片堆上一张", .leftArrow)
        case .pileNext: .init(.work, "总览照片堆下一张", .rightArrow)
        case .pileAlbumPrevious: .init(.work, "总览上一个图册", .upArrow)
        case .pileAlbumNext: .init(.work, "总览下一个图册", .downArrow)
        case .workPlay: .init(.work, "视频侧播放／暂停", .space)
        case .workBackward: .init(.work, "视频侧快退 15 秒", .leftArrow)
        case .workForward: .init(.work, "视频侧快进 15 秒", .rightArrow)
        case .workPreviousPhoto: .init(.work, "照片侧上一张", .leftArrow)
        case .workNextPhoto: .init(.work, "照片侧下一张", .rightArrow)
        case .workAlbums: .init(.work, "照片侧聚焦图片组", .upArrow)
        case .workSort: .init(.work, "照片侧聚焦排序", .downArrow)
        case .ratingConfirm: .init(.edit, "打开或应用评分", .return)
        case .ratingUp: .init(.edit, "评分上一项", .upArrow)
        case .ratingDown: .init(.edit, "评分下一项", .downArrow)
        case .ratingClose: .init(.edit, "关闭评分", .escape)
        case .tagUp: .init(.edit, "上一条标签建议", .upArrow)
        case .tagDown: .init(.edit, "下一条标签建议", .downArrow)
        case .tagAdd: .init(.edit, "添加标签", .return)
        case .tagFinish: .init(.edit, "完成标签编辑", .escape)
        case .cancelMigration: .init(.edit, "取消工作区迁移", .escape)
        case .workspaceOpen: .init(.edit, "打开最近列表中所选工作区", .return)
        }
    }

    private enum Context {
        case browser, removal, sidebar, immersiveButton, search, rating, tag, workspace
        case unlocked, locked, audioUnlocked, audioLocked, background, overview, photos, video
    }

    // Only actions available in the same focus or playback state compete for a key.
    private var contexts: Set<Context> {
        switch self {
        case .settings, .importFolder, .toggleSidebar, .metadata, .searchLocal, .searchGlobal: []
        case .browseList, .browseGallery, .browseIcons: [.browser, .removal, .sidebar, .immersiveButton, .rating, .background]
        case .immersive, .undo, .redo, .removeMedia: [.browser, .sidebar, .immersiveButton, .rating, .background]
        case .browseLeft, .browseRight, .browseUp, .browseDown: [.browser, .removal]
        case .browseOpen, .browseBack, .rename: [.browser]
        case .removalToggle, .removalCancel: [.removal]
        case .immersiveReturn, .immersiveSpace: [.immersiveButton]
        case .railReturn, .railSpace, .railExpand, .railClose, .railDismiss, .railUp, .railDown: [.sidebar]
        case .searchScope, .searchFiles, .searchFolders, .searchUp, .searchDown, .searchConfirm,
             .searchPreview, .searchInput, .searchExit: [.search]
        case .previewExit, .previewLock, .slideshow: [.unlocked, .locked, .audioLocked, .audioUnlocked]
        case .previewCanvas, .previewCanvasBack: [.unlocked, .locked]
        case .previewDismiss, .previewUp, .previewDown: [.unlocked, .audioUnlocked]
        case .previewLeft, .previewRight: [.unlocked]
        case .previewPlay, .previousTrack, .nextTrack: [.locked, .audioLocked]
        case .previewBackward, .previewForward: [.locked]
        case .timelineBackward, .timelineForward: [.audioLocked, .audioUnlocked, .background]
        case .workBack, .workSwitch, .workSwitchBack: [.overview, .photos, .video]
        case .workOpen, .pilePrevious, .pileNext, .pileAlbumPrevious, .pileAlbumNext: [.overview]
        case .workPlay, .workBackward, .workForward: [.video]
        case .workPreviousPhoto, .workNextPhoto, .workAlbums, .workSort: [.photos]
        case .ratingConfirm, .ratingUp, .ratingDown, .ratingClose: [.rating]
        case .tagUp, .tagDown, .tagAdd, .tagFinish: [.tag]
        case .workspaceOpen, .cancelMigration: [.workspace]
        }
    }

    func overlaps(_ other: Self) -> Bool {
        contexts.isEmpty || other.contexts.isEmpty || !contexts.isDisjoint(with: other.contexts)
    }

    @MainActor var shortcut: KeyboardShortcut { ShortcutStore.shared.binding(for: self) }
    @MainActor var label: String { shortcut.displayLabel }

    @MainActor func matches(_ press: KeyPress) -> Bool {
        // Use the unmodified key for shifted digits and Option-generated symbols.
        if let event = NSApp.currentEvent, event.type == .keyDown { return matches(event) }
        let modifiers = press.modifiers.intersection(KeyboardShortcut.bindingModifiers)
        return shortcut.modifiers == modifiers && shortcut.key == KeyboardShortcut.normalized(press.key.character)
    }

    @MainActor func matches(_ event: NSEvent) -> Bool {
        KeyboardShortcut(event: event) == shortcut
    }
}

extension KeyboardShortcut {
    fileprivate static let bindingModifiers: EventModifiers = [.control, .option, .shift, .command]
    private static let symbols: [(EventModifiers, String)] = [
        (.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘"),
    ]

    private var prefix: String {
        Self.symbols.compactMap { modifiers.contains($0.0) ? $0.1 : nil }.joined()
    }

    var displayLabel: String {
        let name: String = switch key {
        case .space: "空格"
        case .escape: "Esc"
        case .tab: "Tab"
        case .return: "↩"
        case .delete: "⌫"
        case .leftArrow: "←"
        case .rightArrow: "→"
        case .upArrow: "↑"
        case .downArrow: "↓"
        default: key.character.uppercased()
        }
        return prefix + name
    }

    fileprivate var storageValue: String { prefix + String(key.character) }

    fileprivate init?(stored: String) {
        guard let key = stored.last else { return nil }
        let prefix = stored.dropLast()
        let flags = Self.symbols.reduce(into: EventModifiers()) { result, pair in
            if prefix.contains(pair.1) { result.insert(pair.0) }
        }
        self.init(KeyEquivalent(key), modifiers: flags)
        guard storageValue == stored else { return nil }
    }

    fileprivate static func normalized(_ character: Character) -> KeyEquivalent {
        switch character {
        case "\u{3}": .return // numeric keypad
        case "\u{19}": .tab   // backtab
        case "\u{7F}": .delete
        default: KeyEquivalent(character.lowercased().first ?? character)
        }
    }

    init?(event: NSEvent) {
        guard event.type == .keyDown else { return nil }
        let flags = event.modifierFlags
        // Translating special keys through the keyboard layout turns arrows into control characters.
        let unshifted = flags.contains(.shift) && event.specialKey == nil ? event.characters(byApplyingModifiers: []) : nil
        guard let character = (unshifted ?? event.charactersIgnoringModifiers)?.first else { return nil }
        var modifiers: EventModifiers = []
        if flags.contains(.command) { modifiers.insert(.command) }
        if flags.contains(.option) { modifiers.insert(.option) }
        if flags.contains(.control) { modifiers.insert(.control) }
        if flags.contains(.shift) { modifiers.insert(.shift) }
        self.init(Self.normalized(character), modifiers: modifiers)
    }

    // Leave text navigation, editing and window commands to the search field.
    var isLookupCombination: Bool {
        modifiers.contains(.command) && !"acvxzqwhm".contains(key.character)
            && ![.leftArrow, .rightArrow, .upArrow, .downArrow, .delete, .escape, .tab, .space].contains(key)
    }

    func rejection(for action: ShortcutAction) -> String? {
        let original = action.definition.initial
        if self == original { return nil }
        let special: Set<KeyEquivalent> = [.leftArrow, .rightArrow, .upArrow, .downArrow, .space,
                                           .return, .delete, .escape, .tab]
        guard special.contains(key) || "abcdefghijklmnopqrstuvwxyz0123456789,./;'-=[]".contains(key.character) else {
            return "请选择字母、数字、方向键或常用按键。"
        }
        if modifiers.contains(.command) {
            let commandKey = key.character
            if "qwhmacxvz".contains(commandKey) || [.space, .tab, .delete, .escape].contains(key)
                || [.leftArrow, .rightArrow, .upArrow, .downArrow].contains(key)
                || (modifiers.contains(.shift) && "3456".contains(commandKey))
                || (modifiers.contains(.control) && key == "f")
                || (modifiers.contains(.option) && key == "d")
                || (modifiers == .command && "buitn.".contains(commandKey)) {
                return "该组合用于系统、窗口或文本编辑。"
            }
        } else if modifiers.contains(.control) {
            if [.leftArrow, .rightArrow, .upArrow, .downArrow, .space].contains(key)
                || modifiers.contains(.option) || (modifiers == .control && key != .tab) {
                return "该组合用于系统或文本编辑。"
            }
        }
        switch action {
        case .searchUp, .searchDown, .searchConfirm, .searchExit, .tagUp, .tagDown, .tagAdd, .tagFinish:
            if !modifiers.contains(.command) || special.contains(key) {
                return "输入框中的动作请使用 ⌘ 与字母或数字的组合。"
            }
        default:
            if original.modifiers.contains(.command), !modifiers.contains(.command) {
                return "请使用包含 ⌘ 的组合键，避免影响文字输入。"
            }
        }
        return nil
    }
}

@MainActor @Observable
final class ShortcutStore {
    static let shared: ShortcutStore = {
        if let path = ProcessInfo.processInfo.environment["IPREVIEW_DATA_DIR"], !path.isEmpty {
            return ShortcutStore(defaults: UserDefaults(suiteName: "io.github.amindflow.iPreview.ShortcutQA")!)
        }
        return ShortcutStore(defaults: .standard)
    }()
    private static let defaultsKey = "applicationShortcuts"
    private let defaults: UserDefaults
    private var custom: [ShortcutAction: KeyboardShortcut] = [:]

    init(defaults: UserDefaults) {
        self.defaults = defaults
        let saved = defaults.dictionary(forKey: Self.defaultsKey) as? [String: String] ?? [:]
        // Validate the complete set so reassigned defaults can be loaded in any order.
        for (id, value) in saved {
            guard let action = ShortcutAction(rawValue: id), let shortcut = KeyboardShortcut(stored: value),
                  shortcut.rejection(for: action) == nil else { continue }
            custom[action] = shortcut
        }
        while let invalid = custom.first(where: { conflict(for: $0.key, shortcut: $0.value) != nil }) {
            custom.removeValue(forKey: invalid.key)
        }
    }

    var hasChanges: Bool { !custom.isEmpty }

    func binding(for action: ShortcutAction) -> KeyboardShortcut {
        custom[action] ?? action.definition.initial
    }

    func matches(_ action: ShortcutAction, query: String) -> Bool {
        action.definition.title.localizedStandardContains(query)
            || binding(for: action).displayLabel.caseInsensitiveCompare(query) == .orderedSame
    }

    private func conflict(for action: ShortcutAction, shortcut: KeyboardShortcut) -> ShortcutAction? {
        ShortcutAction.allCases.first { $0 != action && shortcut == binding(for: $0) && action.overlaps($0) }
    }

    func assign(_ shortcut: KeyboardShortcut, to action: ShortcutAction) -> String? {
        if let other = conflict(for: action, shortcut: shortcut) {
            return "与「\(other.definition.group.rawValue) · \(other.definition.title)」冲突。"
        }
        if let reason = shortcut.rejection(for: action) { return reason }
        custom[action] = shortcut == action.definition.initial ? nil : shortcut
        defaults.set(Dictionary(uniqueKeysWithValues: custom.map { ($0.key.rawValue, $0.value.storageValue) }),
                     forKey: Self.defaultsKey)
        return nil
    }

    func resetAll() {
        custom.removeAll()
        defaults.removeObject(forKey: Self.defaultsKey)
    }
}
