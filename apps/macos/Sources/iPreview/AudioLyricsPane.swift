import SwiftUI
import iPreviewCore

struct AudioLyricsPane: View {
    let track: Media
    let playback: VideoPlayback
    let onSeek: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewState private var lyrics: AudioLyrics?
    @ViewState private var loading = true

    var body: some View {
        VStack(alignment: .leading) {
            if loading {
                ProgressView().controlSize(.small).accessibilityLabel("读取歌词")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                switch lyrics {
                case .timed(let lines):
                    timedLyrics(lines)
                case .text(let text):
                    ScrollView {
                        Text(text)
                            .textSelection(.enabled)
                            .lineSpacing(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 24)
                    }
                case nil:
                    Text("暂无歌词")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .padding(.horizontal, 14)
        .font(.title3)
        .accessibilityIdentifier("audio-lyrics")
        .task {
            let load = Task.detached(priority: .utility) { await AudioLyrics.read(for: track) }
            let resolved = await withTaskCancellationHandler { await load.value } onCancel: { load.cancel() }
            guard !Task.isCancelled else { return }
            lyrics = resolved
            loading = false
        }
    }

    private func timedLyrics(_ lines: [AudioLyrics.TimedLine]) -> some View {
        let current = lines.lastIndex { $0.seconds <= playback.elapsed }
        return ScrollViewReader { reader in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(lines.indices, id: \.self) { index in
                        let line = lines[index]
                        let active = index == current
                        if line.text.isEmpty {
                            Color.clear.frame(height: 22)
                                .id(index)
                                .accessibilityHidden(true)
                        } else {
                            Button {
                                playback.seek(line.seconds)
                                onSeek()
                            } label: {
                                Text(line.text)
                                    .fontWeight(active ? .semibold : .regular)
                                    .foregroundStyle(active ? .primary : .secondary)
                                    .multilineTextAlignment(.leading)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 8)
                                    .background(active ? Color.accentColor.opacity(0.14) : .clear,
                                                in: RoundedRectangle(cornerRadius: 8))
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(active ? .isSelected : [])
                            .id(index)
                        }
                    }
                }
                .padding(.vertical, 30)
            }
            .onChange(of: current, initial: true) { _, index in
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) {
                    reader.scrollTo(index ?? 0, anchor: .center)
                }
            }
        }
    }
}
