import AppKit
import SwiftUI
import iPreviewCore

struct VideoWorkWorkspace: View {
    let work: IndexedVideoWork
    let video: VideoPlayback
    let albums: [VideoWorkPreviewSession.Album]
    let revision: Int

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewState private var pane: Pane
    @ViewState private var selectedAlbum: Int
    @ViewState private var selectedPhoto: Int64?
    @ViewState private var sort = MediaSort()
    @FocusState private var focus: Control?

    private enum Pane { case video, photos }
    private enum Control: Hashable { case video, photos, albums, sort }

    private var canSeek: Bool { video.duration > 0 && video.message == nil }

    init(work: IndexedVideoWork, video: VideoPlayback, albums: [VideoWorkPreviewSession.Album],
         initialAlbum: Int, initialPhotoID: Int64?, initialSelection: VideoWorkPreviewSession.Collectible,
         revision: Int) {
        self.work = work
        self.video = video
        self.albums = albums
        self.revision = revision
        _selectedAlbum = ViewState(initialValue: initialAlbum)
        _selectedPhoto = ViewState(initialValue: initialPhotoID)
        _pane = ViewState(initialValue: initialSelection == .tape ? .video : .photos)
    }

    var body: some View {
        Group {
            if albums.isEmpty {
                workspace(photos: [])
            } else {
                SortedMedia(request: MediaSortRequest(items: albums[selectedAlbum].photos, sort: sort, revision: revision)) {
                    workspace(photos: $0)
                }
            }
        }
        .task {
            await Task.yield()
            if !Task.isCancelled { focus = pane == .video ? .video : .photos }
        }
        .accessibilityIdentifier("video-work-workspace")
    }

    private func workspace(photos: [Media]) -> some View {
        let position = photos.firstIndex { $0.id == selectedPhoto } ?? 0
        return Group {
            if photos.isEmpty {
                videoPane
            } else {
                VideoWorkColumns {
                    videoPane
                        .modifier(WorkPaneFrame(active: pane == .video, reduceMotion: reduceMotion))
                        .padding(.horizontal, 7)
                } right: {
                    photoPane(photos, position: position)
                        .modifier(WorkPaneFrame(active: pane == .photos, reduceMotion: reduceMotion))
                        .padding(.horizontal, 7)
                }
            }
        }
        .background {
            PreviewEvents { event in
                handle(event, photos: photos, position: position)
            } onClick: { left in
                pane = photos.isEmpty || left ? .video : .photos
            }
            .allowsHitTesting(false)
        }
    }

    private var videoPane: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Text(work.video.name)
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityAddTraits(.isHeader)
                VideoPlaybackSettings(video: video)
            }
            ZStack {
                Color.mediaSurface
                if let message = video.message {
                    PreviewError(message: message)
                } else {
                    VideoPlaybackCanvas(video: video)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipShape(.rect(cornerRadius: 11))
            .contentShape(Rectangle())
            .focusable()
            .focusEffectDisabled()
            .focused($focus, equals: .video)
            .onTapGesture { focus = .video }

            VideoTimeline(video: video, focus: $focus, control: .video, spacing: 8,
                          showsKeyboardFocus: .constant(false), allowsKeyboardFocus: false)
            videoButtons
        }
        .accessibilityIdentifier("video-work-player")
    }

    private var videoButtons: some View {
        HStack(spacing: 17) {
            iconButton("后退 15 秒", symbol: "gobackward.15", disabled: !canSeek,
                       shortcut: pane == .video ? ShortcutAction.workBackward.label : nil) {
                video.seek(video.elapsed - 15)
            }
            iconButton(video.isPlaying ? "暂停视频" : "播放视频", symbol: video.isPlaying ? "pause.fill" : "play.fill",
                       disabled: video.message != nil, shortcut: pane == .video ? ShortcutAction.workPlay.label : nil, action: video.toggle)
            iconButton("前进 15 秒", symbol: "goforward.15", disabled: !canSeek,
                       shortcut: pane == .video ? ShortcutAction.workForward.label : nil) {
                video.seek(video.elapsed + 15)
            }
        }
    }

    private func photoPane(_ photos: [Media], position: Int) -> some View {
        let photo = photos[position]
        return VStack(spacing: 8) {
            HStack(spacing: 8) {
                Picker("图片组", selection: Binding(get: { selectedAlbum }, set: { index in
                    if selectedAlbum != index {
                        selectedPhoto = nil
                        selectedAlbum = index
                    }
                })) {
                    ForEach(albums.indices, id: \.self) { index in
                        Text(albums[index].title).tag(index)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .accessibilityLabel("图片组")
                .help(pane == .photos ? "聚焦图片组（\(ShortcutAction.workAlbums.label)）" : "图片组")
                .focusable()
                .focused($focus, equals: .albums)
                Spacer(minLength: 0)
                MediaSortMenu(sort: Binding(get: { sort }, set: { value in
                    selectedPhoto = photo.id
                    sort = value
                }), focusShortcut: pane == .photos ? ShortcutAction.workSort.label : nil)
                .focusable()
                .focused($focus, equals: .sort)
            }
            ZStack {
                Color.mediaSurface
                PhotoCanvas(media: photo)
                    .id(photo.id)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipShape(.rect(cornerRadius: 11))
            .contentShape(Rectangle())
            .focusable()
            .focusEffectDisabled()
            .focused($focus, equals: .photos)
            .onTapGesture { focus = .photos }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("照片画布")
            .accessibilityIdentifier("video-work-photo")
            HStack(spacing: 8) {
                iconButton("上一张", symbol: "chevron.left", disabled: position == 0,
                           shortcut: pane == .photos ? ShortcutAction.workPreviousPhoto.label : nil) {
                    movePhoto(-1, in: photos, position: position)
                }
                Text(photo.name)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text("\(position + 1) / \(photos.count)")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                iconButton("下一张", symbol: "chevron.right", disabled: position + 1 == photos.count,
                           shortcut: pane == .photos ? ShortcutAction.workNextPhoto.label : nil) {
                    movePhoto(1, in: photos, position: position)
                }
            }
            .font(.caption)
        }
        .accessibilityIdentifier("video-work-photos")
    }

    private func iconButton(_ label: String, symbol: String, disabled: Bool, shortcut: String?,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .frame(width: 25, height: 25)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .accessibilityLabel(label)
        .help(shortcut.map { "\(label)（\($0)）" } ?? label)
    }

    private func movePhoto(_ step: Int, in photos: [Media], position: Int) {
        let next = min(max(position + step, 0), photos.count - 1)
        selectedPhoto = photos[next].id
    }

    private func handle(_ event: NSEvent, photos: [Media], position: Int) -> Bool {
        if ShortcutAction.workSwitch.matches(event) || ShortcutAction.workSwitchBack.matches(event) {
            if !photos.isEmpty && !event.isARepeat {
                pane = pane == .video ? .photos : .video
                focus = pane == .video ? .video : .photos
            }
            return true
        }
        if pane == .photos {
            if ShortcutAction.workPreviousPhoto.matches(event) {
                movePhoto(-1, in: photos, position: position)
            } else if ShortcutAction.workNextPhoto.matches(event) {
                movePhoto(1, in: photos, position: position)
            } else if ShortcutAction.workAlbums.matches(event) {
                focus = .albums
            } else if ShortcutAction.workSort.matches(event) {
                focus = .sort
            } else {
                return false
            }
        } else if ShortcutAction.workPlay.matches(event) {
            if !event.isARepeat { video.toggle() }
        } else if ShortcutAction.workBackward.matches(event) {
            if canSeek { video.seek(video.elapsed - 15) }
        } else if ShortcutAction.workForward.matches(event) {
            if canSeek { video.seek(video.elapsed + 15) }
        } else {
            // Keep native focus from moving in the video pane.
            return event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty
                && (event.specialKey == .upArrow || event.specialKey == .downArrow)
                && !ShortcutAction.workBack.matches(event)
        }
        return true
    }
}

private struct WorkPaneFrame: ViewModifier {
    let active: Bool
    let reduceMotion: Bool

    func body(content: Content) -> some View {
        let border = RoundedRectangle(cornerRadius: 16)
        content
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .previewGlass(in: border)
            .overlay {
                if active {
                    TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion)) { time in
                        let turn = reduceMotion ? 0 : time.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 4) * 90
                        let light = AngularGradient(colors: [.mint, .cyan, .indigo, .pink, .green, .mint],
                                                    center: .center, angle: .degrees(turn))
                        border.strokeBorder(light, lineWidth: 2.3)
                            .shadow(color: .cyan.opacity(0.44), radius: 5)
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
    }
}
