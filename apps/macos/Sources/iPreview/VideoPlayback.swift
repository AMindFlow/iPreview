import AppKit
import AVFoundation
import Observation
import SwiftUI
import iPreviewCore

struct VideoSubtitleTrack: Identifiable, Equatable {
    let id: Int
    let name: String
}

@MainActor
@Observable
final class VideoPlayback {
    let player = AVPlayer()
    private(set) var elapsed: Double = 0
    private(set) var duration: Double = 0
    private(set) var isPlaying = false
    private(set) var message: String?
    private(set) var fallback: VLCPlayback?
    private(set) var rate: Float = 1
    private(set) var subtitleTracks: [VideoSubtitleTrack] = []
    private(set) var selectedSubtitle: Int?

    private var nativeSubtitleGroup: AVMediaSelectionGroup?
    private var subtitleTask: Task<Void, Never>?
    private var requestedSubtitle: (track: VideoSubtitleTrack?, inFallback: Bool)?
    private var itemStatus: NSKeyValueObservation?
    private var playStatus: NSKeyValueObservation?
    private var timeObserver: Any?
    private var failureObserver: NSObjectProtocol?
    private var fallbackClock: Task<Void, Never>?
    private var session: UUID?
    @ObservationIgnored private var videoSeek = VideoSeek()

    func start(_ media: Media) {
        stop()
        do {
            startNative(try media.readableURL(), kind: media.kind)
        } catch {
            showFailure(error.localizedDescription, kind: media.kind)
        }
    }

    private func startNative(_ url: URL, kind: MediaKind) {
        let id = UUID()
        session = id
        let item = AVPlayerItem(url: url)
        player.replaceCurrentItem(with: item)
        player.defaultRate = rate
        if kind == .video {
            subtitleTask = Task { [weak self] in
                let group = try? await item.asset.loadMediaSelectionGroup(for: .legible)
                guard !Task.isCancelled, let self, self.session == id, let group else { return }
                self.nativeSubtitleGroup = group
                self.subtitleTracks = group.options.enumerated().map { index, option in
                    VideoSubtitleTrack(id: index, name: option.displayName)
                }
                self.updateNativeSubtitle(item)
            }
        }
        itemStatus = item.observe(\.status, options: [.initial, .new]) { [weak self] current, _ in
            let status = current.status
            let duration = current.duration.seconds
            let error = current.error?.localizedDescription
            Task { @MainActor [weak self] in
                guard let self, self.session == id else { return }
                if status == .failed {
                    self.nativeFailed(url, kind: kind, error: error)
                } else if duration.isFinite && duration > 0 {
                    self.duration = duration
                }
            }
        }
        playStatus = player.observe(\.timeControlStatus, options: [.initial, .new]) { [weak self] current, _ in
            let playing = current.timeControlStatus != .paused
            Task { @MainActor [weak self] in
                guard self?.session == id else { return }
                self?.isPlaying = playing
            }
        }
        failureObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime, object: item, queue: .main
        ) { [weak self] note in
            let error = (note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? NSError)?.localizedDescription
            Task { @MainActor [weak self] in
                guard let self, self.session == id else { return }
                self.nativeFailed(url, kind: kind, error: error)
            }
        }
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(value: 1, timescale: 8), queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.session == id else { return }
                if let seconds = self.player.currentItem?.duration.seconds, seconds.isFinite, seconds > 0 {
                    self.duration = seconds
                }
                // Read the active player now, rather than applying a time delivered before a seek.
                self.updateElapsed(self.player.currentTime().seconds)
                if let item = self.player.currentItem {
                    self.updateNativeSubtitle(item)
                }
            }
        }
        player.play()
    }

    private func nativeFailed(_ url: URL, kind: MediaKind, error: String?) {
        if kind == .audio {
            stopNative()
            showFailure(error, kind: kind)
        } else {
            startFallback(url, nativeError: error)
        }
    }

    private func startFallback(_ url: URL, nativeError: String?) {
        stopNative()
        elapsed = 0
        duration = 0
        isPlaying = false
        do {
            let fallback = try VLCPlayback(url: url)
            self.fallback = fallback
            if !fallback.setRate(rate) { rate = 1 }
            fallbackClock = Task { @MainActor [weak self] in
                var displayedPicture = false
                var reachedEnd = false
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(125))
                    guard !Task.isCancelled, let self else { return }
                    let state = fallback.state
                    let position = fallback.elapsed
                    displayedPicture = displayedPicture || fallback.hasDisplayedPicture
                    let terminal = state == .ended || state == .stopped
                    // LibVLC reports end before publishing its final counters.
                    let settledEnd = terminal && reachedEnd
                    reachedEnd = terminal
                    // A selected track may have a late first frame. Fail early only when
                    // playback has advanced without a selected video track.
                    let missingVideo = !displayedPicture && (
                        settledEnd ||
                        (state == .playing && position >= 1 && !fallback.hasSelectedVideoTrack)
                    )
                    if fallback.couldNotStart || state == .failed || missingVideo {
                        self.stopFallback()
                        self.showFailure(nativeError)
                        return
                    }
                    let length = fallback.duration
                    if length > 0 { self.duration = length }
                    let reported = state == .ended ? self.duration : position
                    if let next = self.videoSeek.observe(reported, at: ProcessInfo.processInfo.systemUptime,
                                                         playing: state == .playing, rate: Double(self.rate)) {
                        fallback.seek(next.seconds)
                    }
                    self.updateElapsed(reported)
                    self.isPlaying = state.isPlaying
                    self.updateFallbackSubtitles(fallback)
                }
            }
        } catch {
            showFailure(nativeError)
        }
    }

    func toggle() {
        guard message == nil else { return }
        if isPlaying {
            pause()
        } else if let fallback {
            if fallback.state == .ended {
                let url = fallback.url
                stopFallback()
                startFallback(url, nativeError: nil)
            } else {
                fallback.play()
            }
        } else {
            if duration > 0 && elapsed >= duration - 0.1 { seek(0) }
            player.play()
        }
    }

    func supportsRate(_ value: Float) -> Bool {
        guard fallback == nil, let item = player.currentItem, item.status == .readyToPlay else { return true }
        if value < 0.5 { return item.canPlaySlowForward }
        if value > 2 { return item.canPlayFastForward }
        return true
    }

    func setRate(_ value: Float) {
        guard supportsRate(value) else { return }
        if let fallback {
            guard fallback.setRate(value) else { return }
        } else {
            player.defaultRate = value
            if player.timeControlStatus != .paused { player.rate = value }
        }
        rate = value
    }

    func selectSubtitle(_ id: Int?) {
        let track = subtitleTracks.first { $0.id == id }
        guard id == nil || track != nil else { return }
        if let fallback {
            guard fallback.selectSubtitle(id) else { return }
        } else if let item = player.currentItem, let group = nativeSubtitleGroup {
            let option = id.map { group.options[$0] }
            item.select(option, in: group)
        } else {
            return
        }
        requestedSubtitle = (track, fallback != nil)
        selectedSubtitle = id
    }

    private func updateNativeSubtitle(_ item: AVPlayerItem) {
        guard let group = nativeSubtitleGroup else { return }
        let active = item.currentMediaSelection.selectedMediaOption(in: group)
        let selected = group.options.firstIndex { $0 == active }
        if selectedSubtitle != selected { selectedSubtitle = selected }
    }

    private func updateFallbackSubtitles(_ fallback: VLCPlayback) {
        if let tracks = fallback.changedSubtitleTracks() {
            subtitleTracks = tracks
            if !tracks.isEmpty, let requestedSubtitle {
                if let prior = requestedSubtitle.track {
                    if let track = tracks.first(where: {
                        requestedSubtitle.inFallback ? $0.id == prior.id : $0.name == prior.name
                    }) {
                        fallback.selectSubtitle(track.id)
                    }
                } else {
                    fallback.selectSubtitle(nil)
                }
            }
        }
        let selected = fallback.selectedSubtitle
        if selectedSubtitle != selected { selectedSubtitle = selected }
    }

    func prepareToClose() {
        session = nil
        pause()
    }

    private func pause() {
        if let fallback { fallback.pause() } else { player.pause() }
    }

    func seek(_ seconds: Double) {
        guard message == nil, seconds.isFinite, duration > 0 else { return }
        elapsed = min(max(seconds, 0), duration)
        if let request = videoSeek.request(elapsed, at: ProcessInfo.processInfo.systemUptime) {
            submitSeek(request)
        }
    }

    private func submitSeek(_ request: VideoSeek.Request) {
        if let fallback {
            fallback.seek(request.seconds)
        } else if let id = session {
            let time = CMTime(seconds: request.seconds, preferredTimescale: 600)
            player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.session == id else { return }
                    if let next = self.videoSeek.complete(request, at: ProcessInfo.processInfo.systemUptime) {
                        self.submitSeek(next)
                    }
                    self.updateElapsed(self.player.currentTime().seconds)
                }
            }
        }
    }

    private func updateElapsed(_ seconds: Double) {
        if let target = videoSeek.target {
            elapsed = target
        } else if seconds.isFinite {
            elapsed = min(max(0, seconds), max(0, duration))
        }
    }

    func stop() {
        stopNative()
        stopFallback()
        elapsed = 0
        duration = 0
        isPlaying = false
        message = nil
        rate = 1
        requestedSubtitle = nil
    }

    private func stopNative() {
        session = nil
        videoSeek.reset()
        itemStatus = nil
        playStatus = nil
        if let observer = timeObserver { player.removeTimeObserver(observer) }
        if let observer = failureObserver { NotificationCenter.default.removeObserver(observer) }
        timeObserver = nil
        failureObserver = nil
        player.pause()
        player.replaceCurrentItem(with: nil)
        subtitleTask?.cancel()
        subtitleTask = nil
        nativeSubtitleGroup = nil
        subtitleTracks = []
        selectedSubtitle = nil
    }

    private func stopFallback() {
        videoSeek.reset()
        fallbackClock?.cancel()
        fallbackClock = nil
        fallback?.stop()
        fallback = nil
        subtitleTracks = []
        selectedSubtitle = nil
    }

    private func showFailure(_ detail: String?, kind: MediaKind = .video) {
        isPlaying = false
        let type = kind == .audio ? "音频" : "视频"
        message = detail.map { "无法播放此\(type)：\($0)" } ?? "当前播放器无法解码此\(type)。"
    }
}

struct VideoCanvas: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> PlayerSurface {
        let view = PlayerSurface()
        view.wantsLayer = true
        return view
    }

    func updateNSView(_ view: PlayerSurface, context: Context) {
        let layer = view.layer as! AVPlayerLayer
        layer.player = player
    }

    final class PlayerSurface: NSView {
        override func makeBackingLayer() -> CALayer {
            let layer = AVPlayerLayer()
            layer.videoGravity = .resizeAspect
            return layer
        }
    }
}

struct VideoPlaybackCanvas: View {
    let video: VideoPlayback

    var body: some View {
        if let fallback = video.fallback {
            VLCCanvas(surface: fallback.surface)
                .id(ObjectIdentifier(fallback))
                .accessibilityIdentifier("libvlc-video-surface")
        } else {
            VideoCanvas(player: video.player)
        }
    }
}

func videoTimeLabel(_ seconds: Double) -> String {
    let rounded = Int(seconds)
    return String(format: "%d:%02d", rounded / 60, rounded % 60)
}
