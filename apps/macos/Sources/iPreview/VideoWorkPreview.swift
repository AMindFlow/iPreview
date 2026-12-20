import AppKit
import Carbon.HIToolbox
import SwiftUI
import iPreviewCore

@Observable
final class VideoWorkPreviewSession {
    enum Collectible: Hashable {
        case tape, photos
    }

    struct Album {
        let title: String
        let cover: Media?
        let photos: [Media]
    }

    let work: IndexedVideoWork
    let albums: [Album]
    private(set) var selection = Collectible.tape
    private(set) var selectedAlbum = 0
    private var photoPositions: [Int]
    var workspaceID: UUID?
    var browsing: Bool { workspaceID != nil }
    var hasPhotos: Bool { !albums.isEmpty }
    var album: Album { albums[selectedAlbum] }
    var photoPosition: Int { photoPositions[selectedAlbum] }
    var currentPhoto: Media { album.photos[photoPosition] }

    init(work: IndexedVideoWork) {
        self.work = work
        var albums: [Album] = []
        if !work.browsableSamples.isEmpty {
            albums.append(Album(title: "官方样张", cover: nil, photos: work.browsableSamples))
        }
        albums += work.photoSets.map {
            Album(title: $0.title, cover: $0.cover, photos: $0.photos)
        }
        self.albums = albums
        photoPositions = Array(repeating: 0, count: albums.count)
    }

    func select(_ collectible: Collectible) {
        selection = collectible
    }

    func selectAlbum(_ index: Int) {
        selectedAlbum = index
        select(.photos)
    }

    func stepPhoto(_ direction: Int) {
        let count = album.photos.count
        photoPositions[selectedAlbum] = (photoPosition + direction + count) % count
    }
}

struct VideoWorkPreview: View {
    let session: VideoWorkPreviewSession
    let revision: Int
    let close: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewState private var video = VideoPlayback()
    @ViewState private var overviewVisible = true
    @ViewState private var tapeCover: CGImage?

    var body: some View {
        VStack(spacing: 14) {
            HStack(spacing: 12) {
                Button(action: back) {
                    Image(systemName: session.browsing ? "chevron.left" : "xmark")
                        .frame(width: 28, height: 28)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .previewGlass(in: Circle(), interactive: true)
                .accessibilityLabel(session.browsing ? "返回作品总览" : "退出沉浸模式")
                .help(session.browsing ? "返回作品总览（Esc）" : "退出沉浸模式（Esc）")
                Text(session.work.title)
                    .font(.title2.weight(.semibold))
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
            }
            ZStack {
                if let workspaceID = session.workspaceID {
                    VideoWorkWorkspace(work: session.work, video: video, albums: session.albums,
                                       initialAlbum: session.selectedAlbum,
                                       initialPhotoID: session.hasPhotos ? session.currentPhoto.id : nil,
                                       initialSelection: session.selection,
                                       revision: revision)
                        .id(workspaceID)
                        .transition(.opacity)
                }
                if overviewVisible {
                    VideoWorkOverview(session: session, revision: revision, tapeCover: tapeCover, open: open)
                        .allowsHitTesting(!session.browsing)
                        .accessibilityHidden(session.browsing)
                }
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.regularMaterial)
        .background {
            VideoWorkEvents(handleKey: handleOverlayKey)
                .allowsHitTesting(false)
        }
        .task(id: TapeCoverRequest(workID: session.work.id, revision: revision)) {
            tapeCover = nil
            let work = session.work
            let load = Task.detached(priority: .userInitiated) {
                await MediaImages.cassetteCover(for: work)
            }
            let image = await withTaskCancellationHandler {
                await load.value
            } onCancel: {
                load.cancel()
            }
            if !Task.isCancelled { tapeCover = image }
        }
        .onDisappear { video.stop() }
        .accessibilityIdentifier("video-work-preview")
    }

    private struct TapeCoverRequest: Equatable {
        let workID: Int64
        let revision: Int
    }

    private func open() {
        guard !session.browsing else { return }
        let workspaceID = UUID()
        video.start(session.work.video)
        if reduceMotion {
            overviewVisible = false
            session.workspaceID = workspaceID
        } else {
            withAnimation(.easeInOut(duration: 0.38), completionCriteria: .logicallyComplete) {
                session.workspaceID = workspaceID
            } completion: {
                if session.workspaceID == workspaceID { overviewVisible = false }
            }
        }
    }

    private func back() {
        if session.browsing {
            video.stop()
            overviewVisible = true
            session.workspaceID = nil
        } else {
            close()
        }
    }

    private func handleOverlayKey(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let key = Int(event.keyCode)
        if key == kVK_Escape, modifiers.isEmpty {
            if !event.isARepeat { back() }
            return true
        }
        if !session.browsing, key == kVK_Tab, modifiers.isEmpty || modifiers == .shift {
            if session.hasPhotos && !event.isARepeat {
                session.select(session.selection == .tape ? .photos : .tape)
            }
            return true
        }
        if !session.browsing, key == kVK_Space, modifiers.isEmpty {
            if !event.isARepeat { open() }
            return true
        }
        return false
    }
}

struct VideoWorkColumns<Left: View, Right: View>: View {
    @ViewBuilder let left: () -> Left
    @ViewBuilder let right: () -> Right

    var body: some View {
        GeometryReader { geometry in
            let half = geometry.size.width / 2
            HStack(spacing: 0) {
                left().frame(width: half, height: geometry.size.height)
                right().frame(width: half, height: geometry.size.height)
            }
        }
    }
}

private struct VideoWorkOverview: View {
    let session: VideoWorkPreviewSession
    let revision: Int
    let tapeCover: CGImage?
    let open: () -> Void

    @FocusState private var focused: VideoWorkPreviewSession.Collectible?

    var body: some View {
        Group {
            if session.hasPhotos {
                VideoWorkColumns {
                    tape(inColumns: true)
                } right: {
                    photoPile
                }
            } else {
                tape(inColumns: false)
            }
        }
        .accessibilityIdentifier("video-work-overview")
        .task(id: session.browsing) {
            guard !session.browsing else { return }
            await Task.yield()
            if !Task.isCancelled { focused = session.selection }
        }
        .onChange(of: focused) { _, selection in
            if let selection, !session.browsing { session.select(selection) }
        }
        .onChange(of: session.selection) { _, selection in
            if !session.browsing { focused = selection }
        }
    }

    private func tape(inColumns: Bool) -> some View {
        let fileName = session.work.video.name
        return GeometryReader { geometry in
            let area = geometry.size
            let artworkArea = CGSize(width: inColumns ? area.width : area.width / 2, height: area.height)
            let height = tapeHeight(in: artworkArea)
            let tapeWidth = height * 9 / 16
            VStack(spacing: 15) {
                Button {
                    session.select(.tape)
                    open()
                } label: {
                    TapeCase(cover: tapeCover, height: height, opening: session.browsing)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusable()
                .focusEffectDisabled()
                .focused($focused, equals: .tape)
                .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow],
                            phases: [.down, .repeat]) { _ in .handled }
                .accessibilityLabel(fileName)
                .accessibilityHint("打开沉浸浏览并播放")
                .help("打开沉浸浏览并播放（空格）")
                caption(fileName, selected: focused == .tape)
                    .truncationMode(.middle)
                    .frame(maxWidth: tapeWidth)
                    .help(fileName)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .offset(x: inColumns ? inward(area.width, artworkWidth: tapeWidth) : 0)
        }
    }

    private var photoPile: some View {
        GeometryReader { geometry in
            let half = geometry.size
            let width = pileWidth(in: half)
            VStack(spacing: 15) {
                VideoWorkPhotoPile(session: session, revision: revision, width: width,
                                   open: {
                                       session.select(.photos)
                                       open()
                                   })
                    .focused($focused, equals: .photos)
                    .onKeyPress(keys: [.upArrow, .downArrow], phases: [.down, .repeat]) { press in
                        let next = session.selectedAlbum + (press.key == .upArrow ? -1 : 1)
                        if session.albums.indices.contains(next) { session.selectAlbum(next) }
                        return .handled
                    }
                albumSelector(width: width)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .offset(x: -inward(half.width, artworkWidth: width))
        }
    }

    @ViewBuilder
    private func albumSelector(width: CGFloat) -> some View {
        let labelWidth = max(1, min(width, 230))
        if session.albums.count == 1 {
            caption(session.album.title, selected: focused == .photos)
                .frame(maxWidth: labelWidth)
        } else {
            Menu {
                ForEach(session.albums.indices, id: \.self) { index in
                    Button {
                        session.selectAlbum(index)
                        focused = .photos
                    } label: {
                        if index == session.selectedAlbum {
                            Label(session.albums[index].title, systemImage: "checkmark")
                        } else {
                            Text(session.albums[index].title)
                        }
                    }
                }
            } label: {
                Text(session.album.title)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .frame(maxWidth: labelWidth)
            .help(session.album.title)
            .accessibilityLabel("图册")
            .accessibilityValue(session.album.title)
            .opacity(session.browsing ? 0 : 1)
        }
    }

    private func caption(_ title: String, selected: Bool) -> some View {
        Text(title)
            .font(.callout.weight(.medium))
            .lineLimit(1)
            .padding(.horizontal, 11)
            .padding(.vertical, 4)
            .background(selected ? Color.accentColor.opacity(0.18) : .clear, in: Capsule())
            .opacity(session.browsing ? 0 : 1)
            .accessibilityHidden(true)
    }

    private func tapeHeight(in half: CGSize) -> CGFloat {
        let aspect: CGFloat = 9 / 16
        return min(sqrt(half.width * half.height * 0.4 / aspect), max(1, half.height - 60),
                   max(1, half.width - 54) / aspect)
    }

    private func pileWidth(in half: CGSize) -> CGFloat {
        let aspect: CGFloat = 1.23
        return min(sqrt(half.width * half.height * 0.39 / aspect), max(1, half.height - 68) / aspect,
                   max(1, half.width - 54))
    }

    private func inward(_ halfWidth: CGFloat, artworkWidth: CGFloat) -> CGFloat {
        min(halfWidth * 0.075, max(0, (halfWidth - artworkWidth) / 2 - 24))
    }
}
