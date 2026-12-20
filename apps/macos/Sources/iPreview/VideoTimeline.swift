import SwiftUI

struct VideoTimeline<Control: Hashable>: View {
    let video: VideoPlayback
    let focus: FocusState<Control?>.Binding
    let control: Control
    let spacing: CGFloat
    @Binding var showsKeyboardFocus: Bool
    var allowsKeyboardFocus = true
    var seekLabel = "视频进度"
    var showsTimeLabels = true

    @ViewState private var scrubPosition: Double?
    @ViewState private var scrubOrigin: Double?
    @Environment(\.colorSchemeContrast) private var contrast

    private var canSeek: Bool { video.duration > 0 && video.message == nil }
    private var position: Double { scrubPosition ?? scrubOrigin ?? video.elapsed }
    private var drawsKeyboardFocus: Bool { canSeek && showsKeyboardFocus && focus.wrappedValue == control }

    var body: some View {
        let elapsed = videoTimeLabel(position)
        let duration = videoTimeLabel(video.duration)
        let upperBound = canSeek ? video.duration : 1
        HStack(spacing: spacing) {
            if showsTimeLabels {
                ZStack(alignment: .trailing) {
                    Text(duration).hidden().accessibilityHidden(true)
                    Text(elapsed)
                        .accessibilityLabel("播放位置 \(elapsed)")
                }
                .monospacedDigit()
            }

            seekSlider(upperBound: upperBound)
                .transaction {
                    $0.animation = nil
                    $0.disablesAnimations = true
                }

            if showsTimeLabels {
                Text(duration)
                    .monospacedDigit()
                    .accessibilityLabel("总时长 \(duration)")
            }
        }
        .font(.caption)
        .onChange(of: canSeek) { _, enabled in
            if !enabled {
                scrubOrigin = nil
                scrubPosition = nil
            }
        }
    }

    @ViewBuilder
    private func seekSlider(upperBound: Double) -> some View {
        let slider = Slider(value: Binding(
            get: { min(position, upperBound) },
            set: { position in
                if scrubOrigin != nil {
                    scrubPosition = position
                } else {
                    video.seek(position)
                }
            }
        ), in: 0...upperBound, onEditingChanged: { editing in
            showsKeyboardFocus = false
            if editing {
                scrubOrigin = position
            } else {
                if let scrubPosition {
                    video.seek(scrubPosition)
                    self.scrubPosition = nil
                }
                scrubOrigin = nil
                focus.wrappedValue = control
            }
        })
        .labelsHidden()
        .controlSize(.small)
        .accessibilityLabel(seekLabel)
        .disabled(!canSeek)

        if allowsKeyboardFocus {
            slider
                .focusable(canSeek, interactions: .edit)
                .focusEffectDisabled()
                .focused(focus, equals: control)
                .help("\(seekLabel)（时间轴焦点下 \(ShortcutAction.timelineBackward.label) / \(ShortcutAction.timelineForward.label) 微调）")
                .overlay {
                    if drawsKeyboardFocus {
                        Capsule()
                            .strokeBorder(contrast == .increased ? Color.primary : Color.accentColor, lineWidth: 2)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
        } else {
            slider.focusable(false).focusEffectDisabled()
        }
    }
}

extension VideoPlayback {
    func adjustAudioTimeline(_ event: NSEvent, showsKeyboardFocus: inout Bool) -> Bool {
        let offset: Double
        if ShortcutAction.timelineBackward.matches(event) {
            offset = -0.25
        } else if ShortcutAction.timelineForward.matches(event) {
            offset = 0.25
        } else {
            // A native slider otherwise continues to seek with its old arrow keys.
            return event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty
                && (event.specialKey == .leftArrow || event.specialKey == .rightArrow)
        }
        showsKeyboardFocus = true
        seek(elapsed + offset)
        return true
    }
}
