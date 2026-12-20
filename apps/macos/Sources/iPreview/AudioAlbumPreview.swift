import SwiftUI
import iPreviewCore

struct AudioAlbumPreview: View {
    let session: PreviewSession
    let album: AudioAlbum
    let audio: AudioPlaybackSession
    let close: (Int64) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewState private var timelineKeyboardFocus = false
    @ViewState private var showsLyrics = false
    @ViewState private var showsQueue = false
    @ViewState private var locked = false
    @FocusState private var focus: Focus?

    private enum Focus: Hashable { case deck, timeline }

    private struct Selection: Equatable {
        let track: Media
        let album: AudioAlbum
    }

    private var track: Media { session.media }
    private var playback: VideoPlayback { audio.playback }
    private var trackTitle: String { URL(fileURLWithPath: track.name).deletingPathExtension().lastPathComponent }

    var body: some View {
        GeometryReader { geometry in
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    VStack(spacing: 0) {
                        layoutControls
                        stage
                    }
                    if showsQueue {
                        Divider()
                        trackList
                            .frame(width: min(306, max(188, geometry.size.width * 0.23)))
                    }
                }
                .frame(maxHeight: .infinity)
                Divider()
                transport
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .focusable()
        .focusEffectDisabled()
        .focused($focus, equals: .deck)
        .background { PreviewEvents(handleKey: handleKey).allowsHitTesting(false) }
        .focusedSceneValue(\.previewPlayAction, session.closingSelection == nil ? audio.play : nil)
        .task {
            await Task.yield()
            if session.closingSelection == nil { focus = .deck }
        }
        .onChange(of: Selection(track: track, album: album), initial: true) { _, selection in
            guard session.closingSelection == nil else { return }
            audio.open(selection.track, in: selection.album)
        }
        .onChange(of: session.closingSelection) { _, selection in
            if let selection { close(selection) }
        }
        .onChange(of: focus) { _, next in
            if next != .timeline { timelineKeyboardFocus = false }
        }
        .accessibilityIdentifier("audio-album-preview")
    }

    private var layoutControls: some View {
        HStack(spacing: 4) {
            Spacer()
            AudioTransportButton(label: showsLyrics ? "隐藏歌词" : "显示歌词",
                                 icon: showsLyrics ? "quote.bubble.fill" : "quote.bubble") {
                withAnimation(layoutAnimation) { showsLyrics.toggle() }
                focus = .deck
            }
            .accessibilityIdentifier("audio-lyrics-toggle")
            if !showsQueue {
                queueToggle
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
    }

    private var layoutAnimation: Animation? { reduceMotion ? nil : .easeInOut(duration: 0.22) }

    private var queueToggle: some View {
        let label = showsQueue ? "收起曲目列表" : "展开曲目列表"
        return Button {
            withAnimation(layoutAnimation) { showsQueue.toggle() }
            focus = .deck
        } label: {
            AudioQueueIcon(showsArrow: showsQueue)
                .frame(width: 30, height: 26)
        }
        .buttonStyle(LibraryIconButtonStyle())
        .accessibilityIdentifier("audio-queue-toggle")
        .accessibilityLabel(label)
        .help(label)
    }

    private var stage: some View {
        AudioTrackArtwork(track: track, album: album, limit: 1200) { artwork in
            GeometryReader { geometry in
                if showsLyrics {
                    let sidePadding: CGFloat = 17
                    let gap: CGFloat = 11
                    let columnWidth = max(0, (geometry.size.width - 2 * sidePadding - gap) / 2)
                    let deckWidth = min(460, columnWidth, geometry.size.height * 1.03)
                    HStack(spacing: gap) {
                        deck(artwork: artwork)
                            .frame(width: deckWidth)
                            .frame(width: columnWidth, height: geometry.size.height)
                        AudioLyricsPane(track: track, playback: playback, onSeek: { focus = .deck })
                            .id(track.id)
                            .frame(width: columnWidth, height: geometry.size.height)
                    }
                    .padding(.horizontal, sidePadding)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    let deckWidth = min(850, geometry.size.width * 0.83, geometry.size.height * 1.13)
                    deck(artwork: artwork)
                        .frame(width: deckWidth)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
    }

    private func deck(artwork: CGImage?) -> some View {
        RecordDeck(artwork: artwork, isPlaying: playback.isPlaying)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
            .onTapGesture { focus = .deck }
    }

    private var trackList: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("曲目列表")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.leading, 7)
                Spacer()
                queueToggle
            }
            ScrollViewReader { scroll in
                ScrollView {
                    LazyVStack(spacing: 3) {
                        ForEach(Array(album.tracks.enumerated()), id: \.element.id) { offset, media in
                            let selected = media.id == track.id
                            Button {
                                selectTrack(media)
                            } label: {
                                HStack(spacing: 8) {
                                    MediaThumbnail(media: media)
                                        .frame(width: 32, height: 32)
                                        .clipShape(.rect(cornerRadius: 5))
                                    Text(URL(fileURLWithPath: media.name).deletingPathExtension().lastPathComponent)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    Spacer(minLength: 0)
                                    if selected {
                                        Image(systemName: "waveform")
                                            .foregroundStyle(Color.accentColor)
                                            .font(.caption)
                                            .accessibilityHidden(true)
                                    }
                                }
                                .padding(5)
                                .background(selected ? Color.accentColor.opacity(0.14) : .clear,
                                            in: RoundedRectangle(cornerRadius: 7))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(media.name)
                            .accessibilityValue("第 \(offset + 1) 首")
                            .accessibilityAddTraits(selected ? .isSelected : [])
                            .help(media.name)
                            .id(media.id)
                        }
                    }
                }
                .onChange(of: track.id, initial: true) { _, id in scroll.scrollTo(id) }
            }
        }
        .padding(.horizontal, 11)
        .padding(.top, 7)
        .padding(.bottom, 14)
        .frame(maxHeight: .infinity)
        .background(.thinMaterial)
        .accessibilityIdentifier("audio-queue")
    }

    private var transport: some View {
        VStack(spacing: 5) {
            if let message = playback.message {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .lineLimit(2)
                    .accessibilityIdentifier("audio-playback-error")
            }
            HStack(spacing: 12) {
                HStack(spacing: 3) {
                    AudioTransportButton(label: "上一首", icon: "backward.end.fill",
                                         shortcut: locked ? ShortcutAction.previousTrack.label : nil) { moveTrack(by: -1) }
                        .disabled(audio.neighbor(by: -1) == nil)
                    AudioTransportButton(label: playback.isPlaying ? "暂停" : "播放",
                                         icon: playback.isPlaying ? "pause.fill" : "play.fill",
                                         shortcut: locked ? ShortcutAction.previewPlay.label : nil, action: toggle)
                    AudioTransportButton(label: "停止", icon: "stop.fill") {
                        audio.stopTrack()
                        focus = .deck
                    }
                    .disabled(playback.player.currentItem == nil && playback.message == nil && playback.elapsed == 0)
                    AudioTransportButton(label: "下一首", icon: "forward.end.fill",
                                         shortcut: locked ? ShortcutAction.nextTrack.label : nil) { moveTrack(by: 1) }
                        .disabled(audio.neighbor(by: 1) == nil)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(trackTitle).font(.callout.weight(.semibold)).lineLimit(1)
                    Text(album.name).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                .frame(minWidth: 80, maxWidth: 148, alignment: .leading)

                VideoTimeline(video: playback, focus: $focus, control: .timeline, spacing: 8,
                              showsKeyboardFocus: $timelineKeyboardFocus, seekLabel: "音频进度")
                    .id(track.id)

                AudioTransportButton(label: locked ? "解除锁定" : "锁定音乐", icon: locked ? "lock.fill" : "lock.open",
                                     shortcut: ShortcutAction.previewLock.label, action: toggleLock)
                    .foregroundStyle(locked ? Color.accentColor : Color.primary)
                    .accessibilityValue(locked ? "已锁定" : "未锁定")
                    .accessibilityIdentifier("audio-playback-lock")

                AudioTransportButton(label: "在后台播放", icon: "rectangle.inset.bottomleft.filled") {
                    audio.continueInBackground()
                    session.dismiss()
                }
                .accessibilityIdentifier("audio-background-playback")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(.bar)
    }

    private func toggleLock() {
        locked.toggle()
        focus = .deck
    }

    private func toggle() {
        audio.toggle()
        focus = .deck
    }

    private func moveTrack(by offset: Int) {
        if let next = audio.neighbor(by: offset) { selectTrack(next) }
    }

    private func selectTrack(_ media: Media) {
        guard session.closingSelection == nil else { return }
        if media.id == track.id {
            audio.play()
        } else {
            session.selectAudioTrack(media)
        }
        focus = .deck
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        guard session.closingSelection == nil else { return false }
        if ShortcutAction.previewExit.matches(event) {
            if !event.isARepeat { session.dismiss() }
        } else if ShortcutAction.previewLock.matches(event) {
            if !event.isARepeat { toggleLock() }
        } else if locked, ShortcutAction.previewPlay.matches(event) {
            if !event.isARepeat { toggle() }
        } else if !locked, ShortcutAction.previewDismiss.matches(event) {
            if !event.isARepeat { session.dismiss() }
        } else if locked, ShortcutAction.previousTrack.matches(event) {
            moveTrack(by: -1)
        } else if locked, ShortcutAction.nextTrack.matches(event) {
            moveTrack(by: 1)
        } else if !locked, let direction = ShortcutAction.previewDirection(for: event, timelineFocused: focus == .timeline) {
            if let index = session.layout.neighbor(of: session.index, toward: direction, count: session.items.count) {
                session.moveFromAudio(to: index)
            }
        } else if focus == .timeline {
            return playback.adjustAudioTimeline(event, showsKeyboardFocus: &timelineKeyboardFocus)
        } else if locked, ShortcutAction.previewBackward.matches(event) {
            playback.seek(playback.elapsed - 15)
        } else if locked, ShortcutAction.previewForward.matches(event) {
            playback.seek(playback.elapsed + 15)
        } else {
            return false
        }
        return true
    }
}

private struct AudioQueueIcon: View {
    let showsArrow: Bool

    var body: some View {
        Path { path in
            path.addRoundedRect(in: CGRect(x: 1, y: 1, width: 17, height: 12),
                                cornerSize: CGSize(width: 2, height: 2))
            path.move(to: CGPoint(x: 13, y: 1))
            path.addLine(to: CGPoint(x: 13, y: 13))
            if showsArrow {
                path.move(to: CGPoint(x: 4, y: 7))
                path.addLine(to: CGPoint(x: 10, y: 7))
                path.move(to: CGPoint(x: 7.5, y: 4.5))
                path.addLine(to: CGPoint(x: 10, y: 7))
                path.addLine(to: CGPoint(x: 7.5, y: 9.5))
            }
        }
        .stroke(style: StrokeStyle(lineWidth: 1.25, lineCap: .round, lineJoin: .round))
        .frame(width: 19, height: 14)
        .accessibilityHidden(true)
    }
}

struct AudioTrackArtwork<Content: View>: View {
    let track: Media
    let album: AudioAlbum
    let limit: Int
    @ViewBuilder let content: (CGImage?) -> Content

    private struct Request: Equatable {
        let track: Media
        let album: AudioAlbum
    }

    @State private var cover: (request: Request, image: CGImage?)?
    @State private var albumCover: (album: AudioAlbum, image: CGImage?)?

    var body: some View {
        let request = Request(track: track, album: album)
        content(cover?.request == request ? cover?.image : nil)
            .task(id: request) { await loadCover(request) }
    }

    private func loadCover(_ request: Request) async {
        let trackLoad = Task.detached(priority: .utility) { [track = request.track, limit] in
            await AudioArtwork.embedded(in: track, limit: limit)
        }
        let trackCover = await withTaskCancellationHandler { await trackLoad.value } onCancel: { trackLoad.cancel() }
        guard !Task.isCancelled else { return }
        if let trackCover {
            cover = (request, trackCover)
            return
        }
        if albumCover?.album != request.album {
            let albumLoad = Task.detached(priority: .utility) { [album = request.album, limit] in
                await album.cover(limit: limit)
            }
            let image = await withTaskCancellationHandler { await albumLoad.value } onCancel: { albumLoad.cancel() }
            guard !Task.isCancelled else { return }
            albumCover = (request.album, image)
        }
        cover = (request, albumCover?.image)
    }
}

struct AudioAlbumArtwork: View {
    let image: CGImage?

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Color.mediaSurface
                if let image {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .scaledToFit()
                } else {
                    Image(systemName: "music.note")
                        .font(.system(size: min(32, geometry.size.height * 0.3), weight: .light))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .accessibilityHidden(true)
    }
}

struct AudioAlbumCardArtwork: View {
    let album: AudioAlbum
    let revision: Int

    private struct Request: Equatable {
        let album: AudioAlbum
        let revision: Int
    }

    @ViewState private var image: CGImage?

    var body: some View {
        AudioAlbumArtwork(image: image)
            .task(id: Request(album: album, revision: revision)) {
                let load = Task.detached(priority: .utility) { await album.cover(limit: 520) }
                let resolved = await withTaskCancellationHandler { await load.value } onCancel: { load.cancel() }
                if !Task.isCancelled { image = resolved }
            }
    }
}
