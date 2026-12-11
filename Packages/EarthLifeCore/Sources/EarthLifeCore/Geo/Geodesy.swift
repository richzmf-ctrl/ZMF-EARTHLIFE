// EarthGenesis — geodesy. WGS84 geodetic <-> ECEF <-> local East-North-Up.
// One engine unit = one real-world metre.
//
// Engine axis convention (right-handed, Y up):
//   +X = East, +Y = Up, -Z = North  (so +Z = South)
import Foundation
import simd

public struct GeoCoordinate: Codable, Hashable, Sendable, CustomStringConvertible {
    public var latitude: Double   // degrees, WGS84
    public var longitude: Double  // degrees, WGS84
    public var altitude: Double   // metres above the WGS84 ellipsoid

    public init(latitude: Double, longitude: Double, altitude: Double = 0) {
        self.latitude = latitude
        self.longitude = longitude
        self.altitude = altitude
    }

    public var description: String { String(format: "%.6f, %.6f", latitude, longitude) }
}

public enum WGS84 {
    public static let a: Double = 6_378_137.0                 // semi-major axis
    public static let f: Double = 1.0 / 298.257_223_563       // flattening
    public static let b: Double = a * (1 - f)
    public static let e2: Double = f * (2 - f)                // first eccentricity squared
    public static let ep2: Double = e2 / (1 - e2)             // second eccentricity squared

    public static func toECEF(_ g: GeoCoordinate) -> SIMD3<Double> {
        let lat = g.latitude * .pi / 180, lon = g.longitude * .pi / 180
        let sinLat = sin(lat), cosLat = cos(lat)
        let n = a / sqrt(1 - e2 * sinLat * sinLat)
        return SIMD3((n + g.altitude) * cosLat * cos(lon),
                     (n + g.altitude) * cosLat * sin(lon),
                     (n * (1 - e2) + g.altitude) * sinLat)
    }

    /// Bowring's method; sub-millimetre accuracy near the surface.
    public static func fromECEF(_ p: SIMD3<Double>) -> GeoCoordinate {
        let x = p.x, y = p.y, z = p.z
        let lon = atan2(y, x)
        let r = sqrt(x * x + y * y)
        let theta = atan2(z * a, r * b)
        let lat = atan2(z + ep2 * b * pow(sin(theta), 3), r - e2 * a * pow(cos(theta), 3))
        let sinLat = sin(lat)
        let n = a / sqrt(1 - e2 * sinLat * sinLat)
        let alt = r / cos(lat) - n
        return GeoCoordinate(latitude: lat * 180 / .pi, longitude: lon * 180 / .pi, altitude: alt)
    }

    /// Great-circle (haversine) distance on the mean sphere, metres.
    public static func haversineDistance(_ p: GeoCoordinate, _ q: GeoCoordinate) -> Double {
        let r = 6_371_008.8
        let dLat = (q.latitude - p.latitude) * .pi / 180
        let dLon = (q.longitude - p.longitude) * .pi / 180
        let h = sin(dLat / 2) * sin(dLat / 2) +
            cos(p.latitude * .pi / 180) * cos(q.latitude * .pi / 180) * sin(dLon / 2) * sin(dLon / 2)
        return 2 * r * asin(min(1, sqrt(h)))
    }
}

/// A local tangent plane anchored at a geographic origin. Converts between WGS84
/// and engine metres. Double precision is kept on the CPU; only small floating-origin
/// relative offsets are ever sent to the GPU as Float.
public struct LocalTangentFrame: Codable, Hashable, Sendable {
    public let origin: GeoCoordinate
    private let originECEF: SIMD3<Double>
    private let east: SIMD3<Double>
    private let north: SIMD3<Double>
    private let up: SIMD3<Double>

    public init(origin: GeoCoordinate) {
        self.origin = origin
        originECEF = WGS84.toECEF(origin)
        let lat = origin.latitude * .pi / 180, lon = origin.longitude * .pi / 180
        east = SIMD3(-sin(lon), cos(lon), 0)
        north = SIMD3(-sin(lat) * cos(lon), -sin(lat) * sin(lon), cos(lat))
        up = SIMD3(cos(lat) * cos(lon), cos(lat) * sin(lon), sin(lat))
    }

    /// East/North/Up metres relative to the origin.
    public func toENU(_ g: GeoCoordinate) -> SIMD3<Double> {
        let d = WGS84.toECEF(g) - originECEF
        return SIMD3(simd_dot(d, east), simd_dot(d, north), simd_dot(d, up))
    }

    public func fromENU(_ enu: SIMD3<Double>) -> GeoCoordinate {
        WGS84.fromECEF(originECEF + east * enu.x + north * enu.y + up * enu.z)
    }

    /// Engine world position (double precision) for a geographic coordinate.
    public func toWorld(_ g: GeoCoordinate) -> WorldPosition {
        let enu = toENU(g)
        return WorldPosition(x: enu.x, y: enu.z, z: -enu.y)
    }

    public func toGeo(_ p: WorldPosition) -> GeoCoordinate {
        fromENU(SIMD3(p.x, -p.z, p.y))
    }

    enum CodingKeys: String, CodingKey { case origin }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(origin: try c.decode(GeoCoordinate.self, forKey: .origin))
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(origin, forKey: .origin)
    }
}

/// Double-precision world position in engine metres relative to a region frame.
public struct WorldPosition: Codable, Hashable, Sendable {
    public var x: Double, y: Double, z: Double
    public init(x: Double, y: Double, z: Double) { self.x = x; self.y = y; self.z = z }
    public init(_ v: Vec3) { x = Double(v.x); y = Double(v.y); z = Double(v.z) }
    public var simd: SIMD3<Double> { SIMD3(x, y, z) }
    public static func + (a: WorldPosition, b: Vec3) -> WorldPosition {
        WorldPosition(x: a.x + Double(b.x), y: a.y + Double(b.y), z: a.z + Double(b.z))
    }
}

/// Floating origin: keeps render-space coordinates near zero to avoid Float precision
/// jitter far from the region origin. The origin is re-centred in whole-chunk steps.
public struct FloatingOrigin: Sendable {
    public private(set) var origin = WorldPosition(x: 0, y: 0, z: 0)
    public var recenterDistance: Double = 1024

    public init() {}

    public func toRender(_ p: WorldPosition) -> Vec3 {
        Vec3(Float(p.x - origin.x), Float(p.y - origin.y), Float(p.z - origin.z))
    }

    public func toWorld(_ v: Vec3) -> WorldPosition {
        WorldPosition(x: origin.x + Double(v.x), y: origin.y + Double(v.y), z: origin.z + Double(v.z))
    }

    /// Returns the render-space shift applied (to be subtracted from cached render positions), or nil.
    public mutating func update(focus: WorldPosition, snap: Double = 256) -> Vec3? {
        let dx = focus.x - origin.x, dz = focus.z - origin.z
        guard dx * dx + dz * dz > recenterDistance * recenterDistance else { return nil }
        let newOrigin = WorldPosition(x: (focus.x / snap).rounded() * snap, y: 0, z: (focus.z / snap).rounded() * snap)
        let shift = Vec3(Float(newOrigin.x - origin.x), Float(newOrigin.y - origin.y), Float(newOrigin.z - origin.z))
        origin = newOrigin
        return shift
    }
}

/// Geographic bounding box.
public struct GeoBounds: Codable, Hashable, Sendable {
    public var south: Double, west: Double, north: Double, east: Double
    public init(south: Double, west: Double, north: Double, east: Double) {
        self.south = south; self.west = west; self.north = north; self.east = east
    }
    public var center: GeoCoordinate { GeoCoordinate(latitude: (south + north) / 2, longitude: (west + east) / 2) }
    public func contains(_ g: GeoCoordinate) -> Bool {
        g.latitude >= south && g.latitude <= north && g.longitude >= west && g.longitude <= east
    }
}
