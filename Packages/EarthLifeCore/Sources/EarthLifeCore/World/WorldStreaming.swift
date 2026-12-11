// EarthGenesis — hierarchical chunk streaming.
// Near chunks load at full detail, a wider ring loads as low-detail massing,
// and everything else is unloaded. The complete Earth never resides in memory.
import Foundation
import simd

public enum ChunkDetail: Int, Comparable, Sendable {
    case unloaded = 0, low = 1, full = 2
    public static func < (a: ChunkDetail, b: ChunkDetail) -> Bool { a.rawValue < b.rawValue }
}

public struct StreamingPlan: Equatable, Sendable {
    public var load: [(ChunkCoord, ChunkDetail)] = []
    public var unload: [ChunkCoord] = []
    public static func == (a: StreamingPlan, b: StreamingPlan) -> Bool {
        a.unload == b.unload && a.load.map { $0.0 } == b.load.map { $0.0 } && a.load.map { $0.1 } == b.load.map { $0.1 }
    }
}

public struct ChunkStreamerSettings: Sendable {
    public var fullDetailRadius: Int32 = 1      // 3x3 chunks at 256 m = 768 m square
    public var lowDetailRadius: Int32 = 4       // 9x9 ring of massing
    public var maxLoadedChunks = 96             // memory budget
    public var maxLoadsPerUpdate = 4            // spread work across frames
    public init() {}
}

/// Decides which chunks should be resident. Pure logic: the platform layer performs IO.
public final class ChunkStreamer {
    public let chunkSize: Float
    public var settings: ChunkStreamerSettings
    public private(set) var resident: [ChunkCoord: ChunkDetail] = [:]
    private var available: Set<ChunkCoord>
    private var lastUse: [ChunkCoord: UInt64] = [:]
    private var tick: UInt64 = 0

    public init(chunkSize: Float, available: Set<ChunkCoord>, settings: ChunkStreamerSettings = .init()) {
        self.chunkSize = chunkSize
        self.available = available
        self.settings = settings
    }

    public func setAvailable(_ s: Set<ChunkCoord>) { available = s }

    /// Desired detail for each available chunk around the focus.
    public func desired(focus: Vec2) -> [ChunkCoord: ChunkDetail] {
        let c = ChunkCoord(position: focus, chunkSize: chunkSize)
        var out: [ChunkCoord: ChunkDetail] = [:]
        let r = settings.lowDetailRadius
        for dz in -r...r {
            for dx in -r...r {
                let k = ChunkCoord(x: c.x + dx, z: c.z + dz)
                guard available.contains(k) else { continue }
                out[k] = max(abs(dx), abs(dz)) <= settings.fullDetailRadius ? .full : .low
            }
        }
        return out
    }

    /// Produces load/unload work for this frame and updates residency bookkeeping.
    /// Callers must perform the work; `markLoaded` is implicit (optimistic).
    public func update(focus: Vec2) -> StreamingPlan {
        tick += 1
        let want = desired(focus: focus)
        let center = ChunkCoord(position: focus, chunkSize: chunkSize)
        var plan = StreamingPlan()

        for (k, _) in resident where want[k] == nil { plan.unload.append(k) }
        for k in plan.unload { resident[k] = nil; lastUse[k] = nil }
        for k in want.keys { lastUse[k] = tick }

        // Upgrades/new loads, nearest first.
        var needed: [(key: ChunkCoord, value: ChunkDetail)] = []
        for (k, d) in want where (resident[k] ?? .unloaded) < d { needed.append((key: k, value: d)) }
        needed.sort { a, b in
            let da = a.key.distance(to: center), db = b.key.distance(to: center)
            if da != db { return da < db }
            if a.key.x != b.key.x { return a.key.x < b.key.x }
            return a.key.z < b.key.z
        }
        for (k, d) in needed.prefix(settings.maxLoadsPerUpdate) {
            plan.load.append((k, d))
            resident[k] = d
        }
        // Downgrades happen immediately (cheap).
        for (k, d) in want where (resident[k] ?? .unloaded) > d { resident[k] = d }

        // Enforce memory budget by evicting least recently used.
        if resident.count > settings.maxLoadedChunks {
            let victims = resident.keys.sorted { (lastUse[$0] ?? 0) < (lastUse[$1] ?? 0) }
                .prefix(resident.count - settings.maxLoadedChunks)
            for v in victims { resident[v] = nil; plan.unload.append(v) }
        }
        plan.unload.sort { a, b in a.x != b.x ? a.x < b.x : a.z < b.z }
        return plan
    }
}

// MARK: - Region catalogue and installable packs

public enum RegionStatus: String, Codable, Sendable {
    case playable       // converted, streamed and playable in this build
    case dataOnly       // in the world database with bounds; no converted pack shipped yet
    case planned        // expansion architecture only
}

public struct RegionDescriptor: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var parentID: String?
    public var bounds: GeoBounds
    public var status: RegionStatus
    /// Estimated download size in bytes (nil until a pack exists).
    public var packSizeBytes: Int64?
    public var packFileName: String?
    public var notes: String

    public init(id: String, name: String, parentID: String? = nil, bounds: GeoBounds, status: RegionStatus,
                packSizeBytes: Int64? = nil, packFileName: String? = nil, notes: String = "") {
        self.id = id; self.name = name; self.parentID = parentID; self.bounds = bounds; self.status = status
        self.packSizeBytes = packSizeBytes; self.packFileName = packFileName; self.notes = notes
    }
}

/// Built-in world database. Bounds are approximate bounding boxes (WGS84 degrees)
/// used for search and pack generation; feature geometry always comes from packs.
public enum WorldDatabase {
    public static let nycPlayableNeighborhood = RegionDescriptor(
        id: "us-ny-nyc-midtown-core", name: "Midtown Manhattan — Times Square / Bryant Park", parentID: "us-ny-nyc-manhattan",
        bounds: GeoBounds(south: 40.7505, west: -73.9905, north: 40.7600, east: -73.9790),
        status: .playable, packFileName: "us-ny-nyc-midtown-core.elrp",
        notes: "Initial playable neighbourhood. Geometry from OpenStreetMap when the pack was built with source data.")

    public static let regions: [RegionDescriptor] = [
        RegionDescriptor(id: "us-ny-nyc", name: "New York City", bounds: GeoBounds(south: 40.4774, west: -74.2591, north: 40.9176, east: -73.7004), status: .dataOnly),
        RegionDescriptor(id: "us-ny-nyc-manhattan", name: "Manhattan", parentID: "us-ny-nyc", bounds: GeoBounds(south: 40.6995, west: -74.0200, north: 40.8820, east: -73.9070), status: .dataOnly),
        RegionDescriptor(id: "us-ny-nyc-brooklyn", name: "Brooklyn", parentID: "us-ny-nyc", bounds: GeoBounds(south: 40.5707, west: -74.0420, north: 40.7395, east: -73.8334), status: .dataOnly),
        RegionDescriptor(id: "us-ny-nyc-queens", name: "Queens", parentID: "us-ny-nyc", bounds: GeoBounds(south: 40.5417, west: -73.9626, north: 40.8007, east: -73.7004), status: .dataOnly),
        RegionDescriptor(id: "us-ny-nyc-bronx", name: "The Bronx", parentID: "us-ny-nyc", bounds: GeoBounds(south: 40.7855, west: -73.9339, north: 40.9176, east: -73.7654), status: .dataOnly),
        RegionDescriptor(id: "us-ny-nyc-statenisland", name: "Staten Island", parentID: "us-ny-nyc", bounds: GeoBounds(south: 40.4774, west: -74.2591, north: 40.6514, east: -74.0522), status: .dataOnly),
        nycPlayableNeighborhood,
        // Future expansion architecture (no packs yet).
        RegionDescriptor(id: "us-ny-rochester", name: "Rochester, New York", bounds: GeoBounds(south: 43.1009, west: -77.7017, north: 43.2672, east: -77.5337), status: .planned),
        RegionDescriptor(id: "us-ny-williamson", name: "Williamson, New York", bounds: GeoBounds(south: 43.1900, west: -77.2400, north: 43.2900, east: -77.1200), status: .planned),
        RegionDescriptor(id: "us-ca-losangeles", name: "Los Angeles", bounds: GeoBounds(south: 33.7037, west: -118.6682, north: 34.3373, east: -118.1553), status: .planned),
        RegionDescriptor(id: "us-fl-orlando", name: "Orlando", bounds: GeoBounds(south: 28.3477, west: -81.5075, north: 28.6143, east: -81.2276), status: .planned),
        RegionDescriptor(id: "us-fl-miami", name: "Miami", bounds: GeoBounds(south: 25.7090, west: -80.3197, north: 25.8557, east: -80.1392), status: .planned),
        RegionDescriptor(id: "us-il-chicago", name: "Chicago", bounds: GeoBounds(south: 41.6445, west: -87.9401, north: 42.0230, east: -87.5241), status: .planned),
        RegionDescriptor(id: "us-nv-lasvegas", name: "Las Vegas", bounds: GeoBounds(south: 36.1290, west: -115.4147, north: 36.3808, east: -115.0623), status: .planned),
        RegionDescriptor(id: "gb-london", name: "London", bounds: GeoBounds(south: 51.2868, west: -0.5103, north: 51.6919, east: 0.3340), status: .planned),
        RegionDescriptor(id: "fr-paris", name: "Paris", bounds: GeoBounds(south: 48.8156, west: 2.2242, north: 48.9022, east: 2.4699), status: .planned),
        RegionDescriptor(id: "it-rome", name: "Rome", bounds: GeoBounds(south: 41.7690, west: 12.3416, north: 42.0505, east: 12.7302), status: .planned),
        RegionDescriptor(id: "jp-tokyo", name: "Tokyo", bounds: GeoBounds(south: 35.5014, west: 139.5629, north: 35.8174, east: 139.9187), status: .planned),
        RegionDescriptor(id: "au-sydney", name: "Sydney", bounds: GeoBounds(south: -34.1183, west: 150.5209, north: -33.5781, east: 151.3430), status: .planned),
    ]

    /// Priority landmark list for progressive reconstruction. Coordinates are approximate
    /// public reference points for camera bookmarks and travel; not geometry.
    public static let landmarks: [(name: String, coordinate: GeoCoordinate)] = [
        ("Times Square", GeoCoordinate(latitude: 40.7580, longitude: -73.9855)),
        ("Central Park", GeoCoordinate(latitude: 40.7829, longitude: -73.9654)),
        ("Broadway at Herald Square", GeoCoordinate(latitude: 40.7497, longitude: -73.9877)),
        ("Bryant Park", GeoCoordinate(latitude: 40.7536, longitude: -73.9832)),
        ("Rockefeller Center", GeoCoordinate(latitude: 40.7587, longitude: -73.9787)),
        ("Grand Central Terminal", GeoCoordinate(latitude: 40.7527, longitude: -73.9772)),
        ("Penn Station", GeoCoordinate(latitude: 40.7506, longitude: -73.9935)),
        ("Upper East Side", GeoCoordinate(latitude: 40.7736, longitude: -73.9566)),
        ("Upper West Side", GeoCoordinate(latitude: 40.7870, longitude: -73.9754)),
        ("Financial District", GeoCoordinate(latitude: 40.7075, longitude: -74.0113)),
        ("Brooklyn Bridge", GeoCoordinate(latitude: 40.7061, longitude: -73.9969)),
        ("Central Park Zoo", GeoCoordinate(latitude: 40.7678, longitude: -73.9718)),
        ("John F. Kennedy International Airport", GeoCoordinate(latitude: 40.6413, longitude: -73.7781)),
        ("LaGuardia Airport", GeoCoordinate(latitude: 40.7769, longitude: -73.8740)),
        ("Staten Island Ferry Terminal (Whitehall)", GeoCoordinate(latitude: 40.7013, longitude: -74.0131)),
    ]

    public static func search(_ query: String) -> [RegionDescriptor] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return regions }
        return regions.filter { $0.name.lowercased().contains(q) || $0.id.contains(q) }
    }
}
