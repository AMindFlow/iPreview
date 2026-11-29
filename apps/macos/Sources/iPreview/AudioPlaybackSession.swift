import Observation
import iPreviewCore

@MainActor
@Observable
final class AudioPlaybackSession {
    let playback = VideoPlayback()
    private(set) var album: AudioAlbum?
    private(set) var track: Media?
    private(set) var playsInBackground = false

    func open(_ track: Media, in album: AudioAlbum) {
        playsInBackground = false
        if self.track?.id == track.id {
            self.track = track
        } else {
            select(track)
        }
        self.album = album
    }

    func refreshCatalog(_ indexed: [Media]) {
        guard let track, let album else { return }
        guard let updated = indexed.first(where: { $0.id == track.id && $0.kind == .audio && $0.isAvailable }) else {
            end()
            return
        }
        self.track = updated
        self.album = AudioAlbum(track: updated, ordered: album.tracks, indexed: indexed)
    }

    func continueInBackground() {
        playsInBackground = true
    }

    func leavePreview() {
        guard !playsInBackground, track != nil else { return }
        end()
    }

    func neighbor(by offset: Int) -> Media? {
        guard let track, let tracks = album?.tracks,
              let index = tracks.firstIndex(where: { $0.id == track.id }),
              tracks.indices.contains(index + offset) else { return nil }
        return tracks[index + offset]
    }

    func move(by offset: Int) {
        if let next = neighbor(by: offset) { select(next) }
    }

    func toggle() {
        if playback.isPlaying {
            playback.toggle()
        } else {
            play()
        }
    }

    func play() {
        guard let track, !playback.isPlaying else { return }
        if playback.player.currentItem == nil {
            playback.start(track)
        } else {
            playback.toggle()
        }
    }

    func stopTrack() {
        playback.stop()
    }

    private func select(_ track: Media) {
        self.track = track
        playback.start(track)
    }

    private func end() {
        playback.stop()
        track = nil
        album = nil
        playsInBackground = false
    }
}
