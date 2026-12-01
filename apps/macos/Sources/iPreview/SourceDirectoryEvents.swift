import CoreServices
import Foundation

@MainActor
final class SourceDirectoryEvents {
    private var stream: FSEventStreamRef?
    private let changed: ([String], Bool) -> Void

    private static let rescanFlags = FSEventStreamEventFlags(
        kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagUserDropped
        | kFSEventStreamEventFlagKernelDropped | kFSEventStreamEventFlagEventIdsWrapped
        | kFSEventStreamEventFlagRootChanged | kFSEventStreamEventFlagMount | kFSEventStreamEventFlagUnmount
    )

    init?(path: String, changed: @escaping ([String], Bool) -> Void) {
        self.changed = changed
        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil
        )
        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagWatchRoot | kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes
        )
        guard let stream = FSEventStreamCreate(nil, { _, context, count, paths, eventFlags, _ in
            let changedPaths = unsafeBitCast(paths, to: NSArray.self) as! [String]
            let flags = UnsafeBufferPointer(start: eventFlags, count: count)
            MainActor.assumeIsolated {
                let needsFullRescan = flags.contains { $0 & SourceDirectoryEvents.rescanFlags != 0 }
                Unmanaged<SourceDirectoryEvents>.fromOpaque(context!).takeUnretainedValue()
                    .changed(changedPaths, needsFullRescan)
            }
        }, &context, [path] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.25, flags) else {
            return nil
        }
        FSEventStreamSetDispatchQueue(stream, .main)
        guard FSEventStreamStart(stream) else {
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            return nil
        }
        self.stream = stream
    }

    func close() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }
}
