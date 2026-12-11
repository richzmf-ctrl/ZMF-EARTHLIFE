// EarthGenesis — ELRP regional world pack format (version 1).
//
// A region pack is an immutable, chunked, offline-usable binary file produced by
// tools/earthgenesis/convert.py from public datasets (OpenStreetMap, NYC Open Data).
// Every feature records whether its geometry is measured or procedurally generated.
//
// Layout (little endian):
//   "ELRP" u16 version u16 flags f64 originLat f64 originLon f32 chunkSize
//   str regionID str name str attribution u32 chunkCount
//   chunkCount * { i32 cx, i32 cz, u64 offset, u32 length }
//   chunk payloads (see ChunkData.read)
//   str = u16 byteLength + UTF-8 bytes
// Coordinates are engine metres relative to the region origin: x = east, z = south.
import Foundation
import simd

public enum DataSource: UInt8, Codable, Sendable {
    case measured = 0                         // footprint and height from source data
    case measuredFootprintEstimatedHeight = 1 // real footprint; height from levels or default
    case procedural = 2                       // generated detail, not real-world data
}

public enum BuildingKind: UInt8, Codable, Sendable, CaseIterable {
    case residential = 0, commercial, office, retail, civic, transport, religious, industrial, other, landmark
}

public enum RoadClass: UInt8, Codable, Sendable, CaseIterable {
    case motorway = 0, primary, secondary, tertiary, residential, service, footway, pedestrian, cycleway, rail, subway, steps, path

    public var isDrivable: Bool { rawValue <= RoadClass.service.rawValue }
    public var isWalkable: Bool { self == .footway || self == .pedestrian || self == .path || self == .steps || self == .residential || self == .service }
    public var defaultWidth: Float {
        switch self {
        case .motorway: return 14
        case .primary: return 12
        case .secondary: return 10
        case .tertiary: return 9
        case .residential: return 8
        case .service: return 5
        case .footway, .path, .steps, .cycleway: return 2.5
        case .pedestrian: return 6
        case .rail, .subway: return 4
        }
    }
}

public struct RoadFlags: OptionSet, Codable, Sendable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }
    public static let bridge = RoadFlags(rawValue: 1)
    public static let tunnel = RoadFlags(rawValue: 2)
    public static let oneway = RoadFlags(rawValue: 4)
}

public enum AreaKind: UInt8, Codable, Sendable, CaseIterable {
    case park = 0, water, plaza, grass, forest, beach, parking, railyard, sidewalkArea
}

public enum POIKind: UInt8, Codable, Sendable, CaseIterable {
    case clothingStore = 0, groceryStore, cafe, restaurant, subwayEntrance, busStop, landmark, other, ferryTerminal, airport
}

public struct BuildingFeature: Codable, Equatable, Sendable {
    public var id: UInt64
    public var kind: BuildingKind
    public var source: DataSource
    public var height: Float
    public var minHeight: Float
    public var levels: UInt16
    public var name: String
    public var footprint: [Vec2]   // (x, z)
    public init(id: UInt64, kind: BuildingKind, source: DataSource, height: Float, minHeight: Float, levels: UInt16, name: String, footprint: [Vec2]) {
        self.id = id; self.kind = kind; self.source = source; self.height = height
        self.minHeight = minHeight; self.levels = levels; self.name = name; self.footprint = footprint
    }
}

public struct RoadFeature: Codable, Equatable, Sendable {
    public var id: UInt64
    public var roadClass: RoadClass
    public var lanes: UInt8
    public var width: Float
    public var flags: RoadFlags
    public var name: String
    public var points: [Vec2]
    public init(id: UInt64, roadClass: RoadClass, lanes: UInt8, width: Float, flags: RoadFlags, name: String, points: [Vec2]) {
        self.id = id; self.roadClass = roadClass; self.lanes = lanes; self.width = width
        self.flags = flags; self.name = name; self.points = points
    }
}

public struct AreaFeature: Codable, Equatable, Sendable {
    public var id: UInt64
    public var kind: AreaKind
    public var source: DataSource
    public var name: String
    public var polygon: [Vec2]
    public init(id: UInt64, kind: AreaKind, source: DataSource, name: String, polygon: [Vec2]) {
        self.id = id; self.kind = kind; self.source = source; self.name = name; self.polygon = polygon
    }
}

public struct POIFeature: Codable, Equatable, Sendable {
    public var id: UInt64
    public var kind: POIKind
    public var name: String
    public var position: Vec2
    public init(id: UInt64, kind: POIKind, name: String, position: Vec2) {
        self.id = id; self.kind = kind; self.name = name; self.position = position
    }
}

public struct ChunkCoord: Hashable, Codable, Sendable, CustomStringConvertible {
    public var x: Int32
    public var z: Int32
    public init(x: Int32, z: Int32) { self.x = x; self.z = z }
    public init(position: Vec2, chunkSize: Float) {
        x = Int32(floor(position.x / chunkSize)); z = Int32(floor(position.y / chunkSize))
    }
    public var description: String { "(\(x),\(z))" }
    public func distance(to o: ChunkCoord) -> Int32 { max(abs(x - o.x), abs(z - o.z)) }
}

public struct ChunkData: Equatable, Sendable {
    public var coord: ChunkCoord
    public var buildings: [BuildingFeature] = []
    public var roads: [RoadFeature] = []
    public var areas: [AreaFeature] = []
    public var pois: [POIFeature] = []
    public init(coord: ChunkCoord) { self.coord = coord }
}

public struct RegionPackHeader: Equatable, Sendable {
    public var version: UInt16 = 1
    public var flags: UInt16 = 0
    public var origin: GeoCoordinate
    public var chunkSize: Float
    public var regionID: String
    public var name: String
    public var attribution: String
}

public enum RegionPackError: Error, Equatable {
    case badMagic, unsupportedVersion(UInt16), truncated, missingChunk
}

// MARK: - Binary IO

public struct BinaryWriter {
    public private(set) var data = Data()
    public init() {}
    public mutating func u8(_ v: UInt8) { data.append(v) }
    public mutating func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
    public mutating func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
    public mutating func i32(_ v: Int32) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
    public mutating func u64(_ v: UInt64) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
    public mutating func f32(_ v: Float) { u32(v.bitPattern) }
    public mutating func f64(_ v: Double) { u64(v.bitPattern) }
    public mutating func str(_ s: String) {
        var bytes = Array(s.utf8)
        if bytes.count > Int(UInt16.max) { bytes = Array(bytes.prefix(Int(UInt16.max))) }
        u16(UInt16(bytes.count)); data.append(contentsOf: bytes)
    }
    public mutating func points(_ p: [Vec2]) {
        u16(UInt16(min(p.count, Int(UInt16.max))))
        for v in p.prefix(Int(UInt16.max)) { f32(v.x); f32(v.y) }
    }
    public mutating func raw(_ d: Data) { data.append(d) }
}

public struct BinaryReader {
    let data: Data
    public private(set) var offset: Int
    public init(_ data: Data, offset: Int = 0) { self.data = data; self.offset = offset }

    mutating func bytes(_ n: Int) throws -> Data {
        guard offset + n <= data.count else { throw RegionPackError.truncated }
        let start = data.startIndex + offset
        defer { offset += n }
        return data.subdata(in: start..<(start + n))
    }
    private mutating func load<T: FixedWidthInteger>(_ t: T.Type) throws -> T {
        let d = try bytes(MemoryLayout<T>.size)
        var v: T = 0
        withUnsafeMutableBytes(of: &v) { $0.copyBytes(from: d) }
        return T(littleEndian: v)
    }
    public mutating func u8() throws -> UInt8 { try load(UInt8.self) }
    public mutating func u16() throws -> UInt16 { try load(UInt16.self) }
    public mutating func u32() throws -> UInt32 { try load(UInt32.self) }
    public mutating func i32() throws -> Int32 { try load(Int32.self) }
    public mutating func u64() throws -> UInt64 { try load(UInt64.self) }
    public mutating func f32() throws -> Float { Float(bitPattern: try u32()) }
    public mutating func f64() throws -> Double { Double(bitPattern: try u64()) }
    public mutating func str() throws -> String {
        let n = Int(try u16())
        return String(decoding: try bytes(n), as: UTF8.self)
    }
    public mutating func points() throws -> [Vec2] {
        let n = Int(try u16())
        var out: [Vec2] = []
        out.reserveCapacity(n)
        for _ in 0..<n { out.append(Vec2(try f32(), try f32())) }
        return out
    }
}

extension ChunkData {
    public func encode() -> Data {
        var w = BinaryWriter()
        w.u32(UInt32(buildings.count))
        for b in buildings {
            w.u64(b.id); w.u8(b.kind.rawValue); w.u8(b.source.rawValue)
            w.f32(b.height); w.f32(b.minHeight); w.u16(b.levels); w.str(b.name); w.points(b.footprint)
        }
        w.u32(UInt32(roads.count))
        for r in roads {
            w.u64(r.id); w.u8(r.roadClass.rawValue); w.u8(r.lanes); w.f32(r.width); w.u8(r.flags.rawValue)
            w.str(r.name); w.points(r.points)
        }
        w.u32(UInt32(areas.count))
        for a in areas {
            w.u64(a.id); w.u8(a.kind.rawValue); w.u8(a.source.rawValue); w.str(a.name); w.points(a.polygon)
        }
        w.u32(UInt32(pois.count))
        for p in pois {
            w.u64(p.id); w.u8(p.kind.rawValue); w.str(p.name); w.f32(p.position.x); w.f32(p.position.y)
        }
        return w.data
    }

    public static func decode(_ data: Data, coord: ChunkCoord) throws -> ChunkData {
        var r = BinaryReader(data)
        var c = ChunkData(coord: coord)
        let nb = try r.u32()
        for _ in 0..<nb {
            c.buildings.append(BuildingFeature(
                id: try r.u64(), kind: BuildingKind(rawValue: try r.u8()) ?? .other,
                source: DataSource(rawValue: try r.u8()) ?? .procedural,
                height: try r.f32(), minHeight: try r.f32(), levels: try r.u16(), name: try r.str(), footprint: try r.points()))
        }
        let nr = try r.u32()
        for _ in 0..<nr {
            c.roads.append(RoadFeature(
                id: try r.u64(), roadClass: RoadClass(rawValue: try r.u8()) ?? .service, lanes: try r.u8(),
                width: try r.f32(), flags: RoadFlags(rawValue: try r.u8()), name: try r.str(), points: try r.points()))
        }
        let na = try r.u32()
        for _ in 0..<na {
            c.areas.append(AreaFeature(
                id: try r.u64(), kind: AreaKind(rawValue: try r.u8()) ?? .grass,
                source: DataSource(rawValue: try r.u8()) ?? .procedural, name: try r.str(), polygon: try r.points()))
        }
        let np = try r.u32()
        for _ in 0..<np {
            c.pois.append(POIFeature(
                id: try r.u64(), kind: POIKind(rawValue: try r.u8()) ?? .other, name: try r.str(),
                position: Vec2(try r.f32(), try r.f32())))
        }
        return c
    }
}

/// Random-access reader. Chunks are decoded lazily on demand (for streaming).
public final class RegionPack {
    public let header: RegionPackHeader
    public let frame: LocalTangentFrame
    private let data: Data
    private var index: [ChunkCoord: (offset: Int, length: Int)] = [:]

    public var chunkCoords: [ChunkCoord] { Array(index.keys) }

    public init(data: Data) throws {
        var r = BinaryReader(data)
        let magic = try r.bytes(4)
        guard magic == Data("ELRP".utf8) else { throw RegionPackError.badMagic }
        let version = try r.u16()
        guard version == 1 else { throw RegionPackError.unsupportedVersion(version) }
        let flags = try r.u16()
        let lat = try r.f64(), lon = try r.f64()
        let chunkSize = try r.f32()
        header = RegionPackHeader(version: version, flags: flags,
                                  origin: GeoCoordinate(latitude: lat, longitude: lon),
                                  chunkSize: chunkSize, regionID: try r.str(), name: try r.str(), attribution: try r.str())
        frame = LocalTangentFrame(origin: header.origin)
        let count = try r.u32()
        for _ in 0..<count {
            let c = ChunkCoord(x: try r.i32(), z: try r.i32())
            let off = Int(try r.u64()), len = Int(try r.u32())
            guard off + len <= data.count else { throw RegionPackError.truncated }
            index[c] = (off, len)
        }
        self.data = data
    }

    public convenience init(contentsOf url: URL) throws {
        try self.init(data: try Data(contentsOf: url, options: .mappedIfSafe))
    }

    public func hasChunk(_ c: ChunkCoord) -> Bool { index[c] != nil }

    public func chunk(_ c: ChunkCoord) throws -> ChunkData {
        guard let e = index[c] else { throw RegionPackError.missingChunk }
        let start = data.startIndex + e.offset
        return try ChunkData.decode(data.subdata(in: start..<(start + e.length)), coord: c)
    }

    /// Serialises a header + chunks into a pack (used by tests, procedural regions and in-app conversion).
    public static func build(header: RegionPackHeader, chunks: [ChunkData]) -> Data {
        var head = BinaryWriter()
        head.raw(Data("ELRP".utf8))
        head.u16(1); head.u16(header.flags)
        head.f64(header.origin.latitude); head.f64(header.origin.longitude)
        head.f32(header.chunkSize)
        head.str(header.regionID); head.str(header.name); head.str(header.attribution)
        head.u32(UInt32(chunks.count))
        let payloads = chunks.map { $0.encode() }
        let indexSize = chunks.count * (4 + 4 + 8 + 4)
        var offset = head.data.count + indexSize
        for (c, p) in zip(chunks, payloads) {
            head.i32(c.coord.x); head.i32(c.coord.z); head.u64(UInt64(offset)); head.u32(UInt32(p.count))
            offset += p.count
        }
        for p in payloads { head.raw(p) }
        return head.data
    }
}
