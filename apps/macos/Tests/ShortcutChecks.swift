import AppKit
import SwiftUI

@main
struct ShortcutChecks {
    @MainActor static func main() {
        let domain = "ShortcutChecks.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        let store = ShortcutStore(defaults: defaults)

        for action in ShortcutAction.allCases {
            let initial = action.definition.initial
            precondition(store.binding(for: action) == initial)
            precondition(store.assign(initial, to: action) == nil, "Default conflict for \(action)")
            precondition(!initial.displayLabel.isEmpty)
        }
        precondition(!store.hasChanges)

        func lookup(_ query: String) -> [ShortcutAction] {
            ShortcutAction.allCases.filter { store.matches($0, query: query) }
        }
        precondition(lookup("⌘1") == [.browseList, .searchFiles])
        precondition(lookup("⇧⌘f") == [.searchGlobal])
        precondition(lookup("画廊").contains(.browseGallery))
        precondition(lookup("空格").contains(.previewPlay))
        for key: KeyEquivalent in ["1", "f", ","] {
            precondition(KeyboardShortcut(key).isLookupCombination)
            precondition(!KeyboardShortcut(key, modifiers: []).isLookupCombination)
        }
        for key: KeyEquivalent in ["a", "c", "x", "v", "z", .delete, .leftArrow] {
            precondition(!KeyboardShortcut(key).isLookupCombination)
        }

        let list = KeyboardShortcut("1")
        let alternate = KeyboardShortcut("2", modifiers: [.option, .command])
        precondition(store.assign(list, to: .importFolder)?.contains("列表视图") == true)
        precondition(store.binding(for: .importFolder) == KeyboardShortcut("o"))
        precondition(store.assign(alternate, to: .browseGallery) == nil)
        precondition(store.assign(alternate, to: .searchScope) == nil)
        precondition(lookup("⌥⌘2") == [.browseGallery, .searchScope])
        precondition(lookup("⌘2") == [.searchFolders])
        precondition(store.assign(alternate, to: .settings) != nil)
        precondition(store.assign(KeyboardShortcut("2"), to: .browseList) == nil)
        precondition(store.assign(KeyboardShortcut("2"), to: .browseGallery)?.contains("列表视图") == true)

        let buttonKey = KeyboardShortcut("j", modifiers: [])
        precondition(store.assign(buttonKey, to: .railReturn) == nil)
        precondition(store.assign(buttonKey, to: .railSpace) != nil)
        precondition(store.assign(buttonKey, to: .immersiveSpace) == nil)

        let playback = KeyboardShortcut("k", modifiers: [])
        for action: ShortcutAction in [.previewPlay, .previewDismiss, .workPlay, .workNextPhoto, .pileNext] {
            precondition(store.assign(playback, to: action) == nil)
        }
        for action: ShortcutAction in [.workForward, .workBack, .previewLock, .timelineForward,
                                      .tagAdd, .searchUp, .settings, .removeMedia] {
            precondition(store.assign(playback, to: action) != nil)
        }
        for key: KeyEquivalent in ["q", "h", "c", "v", "x", "z", .space, .tab, .leftArrow] {
            precondition(store.assign(KeyboardShortcut(key), to: .settings) != nil)
        }
        let reopened = ShortcutStore(defaults: defaults)
        precondition(reopened.binding(for: .browseGallery).displayLabel == "⌥⌘2")
        precondition(reopened.binding(for: .browseList) == KeyboardShortcut("2"))
        precondition(reopened.assign(list, to: .browseList) == nil)
        precondition(reopened.binding(for: .browseGallery) == alternate)
        reopened.resetAll()
        precondition(!reopened.matches(.browseGallery, query: "⌥⌘2"))
        precondition(reopened.matches(.browseGallery, query: "⌘2"))
        precondition(!ShortcutStore(defaults: defaults).hasChanges)

        let examples: [(UInt16, String, NSEvent.ModifierFlags, String)] = [
            (123, "\u{F702}", [.numericPad, .function], "←"),
            (126, "\u{F700}", [.shift], "⇧↑"),
            (76, "\u{3}", .numericPad, "↩"),
            (48, "\u{19}", .shift, "⇧Tab"),
            (51, "\u{7F}", .command, "⌘⌫"),
            (35, "p", [.command, .option], "⌥⌘P"),
        ]
        for (code, characters, flags, label) in examples {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                       windowNumber: 0, context: nil, characters: characters,
                                       charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
            precondition(KeyboardShortcut(event: event)?.displayLabel == label, "Key translation: \(label)")
        }
        print("macOS shortcut checks passed for \(ShortcutAction.allCases.count) actions")
    }
}
