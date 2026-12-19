import AppKit
import SwiftUI
import iPreviewCore

enum ImageSlideState: Equatable {
    case stopped, playing, paused

    mutating func togglePlayback() {
        self = self == .playing ? .paused : .playing
    }

    var action: String {
        switch self {
        case .stopped: "开始自动播放"
        case .playing: "暂停自动播放"
        case .paused: "继续自动播放"
        }
    }
}

struct ImagePreviewControls: View {
    @Binding var comic: Bool
    @Binding var coverSingle: Bool
    @Binding var slideState: ImageSlideState
    @Binding var interval: Double
    let focusCanvas: () -> Void

    @State private var editingInterval = false
    @State private var customInterval = ""

    private var customSeconds: Double? {
        guard let value = try? Double(customInterval, format: .number), (0.5...300).contains(value) else { return nil }
        return value
    }

    var body: some View {
        HStack(spacing: 12) {
            Button {
                comic.toggle()
                focusCanvas()
            } label: {
                Image(systemName: comic ? "book.fill" : "book")
            }
            .help("漫画双页")
            .accessibilityLabel("漫画双页")
            .accessibilityValue(comic ? "已打开" : "已关闭")

            if comic {
                Button {
                    coverSingle.toggle()
                    focusCanvas()
                } label: {
                    Label(coverSingle ? "首页单页" : "首页双页", systemImage: "arrow.left.arrow.right")
                }
                .help("切换首页的单双页配对")
            }

            Divider().frame(height: 14)

            Button {
                slideState.togglePlayback()
                focusCanvas()
            } label: {
                Image(systemName: slideState == .playing ? "pause.fill" : "play.fill")
            }
            .help("\(slideState.action)（\(ShortcutAction.slideshow.label)）")
            .accessibilityLabel(slideState.action)

            if slideState != .stopped {
                Button {
                    slideState = .stopped
                    focusCanvas()
                } label: {
                    Image(systemName: "stop.fill")
                }
                .help("停止自动播放")
                .accessibilityLabel("停止自动播放")
            }

            Menu {
                ForEach([1, 2, 3, 5, 10], id: \.self) { seconds in
                    Button("\(seconds) 秒") {
                        interval = Double(seconds)
                        focusCanvas()
                    }
                }
                Button("自定义…") {
                    customInterval = interval.formatted(.number)
                    editingInterval = true
                }
            } label: {
                Text("\(interval, format: .number) 秒")
                    .monospacedDigit()
            }
            .fixedSize()
            .menuStyle(.borderlessButton)
            .help("设置每张图片的停留时间")
            .accessibilityLabel("播放间隔")
            .accessibilityValue("\(interval, format: .number) 秒")
        }
        .buttonStyle(.borderless)
        .font(.callout)
        .padding(.horizontal, 12)
        .frame(height: 40)
        .previewGlass(in: Capsule(), interactive: true)
        .alert("播放间隔", isPresented: $editingInterval) {
            TextField("0.5 至 300 秒", text: $customInterval)
            Button("取消", role: .cancel) { focusCanvas() }
            Button("确定") {
                if let customSeconds { interval = customSeconds }
                focusCanvas()
            }
            .disabled(customSeconds == nil)
        } message: {
            Text("输入 0.5 至 300 秒。")
        }
    }
}
