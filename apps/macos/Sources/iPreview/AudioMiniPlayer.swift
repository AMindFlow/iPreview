import SwiftUI
import iPreviewCore

struct AudioMiniPlayerButton: View {
    let audio: AudioPlaybackSession
    let track: Media
    let album: AudioAlbum
    let open: () -> Void

    private struct ArtworkRequest: Equatable {
        let track: Media
        let album: AudioAlbum
    }

    @State private var showsControls = false
    @State private var cover: (request: ArtworkRequest, image: CGImage?)?
    @State private var albumCover: (album: AudioAlbum, image: CGImage?)?

    var body: some View {
        let request = ArtworkRequest(track: track, album: album)
        Button { showsControls.toggle() } label: {
            AudioAlbumArtwork(image: cover?.request == request ? cover?.image : nil)
                .frame(width: 30, height: 30)
                .clipShape(.rect(cornerRadius: 5))
        }
        .buttonStyle(LibraryIconButtonStyle())
        .accessibilityLabel("后台音乐，\(track.name)")
        .accessibilityIdentifier("audio-mini-player-toggle")
        .help("后台音乐")
        .popover(isPresented: $showsControls, arrowEdge: .trailing) {
            AudioMiniPlayer(audio: audio, track: track) {
                showsControls = false
                open()
            }
            .frame(width: 176)
            .padding(8)
        }
        .task(id: request) { await loadCover(request) }
    }

    private func loadCover(_ request: ArtworkRequest) async {
        let trackLoad = Task.detached(priority: .utility) {
            await AudioArtwork.embedded(in: request.track, limit: 96)
        }
        let trackCover = await withTaskCancellationHandler { await trackLoad.value } onCancel: { trackLoad.cancel() }
        guard !Task.isCancelled else { return }
        if let trackCover {
            cover = (request, trackCover)
            return
        }
        if albumCover?.album != request.album {
            let albumLoad = Task.detached(priority: .utility) { await request.album.cover(limit: 96) }
            let image = await withTaskCancellationHandler { await albumLoad.value } onCancel: { albumLoad.cancel() }
            guard !Task.isCancelled else { return }
            albumCover = (request.album, image)
        }
        cover = (request, albumCover?.image)
    }
}

private struct AudioMiniPlayer: View {
    let audio: AudioPlaybackSession
    let track: Media
    let open: () -> Void

    @FocusState private var focus: Bool?
    @ViewState private var timelineKeyboardFocus = false

    var body: some View {
        VStack(spacing: 5) {
            Button(action: open) {
                HStack(spacing: 6) {
                    Image(systemName: "music.note")
                    Text(URL(fileURLWithPath: track.name).deletingPathExtension().lastPathComponent)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Image(systemName: "arrow.up.forward")
                }
                .font(.caption.weight(.semibold))
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("打开音乐预览")
            .accessibilityLabel("打开音乐预览，\(track.name)")

            HStack(spacing: 4) {
                AudioTransportButton(label: "上一首", icon: "backward.end.fill") { audio.move(by: -1) }
                    .disabled(audio.neighbor(by: -1) == nil)
                AudioTransportButton(label: audio.playback.isPlaying ? "暂停" : "播放",
                                     icon: audio.playback.isPlaying ? "pause.fill" : "play.fill",
                                     action: audio.toggle)
                AudioTransportButton(label: "下一首", icon: "forward.end.fill") { audio.move(by: 1) }
                    .disabled(audio.neighbor(by: 1) == nil)
            }

            VideoTimeline(video: audio.playback, focus: $focus, control: true, spacing: 4,
                          showsKeyboardFocus: $timelineKeyboardFocus, seekLabel: "后台音乐进度",
                          keys: [.leftArrow, .rightArrow]) { press in
                timelineKeyboardFocus = true
                audio.playback.seek(audio.playback.elapsed + (press.key == .leftArrow ? -0.25 : 0.25))
                return .handled
            }
            .id(track.id)

            if let message = audio.playback.message {
                Text(message)
                    .font(.caption2)
                    .foregroundStyle(.red)
                    .lineLimit(1)
                    .help(message)
            }
        }
        .padding(8)
        .background(Color.libraryInk.opacity(0.055), in: RoundedRectangle(cornerRadius: 9))
        .accessibilityIdentifier("audio-mini-player")
    }
}

struct AudioTransportButton: View {
    let label: String
    let icon: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.callout.weight(.semibold))
                .frame(width: 30, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .help(label)
    }
}
