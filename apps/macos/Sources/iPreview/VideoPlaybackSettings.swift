import SwiftUI

struct VideoPlaybackSettings: View {
    let video: VideoPlayback
    private static let rates: [Float] = [0.1, 0.25, 0.5, 0.75, 1, 1.25, 1.5, 2, 3, 5, 10]

    var body: some View {
        Menu {
            Menu("倍速") {
                Picker("倍速", selection: Binding(get: { video.rate }, set: { video.setRate($0) })) {
                    ForEach(Self.rates, id: \.self) { rate in
                        Text(rateTitle(rate))
                            .tag(rate)
                            .disabled(!video.supportsRate(rate))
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

    private func rateTitle(_ rate: Float) -> String {
        let title = "\(rate.formatted(.number.precision(.fractionLength(0...2))))×"
        if !video.supportsRate(rate) { return title + "（此视频不支持）" }
        if video.fallback != nil && (rate < 0.25 || rate > 4) { return title + "（无声）" }
        return title
    }
}
