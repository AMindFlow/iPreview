import Foundation
import ImageIO

// Replace only the Exif APP1 segment. Retain the TIFF payload at its original offsets,
// appending new directories so that opaque metadata and embedded previews are not relocated.
struct PhotoJPEG {
    let taken: String?
    let coordinates: (Double, Double)?

    func updating(_ input: Data) throws -> Data {
        let unsupported = Mp3EditError.unsupportedContainer
        guard input.startIndex == 0, input.starts(with: [0xff, 0xd8]), input.suffix(2) == Data([0xff, 0xd9]),
              let source = CGImageSourceCreateWithData(input as CFData, nil),
              CGImageSourceGetType(source) as String? == "public.jpeg",
              CGImageSourceGetCount(source) == 1, CGImageSourceGetStatus(source) == .statusComplete else { throw unsupported }
        let signature: [UInt8] = [0x45, 0x78, 0x69, 0x66, 0, 0]
        var found: Range<Int>?
        var start = 2
        var insertion = 2
        while start + 4 <= input.count {
            guard input[start] == 0xff else { throw unsupported }
            let marker = input[start + 1]
            if marker == 0xda { break }
            let end = start + 2 + Int(input[start+2]) * 256 + Int(input[start+3])
            guard end >= start + 4, end <= input.count else { throw unsupported }
            let segment = input[(start + 4)..<end]
            if marker == 0xe0 { insertion = end }
            if marker == 0xe1 && segment.starts(with: signature) {
                guard found == nil else { throw unsupported }
                found = start..<end
            }
            // Multi-picture and motion-photo offsets may be absolute.
            if marker == 0xe2 && segment.starts(with: [77, 80, 70, 0]) { throw unsupported }
            if marker == 0xe1 && (segment.range(of: Data("MotionPhoto".utf8)) != nil ||
                segment.range(of: Data("MicroVideo".utf8)) != nil) { throw unsupported }
            start = end
        }
        guard start + 4 <= input.count, input[start + 1] == 0xda else { throw unsupported }
        let range = found ?? insertion..<insertion
        var tiff: [UInt8] = found.map { Array(input[$0].dropFirst(10)) } ?? [77,77,0,42,0,0,0,8,0,0,0,0,0,0]
        let limit = tiff.count
        let little = tiff.starts(with: [73,73,42,0])
        guard little || tiff.starts(with: [77,77,0,42]) else { throw unsupported }
        func decode(_ bytes: ArraySlice<UInt8>) -> Int {
            little ? bytes.reversed().reduce(0) { $0 * 256 + Int($1) } : bytes.reduce(0) { $0 * 256 + Int($1) }
        }
        func encoded(_ n: Int, _ length: Int = 4) -> [UInt8] {
            (0..<length).map { UInt8(truncatingIfNeeded: n >> (8 * (little ? $0 : length - 1 - $0))) }
        }
        typealias Entries = [Int: [UInt8]]
        func read(_ pos: Int) throws -> (Entries, Int) {
            guard pos >= 8, pos + 6 <= limit else { throw unsupported }
            let count = decode(tiff[pos..<(pos+2)])
            let end = pos + 2 + count * 12
            guard end + 4 <= limit else { throw unsupported }
            var values = Entries()
            for i in stride(from: pos+2, to: end, by: 12) {
                let tag = decode(tiff[i..<(i+2)])
                guard values[tag] == nil else { throw unsupported }
                values[tag] = Array(tiff[(i+2)..<(i+12)])
            }
            return (values, decode(tiff[end..<(end+4)]))
        }
        func append(_ bytes: [UInt8]) -> Int {
            if !tiff.count.isMultiple(of: 2) { tiff.append(0) }
            let offset = tiff.count
            tiff += bytes
            return offset
        }
        func field(_ type: Int, _ count: Int, _ data: [UInt8]) -> [UInt8] {
            let value = data.count > 4 ? encoded(append(data)) : data + [UInt8](repeating: 0, count: 4-data.count)
            return encoded(type, 2) + encoded(count) + value
        }
        func directory(_ tags: Entries, next: Int = 0) -> Int {
            var bytes = encoded(tags.count, 2)
            for (tag, value) in tags.sorted(by: { $0.key < $1.key }) {
                bytes += encoded(tag, 2) + value
            }
            return append(bytes + encoded(next))
        }
        guard limit >= 8 else { throw unsupported }
        var (root, next) = try read(decode(tiff[4..<8]))
        func edit(_ tag: Int, _ change: (inout Entries) -> Void) throws {
            var entries = Entries()
            if let pointer = root[tag] {
                guard pointer.starts(with: encoded(4, 2) + encoded(1)) else { throw unsupported }
                let (current, tail) = try read(decode(pointer[6..<10]))
                guard tail == 0 else { throw unsupported }
                entries = current
            }
            change(&entries)
            root[tag] = field(4, 1, encoded(directory(entries)))
        }
        if let taken {
            try edit(0x8769) { entries in
                let stamp = taken.prefix(10).replacingOccurrences(of: "-", with: ":") + taken.dropFirst(10).prefix(9)
                entries[0x9003] = field(2, 20, Array(stamp.utf8) + [0])
                entries[0x9011] = taken.count == 26 ? field(2, 7, Array(taken.suffix(6).utf8) + [0]) : nil
            }
        }
        if let (latitude, longitude) = coordinates {
            try edit(0x8825) { entries in
                for (tag, value, ref) in [(1, latitude, latitude < 0 ? "S" : "N"), (3, longitude, longitude < 0 ? "W" : "E")] {
                    let units = Int((abs(value) * 3600_000_000).rounded())
                    let components = [units / 3600_000_000, 1, units / 60_000_000 % 60, 1, units % 60_000_000, 1_000_000]
                    entries[tag] = field(2, 2, Array(ref.utf8) + [0])
                    entries[tag+1] = field(5, 3, components.flatMap { encoded($0) })
                }
            }
        }
        let offset = directory(root, next: next)
        tiff.replaceSubrange(4..<8, with: encoded(offset))
        let size = tiff.count + 8
        guard size <= 65535 else { throw unsupported }
        var result = input
        result.replaceSubrange(range, with: [0xff, 0xe1, UInt8(size >> 8), UInt8(size & 255)] + signature + tiff)
        guard let updated = CGImageSourceCreateWithData(result as CFData, nil),
              CGImageSourceGetStatus(updated) == .statusComplete,
              let props = CGImageSourceCopyPropertiesAtIndex(updated, 0, nil) as? [CFString: Any] else {
            throw Mp3EditError.verification
        }
        if let taken {
            let fields = props[kCGImagePropertyExifDictionary] as? [CFString: Any]
            let date = taken.prefix(10).replacingOccurrences(of: "-", with: ":") + taken.dropFirst(10).prefix(9)
            guard fields?[kCGImagePropertyExifDateTimeOriginal] as? String == date,
                  fields?[kCGImagePropertyExifOffsetTimeOriginal] as? String == (taken.count == 26 ? String(taken.suffix(6)) : nil)
            else { throw Mp3EditError.verification }
        }
        if let (lat, lon) = coordinates {
            guard let gps = props[kCGImagePropertyGPSDictionary] as? [CFString: Any],
                  let a = gps[kCGImagePropertyGPSLatitude] as? Double,
                  let b = gps[kCGImagePropertyGPSLongitude] as? Double,
                  abs(a - abs(lat)) < 0.000001, abs(b - abs(lon)) < 0.000001,
                  gps[kCGImagePropertyGPSLatitudeRef] as? String == (lat < 0 ? "S" : "N"),
                  gps[kCGImagePropertyGPSLongitudeRef] as? String == (lon < 0 ? "W" : "E")
            else { throw Mp3EditError.verification }
        }
        return result
    }
}
