import SwiftUI

struct VideoPlaybackSettings: View {
    let video: VideoPlayback
    private static let rates: [Float] = [0.5, 0.75, 1, 1.25, 1.5, 2]

    var body: some View {
        Menu {
            Menu("倍速") {
                Picker("倍速", selection: Binding(get: { video.rate }, set: { video.setRate($0) })) {
                    ForEach(Self.rates, id: \.self) { rate in
                        Text("\(rate.formatted(.number.precision(.fractionLength(0...2))))×").tag(rate)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }
            if video.subtitleTracks.isEmpty {
                Text("没有内嵌字幕")
            } else {
                Menu("字幕") {
                    Picker("字幕", selection: Binding(get: { video.selectedSubtitle }, set: { video.selectSubtitle($0) })) {
                        Text("关闭").tag(Int?.none)
                        ForEach(video.subtitleTracks) { track in
                            Text(track.name).tag(Optional(track.id))
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }
            }
        } label: {
            Image(systemName: "gearshape")
                .frame(width: 25, height: 25)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(video.message != nil)
        .accessibilityLabel("播放设置")
        .accessibilityIdentifier("video-playback-settings")
        .help("播放设置")
    }
}
