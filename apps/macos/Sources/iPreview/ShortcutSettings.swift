import AppKit
import SwiftUI

struct ShortcutSettings: View {
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @FocusState private var searching: Bool
    @State private var waitingForKey = false
    @State private var recording: ShortcutAction?
    @State private var failure: String?
    @State private var confirmingReset = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("快捷键").font(.title2.bold())
                Spacer()
                TextField("搜索动作、场景或按下组合键", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .focused($searching)
                    .frame(width: 220)
                    .onChange(of: searching) { if !searching { waitingForKey = false } }
                    .background(KeyCapture(receive: lookup))
                Button(waitingForKey ? "请按键…" : "按键查找") {
                    searching = true
                    waitingForKey.toggle()
                }
                .help("按一次要查找的键，包括空格、方向键和编辑键。再次点击取消。")
            }
            Text("点按键位即可更改。互斥场景可共用键位，系统和文本编辑键受保护。")
                .font(.callout)
                .foregroundStyle(.secondary)
            let sections = filteredSections
            if sections.isEmpty {
                ContentUnavailableView.search(text: query)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(sections, id: \.group) { section in
                            Text(section.group.rawValue)
                                .font(.headline)
                                .accessibilityAddTraits(.isHeader)
                                .padding(.top, 6)
                            ForEach(section.actions, id: \.self) { action in
                                row(action)
                            }
                            if let fixed = section.fixed {
                                Label(fixed, systemImage: "lock")
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Divider()
                        }
                    }
                    .padding(.trailing, 12)
                }
                .id(query)
            }
            if let failure {
                Text(failure).foregroundStyle(.red).accessibilityAddTraits(.updatesFrequently)
            }
            HStack {
                Button("全部恢复默认…") { confirmingReset = true }
                    .disabled(!ShortcutStore.shared.hasChanges)
                Spacer()
                Button("关闭") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .help("关闭（Esc）")
            }
        }
        .padding(24)
        .onChange(of: query) { failure = nil }
        .alert("恢复全部默认快捷键？", isPresented: $confirmingReset) {
            Button("恢复默认", role: .destructive) {
                ShortcutStore.shared.resetAll()
                failure = nil
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("所有场景的自定义键位都将被清除。")
        }
        .sheet(item: $recording) { action in
            ShortcutRecorder(action: action)
        }
    }

    private func lookup(_ event: NSEvent) -> Bool {
        guard searching, (event.window?.firstResponder as? NSTextView)?.hasMarkedText() != true,
              let key = KeyboardShortcut(event: event),
              waitingForKey || key.isLookupCombination else { return false }
        if !event.isARepeat {
            query = key.displayLabel
            waitingForKey = false
        }
        return true
    }

    private var filteredSections: [(group: ShortcutGroup, actions: [ShortcutAction], fixed: String?)] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return ShortcutGroup.allCases.compactMap { group in
            let all = term.isEmpty || group.rawValue.localizedStandardContains(term)
            let actions = group.actions.filter { all || ShortcutStore.shared.matches($0, query: term) }
            let fixed = group.fixedKeys.flatMap { all || $0.localizedStandardContains(term) ? $0 : nil }
            return actions.isEmpty && fixed == nil ? nil : (group, actions, fixed)
        }
    }

    private func row(_ action: ShortcutAction) -> some View {
        let definition = action.definition
        return HStack {
            Text(definition.title)
            Spacer()
            Button(action.label) {
                failure = nil
                recording = action
            }
            .frame(minWidth: 90)
            .accessibilityLabel("修改\(definition.title)快捷键")
            .accessibilityValue(action.label)
            .help("更改快捷键，默认 \(definition.initial.displayLabel)")
            Button {
                failure = ShortcutStore.shared.assign(definition.initial, to: action)
            } label: {
                Image(systemName: "arrow.counterclockwise")
            }
            .buttonStyle(.borderless)
            .disabled(action.shortcut == definition.initial)
            .accessibilityLabel("恢复\(definition.title)默认快捷键")
            .help("恢复为 \(definition.initial.displayLabel)")
        }
    }
}

extension ShortcutAction: Identifiable {
    var id: Self { self }
}

private struct ShortcutRecorder: View {
    let action: ShortcutAction
    @Environment(\.dismiss) private var dismiss
    @State private var error: String?

    var body: some View {
        VStack(spacing: 16) {
            Text(action.definition.title).font(.headline)
            Text("请按下新快捷键").font(.title2)
            Text("当前 \(action.label)  ·  默认 \(action.definition.initial.displayLabel)")
                .foregroundStyle(.secondary)
            if let error {
                Text(error).foregroundStyle(.red).accessibilityAddTraits(.updatesFrequently)
            }
            Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
        }
        .multilineTextAlignment(.center)
        .padding(28)
        .frame(width: 390)
        .background(KeyCapture { event in
            guard !event.isARepeat else { return true }
            guard let binding = KeyboardShortcut(event: event) else {
                error = "无法识别该键位，请重新录入。"
                return true
            }
            if binding == .cancelAction { dismiss(); return true }
            if let reason = ShortcutStore.shared.assign(binding, to: action) {
                error = "\(binding.displayLabel) · \(reason)"
            } else {
                dismiss()
            }
            return true
        })
    }
}

// Handle only keys claimed by this window before menu key equivalents and default buttons.
struct KeyCapture: NSViewRepresentable {
    let receive: (NSEvent) -> Bool

    func makeNSView(context: Context) -> CaptureView { CaptureView() }
    func updateNSView(_ view: CaptureView, context: Context) { view.receive = receive }
    static func dismantleNSView(_ view: CaptureView, coordinator: ()) { view.stop() }

    final class CaptureView: NSView {
        var receive: ((NSEvent) -> Bool)?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let window = self.window, event.window === window,
                      window.attachedSheet == nil else { return event }
                return self.receive?(event) == true ? nil : event
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }
}
