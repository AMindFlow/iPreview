import SwiftUI
import iPreviewCore

struct MediaSortMenu: View {
    @Binding var sort: MediaSort
    var focusShortcut: String? = nil

    var body: some View {
        Menu {
            Section("排序方式") {
                Picker("排序方式", selection: field) {
                    ForEach(MediaSort.Field.allCases, id: \.self) { field in
                        Text(field.title).tag(field)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }
            Section("排列顺序") {
                Picker("排列顺序", selection: $sort.descending) {
                    Text("升序").tag(false)
                    Text("降序").tag(true)
                }
                .pickerStyle(.inline)
                .labelsHidden()
                .disabled(sort.field == .original)
            }
        } label: {
            Image(systemName: "slider.horizontal.3")
                .frame(width: 25, height: 25)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("文件排序")
        .accessibilityIdentifier("media-sort")
        .help(focusShortcut.map { "聚焦文件排序（\($0)）" } ?? "文件排序")
    }

    private var field: Binding<MediaSort.Field> {
        Binding(get: { sort.field }, set: { field in
            if field == .original {
                sort = MediaSort()
            } else {
                sort.field = field
            }
        })
    }
}

struct MediaSortRequest: Equatable {
    let items: [Media]
    let sort: MediaSort
    var revision = 0

    func ordered() async -> [Media] {
        guard sort.needsFileFacts else { return sort.arrange(items) }
        let worker = Task.detached(priority: .utility) { [items, sort] in sort.arrange(items) }
        return await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
        }
    }
}

struct SortedMedia<Content: View>: View {
    private struct Measurement {
        let media: Media
        let facts: MediaFileFacts
    }

    private struct Completion {
        let request: MediaSortRequest
        let order: [Media]
        let measurements: [Int64: Measurement]
    }

    let request: MediaSortRequest
    @ViewBuilder let content: ([Media], Bool) -> Content
    @ViewState private var completed: Completion?

    init(request: MediaSortRequest, @ViewBuilder content: @escaping ([Media]) -> Content) {
        self.init(request: request) { items, _ in content(items) }
    }

    init(request: MediaSortRequest, @ViewBuilder content: @escaping ([Media], Bool) -> Content) {
        self.request = request
        self.content = content
    }

    var body: some View {
        let cached = completed?.request.revision == request.revision ? completed?.measurements ?? [:] : [:]
        let missing = request.sort.needsFileFacts ? request.items.filter {
            $0.isAvailable && cached[$0.id]?.media != $0
        } : []
        let displayed = completed.flatMap { $0.request == request ? $0.order : nil }
            ?? order(using: cached)
        content(displayed, completed?.request == request || missing.isEmpty)
            .task(id: request) {
                guard request.sort.field != .original, completed?.request != request, !Task.isCancelled else { return }
                var measurements = cached
                if !missing.isEmpty {
                    let worker = Task.detached(priority: .utility) { MediaSort.measure(missing) }
                    let facts = await withTaskCancellationHandler {
                        await worker.value
                    } onCancel: {
                        worker.cancel()
                    }
                    guard !Task.isCancelled else { return }
                    for item in missing {
                        if let measured = facts[item.id] {
                            measurements[item.id] = Measurement(media: item, facts: measured)
                        }
                    }
                }
                completed = Completion(request: request,
                                       order: missing.isEmpty ? displayed : order(using: measurements),
                                       measurements: measurements)
            }
    }

    private func order(using measurements: [Int64: Measurement]) -> [Media] {
        guard request.sort.needsFileFacts else { return request.sort.arrange(request.items) }
        var facts: [Int64: MediaFileFacts] = [:]
        for item in request.items {
            if let measurement = measurements[item.id], measurement.media == item {
                facts[item.id] = measurement.facts
            }
        }
        return request.sort.arrange(request.items, fileFacts: facts)
    }
}
