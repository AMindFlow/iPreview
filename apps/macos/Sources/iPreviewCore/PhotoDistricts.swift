import Foundation

// Each feature represents one district. The first ring is the exterior, others are holes.
struct PhotoDistricts: Sendable {
    private struct Point: Decodable, Equatable {
        let x, y: Double
        init(from decoder: Decoder) throws {
            var pair = try decoder.unkeyedContainer()
            x = try pair.decode(Double.self)
            y = try pair.decode(Double.self)
            guard (-180...180).contains(x), (-90...90).contains(y) else { throw invalid }
        }
    }

    private struct Polygon: Decodable {
        let rings: [[Point]]
        let west, east, south, north: Double

        init(from decoder: Decoder) throws {
            rings = try [[Point]](from: decoder)
            guard let outer = rings.first, rings.allSatisfy({ $0.count >= 4 && $0.first == $0.last }) else { throw invalid }
            var bounds = CGRect.null
            for point in outer {
                bounds = bounds.union(CGRect(x: point.x, y: point.y, width: 0, height: 0))
            }
            west = bounds.minX
            east = bounds.maxX
            south = bounds.minY
            north = bounds.maxY
        }

        func contains(_ x: Double, _ y: Double) -> Bool {
            guard west <= x, x <= east, south <= y, y <= north else { return false }
            for (index, ring) in rings.enumerated() {
                var inside = false
                for (a, b) in zip(ring, ring.dropFirst()) where (a.y > y) != (b.y > y) {
                    if x < (b.x - a.x) * (y - a.y) / (b.y - a.y) + a.x { inside.toggle() }
                }
                if inside != (index == 0) { return false }
            }
            return true
        }
    }

    private struct Feature: Decodable {
        private struct Properties: Decodable { let name, shapeName: String? }
        private enum Keys: CodingKey { case type, properties, geometry, coordinates }
        let name: String
        let polygons: [Polygon]
        init(from decoder: Decoder) throws {
            let data = try decoder.container(keyedBy: Keys.self)
            let properties = try data.decode(Properties.self, forKey: .properties)
            name = (properties.name ?? properties.shapeName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard try data.decode(String.self, forKey: .type) == "Feature", !name.isEmpty,
                  name.count <= 200, !name.contains("\0") else { throw invalid }
            let geometry = try data.nestedContainer(keyedBy: Keys.self, forKey: .geometry)
            switch try geometry.decode(String.self, forKey: .type) {
            case "Polygon": polygons = [try geometry.decode(Polygon.self, forKey: .coordinates)]
            case "MultiPolygon": polygons = try geometry.decode([Polygon].self, forKey: .coordinates)
            default: throw invalid
            }
            guard !polygons.isEmpty else { throw invalid }
        }
    }

    private struct Collection: Decodable { let type: String; let features: [Feature] }
    private static let invalid = PhotoEditError(message: "请选择 WGS84 区县 GeoJSON，每个区域需要名称及闭合的多边形。")
    private var shapes: [(String, Polygon)] = []
    private var bands: [Int: [Int]] = [:]

    init(data: Data) throws {
        let collection: Collection
        do { collection = try JSONDecoder().decode(Collection.self, from: data) }
        catch is DecodingError { throw Self.invalid }
        guard collection.type == "FeatureCollection", !collection.features.isEmpty else { throw Self.invalid }
        let names = Dictionary(grouping: collection.features, by: \.name)
        for (index, feature) in collection.features.enumerated() {
            let label = names[feature.name]?.count == 1 ? feature.name : "\(feature.name) · #\(index + 1)"
            for polygon in feature.polygons {
                shapes.append((label, polygon))
                for band in Int(floor(polygon.south))...Int(floor(polygon.north)) {
                    bands[band, default: []].append(shapes.count - 1)
                }
            }
        }
    }

    func name(at place: PhotoLocation) -> String? {
        guard let x = place.longitude, let y = place.latitude else { return nil }
        guard let index = bands[Int(floor(y))]?.first(where: { shapes[$0].1.contains(x, y) }) else { return nil }
        return shapes[index].0
    }
}

public enum DistrictStatus: Sendable { case absent, disabled, enabled }

extension Catalog {
    static let districtFileName = "iPreview.Districts.data"
    static let disabledDistrictFileName = districtFileName + ".disabled"

    private func districtFile(_ enabled: Bool) -> URL {
        directory.appendingPathComponent(enabled ? Self.districtFileName : Self.disabledDistrictFileName)
    }

    public var districtStatus: DistrictStatus {
        if FileManager.default.fileExists(atPath: districtFile(true).path) { return .enabled }
        return FileManager.default.fileExists(atPath: districtFile(false).path) ? .disabled : .absent
    }

    private func districtData(at url: URL) throws -> Data {
        let attrs = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard attrs.isRegularFile == true, attrs.isSymbolicLink != true else { throw FileError.unavailable }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let limit = 64 * 1024 * 1024
        guard let bytes = try file.read(upToCount: limit + 1), bytes.count <= limit else {
            throw PhotoEditError(message: "请选择不超过 64 MB 的非空边界文件。")
        }
        return bytes
    }

    public func installDistricts(from url: URL) throws {
        guard districtStatus == .absent else { throw PhotoEditError(message: "请先卸载已安装的边界。") }
        let data = try districtData(at: url)
        _ = try PhotoDistricts(data: data)
        try data.write(to: districtFile(false), options: .withoutOverwriting)
    }

    public func enableDistricts(_ enabled: Bool) throws {
        let attrs = try districtFile(!enabled).resourceValues(forKeys: [.isRegularFileKey])
        guard attrs.isRegularFile == true else { throw FileError.unavailable }
        let index = enabled ? try PhotoDistricts(data: districtData(at: districtFile(false))) : nil
        try FileManager.default.moveItem(at: districtFile(!enabled), to: districtFile(enabled))
        districtIndex = index
    }

    public func uninstallDistricts() throws {
        let url = districtFile(districtStatus == .enabled)
        guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { throw FileError.unavailable }
        try FileManager.default.removeItem(at: url)
        districtIndex = nil
    }

    func activeDistricts() throws -> PhotoDistricts? {
        guard districtStatus == .enabled else { return nil }
        if let districtIndex { return districtIndex }
        let index = try PhotoDistricts(data: districtData(at: districtFile(true)))
        districtIndex = index
        return index
    }
}
