import SwiftUI
import iPreviewCore

struct AudioMiniPlayer: View {
    let audio: AudioPlaybackSession
    let track: Media
    let album: AudioAlbum
    let collapsed: Bool
    let open: () -> Void

    @Environment(\.isEnabled) private var isEnabled
    @State private var showsControls = false

    var body: some View {
        AudioTrackArtwork(track: track, album: album, limit: 96) { cover in
            if collapsed {
                Button { showsControls.toggle() } label: {
                    AudioMiniCover(image: cover)
                }
                .buttonStyle(LibraryIconButtonStyle())
                .accessibilityLabel("后台音乐，\(track.name)")
                .accessibilityIdentifier("audio-mini-player-toggle")
                .help("后台音乐")
                .popover(isPresented: $showsControls, arrowEdge: .trailing) {
                    AudioMiniControls(audio: audio, track: track, cover: cover, showsTimeLabels: true) {
                        showsControls = false
                        open()
                    }
                    .frame(width: 176)
                    .padding(8)
                }
            } else {
                AudioMiniControls(audio: audio, track: track, cover: cover, showsTimeLabels: false, open: open)
            }
        }
        .onChange(of: isEnabled) { _, enabled in
            if !enabled { showsControls = false }
        }
    }
}

private struct AudioMiniCover: View {
    let image: CGImage?

    var body: some View {
        AudioAlbumArtwork(image: image)
            .frame(width: 30, height: 30)
            .clipShape(.rect(cornerRadius: 5))
    }
}

private struct AudioMiniControls: View {
    let audio: AudioPlaybackSession
    let track: Media
    let cover: CGImage?
    let showsTimeLabels: Bool
    let open: () -> Void

    @Environment(\.isEnabled) private var isEnabled
    @FocusState private var focus: Bool?
    @ViewState private var timelineKeyboardFocus = false

    var body: some View {
        VStack(spacing: 5) {
            Button(action: open) {
                HStack(spacing: 6) {
                    Text(URL(fileURLWithPath: track.name).deletingPathExtension().lastPathComponent)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Image(systemName: "arrow.up.forward")
                        .foregroundStyle(.secondary)
                    AudioMiniCover(image: cover)
                }
                .font(.caption.weight(.semibold))
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("打开音乐预览")
            .accessibilityLabel("打开音乐预览，\(track.name)")

            HStack(spacing: 2) {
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
                          showsTimeLabels: showsTimeLabels)
                .id(track.id)
                .background {
                    if isEnabled && focus == true {
                        PreviewEvents { event in
                            audio.playback.adjustAudioTimeline(event, showsKeyboardFocus: &timelineKeyboardFocus)
                        }
                        .allowsHitTesting(false)
                    }
                }

            if let message = audio.playback.message {
                Text(message)
                    .font(.caption2)
                    .foregroundStyle(.red)
                    .lineLimit(1)
                    .help(message)
            }
        }
        .padding(6)
        .background(Color.libraryInk.opacity(0.055), in: RoundedRectangle(cornerRadius: 9))
        .accessibilityIdentifier("audio-mini-player")
    }
}

struct AudioTransportButton: View {
    let label: String
    let icon: String
    var shortcut: String? = nil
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
        .help(shortcut.map { "\(label)（\($0)）" } ?? label)
    }
}
