import AVFoundation
import Foundation
import iPreviewCore

enum AudioLyrics: Equatable, Sendable {
    struct TimedLine: Equatable, Sendable {
        let seconds: Double
        let text: String
    }

    case timed([TimedLine])
    case text(String)

    static func read(for track: Media) async -> AudioLyrics? {
        guard let url = try? track.readableURL() else { return nil }
        let sidecar = url.deletingPathExtension().appendingPathExtension("lrc")
        if let text = localText(at: sidecar), !Task.isCancelled,
           let lyrics = parse(text) {
            return lyrics
        }

        let asset = AVURLAsset(url: url)
        guard let metadata = try? await asset.load(.metadata) else { return nil }
        for item in metadata
        where item.identifier == .iTunesMetadataLyrics || item.identifier == .id3MetadataUnsynchronizedLyric {
            guard !Task.isCancelled else { return nil }
            if let text = try? await item.load(.stringValue),
               let lyrics = parse(text) {
                return lyrics
            }
        }
        return nil
    }

    static func parse(_ source: String) -> AudioLyrics? {
        var lines: [TimedLine] = []
        var plain: [String] = []
        var offset = 0.0
        for rawLine in source.components(separatedBy: .newlines) {
            var remainder = rawLine[...]
            if remainder.first == "\u{feff}" { remainder.removeFirst() }
            var timestamps: [Double] = []
            while remainder.first == "[", let end = remainder.firstIndex(of: "]") {
                let tag = remainder[remainder.index(after: remainder.startIndex)..<end]
                if let seconds = timestamp(tag) {
                    timestamps.append(seconds)
                } else if tag.hasPrefix("offset:"), let milliseconds = Double(tag.dropFirst(7)), milliseconds.isFinite {
                    offset = milliseconds / 1_000
                } else if !tag.contains(":") {
                    break
                }
                remainder = remainder[remainder.index(after: end)...]
            }
            let text = remainder.trimmingCharacters(in: .whitespaces)
            if timestamps.isEmpty {
                if !text.isEmpty { plain.append(text) }
            } else {
                for seconds in timestamps {
                    lines.append(TimedLine(seconds: seconds, text: text))
                }
            }
        }
        if !lines.isEmpty {
            let sorted = lines.sorted { $0.seconds < $1.seconds }
            return .timed(sorted.map { TimedLine(seconds: max(0, $0.seconds + offset), text: $0.text) })
        }
        return plain.isEmpty ? nil : .text(plain.joined(separator: "\n"))
    }

    private static func timestamp(_ text: Substring) -> Double? {
        let fields = text.split(separator: ":")
        guard fields.count == 2, let minutes = Int(fields[0]), minutes >= 0,
              let seconds = Double(fields[1]), seconds >= 0, seconds < 60 else { return nil }
        return Double(minutes) * 60 + seconds
    }

    private static func localText(at url: URL) -> String? {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              values.isRegularFile == true, values.isSymbolicLink != true,
              let size = values.fileSize, size <= 512 * 1024,
              let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        guard let data = try? file.read(upToCount: 512 * 1024 + 1),
              data.count <= 512 * 1024 else { return nil }
        if let utf8 = String(data: data, encoding: .utf8) { return utf8 }
        if data.starts(with: [0xff, 0xfe]) || data.starts(with: [0xfe, 0xff]) {
            return String(data: data, encoding: .utf16)
        }
        return nil
    }
}
