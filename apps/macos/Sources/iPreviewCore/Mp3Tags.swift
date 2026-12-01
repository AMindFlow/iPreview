import Foundation

struct Mp3Tags {
    private static let maximumTagSize = 32 * 1024 * 1024
    private static let frameHeaderSize = 10
    private static let titleID = "TIT2"
    private static let artistID = "TPE1"

    private struct Frame {
        let id: String
        let bytes: Data
    }

    private let version: UInt8
    private let frames: [Frame]
    let payloadOffset: UInt64
    let title: String
    let artist: String

    init(reading input: FileHandle) throws {
        try input.seek(toOffset: 0)
        guard let header = try input.read(upToCount: Self.frameHeaderSize),
              header.count == Self.frameHeaderSize else { throw Mp3EditError.unsupported }
        if header.starts(with: [0x49, 0x44, 0x33]) {
            version = header[3]
            guard (version == 3 || version == 4), header[4] == 0, header[5] == 0,
                  let size = Self.readSize(header[6..<10], synchsafe: true), size <= Self.maximumTagSize else {
                throw Mp3EditError.unsupported
            }
            let body = try input.read(upToCount: size) ?? Data()
            guard body.count == size else { throw Mp3EditError.unsupported }
            frames = try Self.readFrames(body, version: version)
            payloadOffset = UInt64(Self.frameHeaderSize + size)
        } else {
            version = 3
            frames = []
            payloadOffset = 0
        }
        title = try Self.field(Self.titleID, in: frames, version: version)
        artist = try Self.field(Self.artistID, in: frames, version: version)
        try Self.requireAudio(in: input, offset: payloadOffset)
    }

    func replacement(title: String, artist: String) throws -> Data? {
        let fields = [(Self.titleID, self.title, title), (Self.artistID, self.artist, artist)]
        let edits = fields.filter { !$0.1.utf8.elementsEqual($0.2.utf8) }
        guard !edits.isEmpty else { return nil }
        let editIDs = Set(edits.map(\.0))
        var body = Data()
        for frame in frames where !editIDs.contains(frame.id) {
            body.append(frame.bytes)
        }
        for (id, _, value) in edits where !value.isEmpty {
            guard !value.utf8.contains(0) else { throw Mp3EditError.invalidText }
            let contents: Data
            if version == 3 {
                contents = Data([1, 0xff, 0xfe]) + value.data(using: .utf16LittleEndian)!
            } else {
                contents = Data([3]) + Data(value.utf8)
            }
            guard contents.count <= Self.maximumTagSize else { throw Mp3EditError.invalidText }
            body.append(contentsOf: id.utf8)
            body.append(contentsOf: Self.writeSize(contents.count, synchsafe: version == 4))
            body.append(contentsOf: [0, 0])
            body.append(contents)
        }
        guard body.count <= Self.maximumTagSize else { throw Mp3EditError.invalidText }
        guard !body.isEmpty else { return Data() }
        return Data([0x49, 0x44, 0x33, version, 0, 0] + Self.writeSize(body.count, synchsafe: true)) + body
    }

    private static func readFrames(_ body: Data, version: UInt8) throws -> [Frame] {
        var frames: [Frame] = []
        var start = 0
        while start < body.count {
            if body[start] == 0 {
                guard body[start...].allSatisfy({ $0 == 0 }) else { throw Mp3EditError.unsupported }
                break
            }
            guard body.count - start >= frameHeaderSize else { throw Mp3EditError.unsupported }
            let idBytes = body[start..<(start + 4)]
            guard idBytes.allSatisfy({ (0x41...0x5a).contains($0) || (0x30...0x39).contains($0) }),
                  body[start + 8] == 0, body[start + 9] == 0,
                  let size = readSize(body[(start + 4)..<(start + 8)], synchsafe: version == 4),
                  size > 0, size <= body.count - start - frameHeaderSize else { throw Mp3EditError.unsupported }
            let id = String(decoding: idBytes, as: UTF8.self)
            // These frames can refer to byte offsets that shift when a tag is rewritten.
            guard id != "CHAP", id != "ASPI", id != "SEEK" else { throw Mp3EditError.unsupported }
            let end = start + frameHeaderSize + size
            frames.append(Frame(id: id, bytes: body.subdata(in: start..<end)))
            start = end
        }
        return frames
    }

    private static func field(_ id: String, in frames: [Frame], version: UInt8) throws -> String {
        let matching = frames.filter { $0.id == id }
        guard !matching.isEmpty else { return "" }
        guard matching.count == 1, let frame = matching.first else { throw Mp3EditError.unsupported }
        let text = frame.bytes.dropFirst(frameHeaderSize)
        let contents = text.dropFirst()
        let encoding: String.Encoding
        switch text.first {
        case 0: encoding = .isoLatin1
        case 1:
            guard contents.starts(with: [0xff, 0xfe]) || contents.starts(with: [0xfe, 0xff]) else {
                throw Mp3EditError.unsupported
            }
            encoding = .utf16
        case 2 where version == 4: encoding = .utf16BigEndian
        case 3 where version == 4: encoding = .utf8
        default: throw Mp3EditError.unsupported
        }
        guard let decoded = String(data: contents, encoding: encoding) else { throw Mp3EditError.unsupported }
        let value = decoded.trimmingCharacters(in: CharacterSet(charactersIn: "\0"))
        guard !value.utf8.contains(0) else { throw Mp3EditError.unsupported }
        return value
    }

    private static func readSize(_ data: Data.SubSequence, synchsafe: Bool) -> Int? {
        if synchsafe, data.contains(where: { $0 > 0x7f }) { return nil }
        return data.reduce(0) { ($0 << (synchsafe ? 7 : 8)) | Int($1) }
    }

    private static func writeSize(_ size: Int, synchsafe: Bool) -> [UInt8] {
        let bits = synchsafe ? 7 : 8
        let mask = (1 << bits) - 1
        return (0..<4).reversed().map { UInt8((size >> ($0 * bits)) & mask) }
    }

    private static func requireAudio(in input: FileHandle, offset: UInt64) throws {
        try input.seek(toOffset: offset)
        let first = try input.read(upToCount: 4) ?? Data()
        guard let distance = frameLength(first) else { throw Mp3EditError.unsupported }
        try input.seek(toOffset: offset + UInt64(distance))
        let second = try input.read(upToCount: 4) ?? Data()
        guard frameLength(second) != nil, (first[1] & 0x1e) == (second[1] & 0x1e),
              (first[2] & 0x0c) == (second[2] & 0x0c) else { throw Mp3EditError.unsupported }
    }

    private static func frameLength(_ header: Data) -> Int? {
        guard header.count == 4, header[0] == 0xff, header[1] & 0xe6 == 0xe2 else { return nil }
        let version = (header[1] >> 3) & 3
        let bitrate = Int(header[2] >> 4)
        let sampleRate = Int((header[2] >> 2) & 3)
        guard version != 1, (1...14).contains(bitrate), sampleRate < 3 else { return nil }
        let mpeg1 = [0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320]
        let mpeg2 = [0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160]
        let rate = [44100, 48000, 32000][sampleRate] >> (version == 3 ? 0 : version == 2 ? 1 : 2)
        let samples = version == 3 ? 144_000 * mpeg1[bitrate] : 72_000 * mpeg2[bitrate]
        return samples / rate + Int((header[2] >> 1) & 1)
    }
}
