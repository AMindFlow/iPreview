import AppKit
import Carbon.HIToolbox
import SwiftUI

@main
struct IPreviewApp: App {
    @NSApplicationDelegateAdaptor(LibraryBackupQuitGuard.self) private var backupQuitGuard
    @AppStorage("libraryTheme") private var theme = LibraryTheme.system

    var body: some Scene {
        Window("iPreview", id: "library") {
            WorkspaceHost(theme: $theme)
                .onChange(of: theme, initial: true) { _, theme in
                    NSApp.appearance = theme.appearance
                }
        }
        .defaultSize(width: 1120, height: 740)
        .windowToolbarStyle(.unified(showsTitle: false))
        .commands {
            LibraryBrowseCommands()
            LibraryWindowCommands()
            LibraryFileCommands()
            LibrarySearchCommands()
            MediaPreviewCommands()
        }
    }
}

private struct LibraryImportActionKey: FocusedValueKey {
    typealias Value = @MainActor () -> Void
}

private struct LibraryBackupActionKey: FocusedValueKey {
    typealias Value = @MainActor () -> Void
}

private struct LibrarySettingsActionKey: FocusedValueKey {
    typealias Value = @MainActor () -> Void
}

private struct LibrarySidebarCommandKey: FocusedValueKey {
    typealias Value = LibrarySidebarCommand
}

struct LibrarySidebarCommand {
    let collapsed: Bool
    let toggle: @MainActor () -> Void
}

private struct LibraryMetadataActionKey: FocusedValueKey {
    typealias Value = @MainActor () -> Void
}

struct LibraryMediaRemovalCommand {
    static let albumTitle = "从合集移除"
    static let trashTitle = "将原文件移到废纸篓…"

    let title: String
    let perform: (@MainActor (Bool) -> Void)?
}

private struct LibraryMediaRemovalKey: FocusedValueKey {
    typealias Value = LibraryMediaRemovalCommand
}

struct LibraryHistoryCommands {
    let undo: (@MainActor (Bool) -> Void)?
    let redo: (@MainActor (Bool) -> Void)?
}

private struct LibraryUndoActionKey: FocusedValueKey {
    typealias Value = LibraryHistoryCommands
}

private struct PreviewPlayActionKey: FocusedValueKey {
    typealias Value = @MainActor () -> Void
}

private struct PreviewPlayLabelKey: FocusedValueKey {
    typealias Value = String
}

extension FocusedValues {
    var libraryImportAction: (@MainActor () -> Void)? {
        get { self[LibraryImportActionKey.self] }
        set { self[LibraryImportActionKey.self] = newValue }
    }

    var libraryBackupAction: (@MainActor () -> Void)? {
        get { self[LibraryBackupActionKey.self] }
        set { self[LibraryBackupActionKey.self] = newValue }
    }

    var librarySettingsAction: (@MainActor () -> Void)? {
        get { self[LibrarySettingsActionKey.self] }
        set { self[LibrarySettingsActionKey.self] = newValue }
    }

    var librarySidebarCommand: LibrarySidebarCommand? {
        get { self[LibrarySidebarCommandKey.self] }
        set { self[LibrarySidebarCommandKey.self] = newValue }
    }

    var libraryMetadataAction: (@MainActor () -> Void)? {
        get { self[LibraryMetadataActionKey.self] }
        set { self[LibraryMetadataActionKey.self] = newValue }
    }

    var libraryMediaRemoval: LibraryMediaRemovalCommand? {
        get { self[LibraryMediaRemovalKey.self] }
        set { self[LibraryMediaRemovalKey.self] = newValue }
    }

    var libraryUndoAction: LibraryHistoryCommands? {
        get { self[LibraryUndoActionKey.self] }
        set { self[LibraryUndoActionKey.self] = newValue }
    }

    var previewPlayAction: (@MainActor () -> Void)? {
        get { self[PreviewPlayActionKey.self] }
        set { self[PreviewPlayActionKey.self] = newValue }
    }

    var previewPlayLabel: String? {
        get { self[PreviewPlayLabelKey.self] }
        set { self[PreviewPlayLabelKey.self] = newValue }
    }
}

private struct LibraryWindowCommands: Commands {
    @FocusedValue(\.librarySettingsAction) private var showSettings
    @FocusedValue(\.librarySidebarCommand) private var sidebar

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button("设置…") { showSettings?() }
                .keyboardShortcut(",", modifiers: .command)
                .disabled(showSettings == nil)
        }
        CommandGroup(after: .sidebar) {
            Button(sidebar?.collapsed == true ? "展开侧边栏" : "收起侧边栏") {
                if NSApp.currentEvent?.isARepeat != true { sidebar?.toggle() }
            }
            .keyboardShortcut("s", modifiers: [.command, .shift])
            .disabled(sidebar == nil)
        }
    }
}

private struct MediaPreviewCommands: Commands {
    @FocusedValue(\.libraryMetadataAction) private var showMetadata
    @FocusedValue(\.previewPlayAction) private var play
    @FocusedValue(\.previewPlayLabel) private var playLabel

    var body: some Commands {
        CommandGroup(replacing: .printItem) {
            Button("媒体元信息") { showMetadata?() }
                .keyboardShortcut("i", modifiers: .command)
                .disabled(showMetadata == nil)
            Button(playLabel ?? "开始播放") { play?() }
                .keyboardShortcut("p", modifiers: .command)
                .disabled(play == nil)
        }
    }
}

private struct LibraryFileCommands: Commands {
    @FocusedValue(\.libraryImportAction) private var importFolder
    @FocusedValue(\.libraryBackupAction) private var manageBackups
    @FocusedValue(\.libraryMediaRemoval) private var mediaRemoval
    @FocusedValue(\.libraryUndoAction) private var history

    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button("导入文件夹…") { importFolder?() }
                .keyboardShortcut("o", modifiers: .command)
                .disabled(importFolder == nil)
            Button("资料库备份与恢复…") { manageBackups?() }
                .disabled(manageBackups == nil)
        }
        CommandGroup(after: .pasteboard) {
            Button(mediaRemoval?.title ?? LibraryMediaRemovalCommand.trashTitle) {
                let event = NSApp.currentEvent
                let direct = event?.type == .keyDown && event?.keyCode == UInt16(kVK_Delete)
                    && event?.modifierFlags.contains(.command) == true
                if !(direct && event?.isARepeat == true) { mediaRemoval?.perform?(direct) }
            }
            .keyboardShortcut(.delete, modifiers: .command)
            .disabled(mediaRemoval?.perform == nil)
        }
        if let history {
            CommandGroup(replacing: .undoRedo) {
                Button("撤销媒体库操作") {
                    invokeHistory(history.undo, redo: false)
                }
                .keyboardShortcut("z", modifiers: .command)
                .disabled(history.undo == nil)
                Button("重做媒体库操作") {
                    invokeHistory(history.redo, redo: true)
                }
                .keyboardShortcut("z", modifiers: [.command, .shift])
                .disabled(history.redo == nil)
            }
        }
    }

    private func invokeHistory(_ action: (@MainActor (Bool) -> Void)?, redo: Bool) {
        if let text = NSApp.keyWindow?.firstResponder as? NSTextView {
            if redo, text.undoManager?.canRedo == true { text.undoManager?.redo() }
            if !redo, text.undoManager?.canUndo == true { text.undoManager?.undo() }
            return
        }
        let event = NSApp.currentEvent
        if event?.type == .keyDown && event?.isARepeat == true { return }
        action?(event?.type == .keyDown && event?.modifierFlags.contains(.command) == true)
    }
}

extension Color {
    static let ipreviewAccent = Color.accentColor
    static let libraryInk = Color(nsColor: .labelColor)
    static let mediaSurface = Color(nsColor: .quaternaryLabelColor).opacity(0.32)
}

// Use the state property wrapper on the Command Line Tools SDK as well as Xcode.
typealias ViewState<Value> = SwiftUI.State<Value>
