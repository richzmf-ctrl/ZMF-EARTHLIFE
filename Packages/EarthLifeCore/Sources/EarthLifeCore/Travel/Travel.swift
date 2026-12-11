// Real-world transportation: journey planning for walking, running, car, taxi, bus,
// subway, train, ferry and aircraft, with Realistic and Quick travel modes.
import Foundation
import simd

public enum TransportMode: String, Codable, CaseIterable, Sendable {
    case walk, run, car, taxi, bus, subway, train, ferry, aircraft

    public var displayName: String {
        switch self {
        case .walk: return "Walk"
        case .run: return "Run"
        case .car: return "Private Car"
        case .taxi: return "Taxi"
        case .bus: return "Bus"
        case .subway: return "Subway"
        case .train: return "Passenger Train"
        case .ferry: return "Ferry"
        case .aircraft: return "Commercial Flight"
        }
    }

    /// Average door-to-door cruise speed in m/s for urban planning purposes.
    public var averageSpeed: Double {
        switch self {
        case .walk: return 1.35
        case .run: return 3.2
        case .car: return 7.5          // ~27 km/h Manhattan average incl. signals
        case .taxi: return 7.0
        case .bus: return 3.5
        case .subway: return 8.5
        case .train: return 22
        case .ferry: return 8
        case .aircraft: return 230
        }
    }

    /// Fixed overhead (waiting, boarding, parking, security) in seconds.
    public var overheadSeconds: Double {
        switch self {
        case .walk, .run: return 0
        case .car: return 300
        case .taxi: return 240
        case .bus: return 420
        case .subway: return 360
        case .train: return 900
        case .ferry: return 900
        case .aircraft: return 2.5 * 3600
        }
    }

    /// Whether the V0.1.0 build can simulate the vehicle interactively in Realistic mode.
    public var realisticModeAvailable: Bool {
        switch self {
        case .walk, .run, .car, .taxi: return true
        default: return false   // rendered as a timed transition in V0.1.0
        }
    }

    public func fareCents(distanceMeters d: Double) -> Int64 {
        switch self {
        case .walk, .run: return 0
        case .car: return Int64(d / 1000 * 25)      // fuel + wear (fictional)
        case .taxi: return PriceList.taxiBaseCents + Int64(d / 1000 * Double(PriceList.taxiPerKmCents))
        case .bus: return PriceList.busFareCents
        case .subway: return PriceList.subwayFareCents
        case .train: return 1500 + Int64(d / 1000 * 12)
        case .ferry: return PriceList.ferryFareCents
        case .aircraft: return 9_000 + Int64(d / 1000 * 9)
        }
    }

    public var minimumDistance: Double {
        switch self {
        case .aircraft: return 150_000
        case .train: return 5_000
        default: return 0
        }
    }
}

public enum TravelStyle: String, Codable, CaseIterable, Sendable {
    case realistic   // experience the journey; duration scaled by `realisticTimeScale`
    case quick       // advance the clock and load the destination after a transition
}

public struct TravelSettings: Codable, Equatable, Sendable {
    public var style: TravelStyle = .quick
    /// 1 = true real-world duration; 0.25 = a quarter of it (configurable for gameplay).
    public var realisticTimeScale: Double = 0.25
    public init() {}
}

public struct JourneyOption: Codable, Equatable, Identifiable, Sendable {
    public var id: String { mode.rawValue }
    public var mode: TransportMode
    public var distanceMeters: Double
    public var durationSeconds: Double
    public var fareCents: Int64
    public var available: Bool
    public var note: String
}

public enum JourneyPlanner {
    /// Urban detour factor applied to straight-line distance on a street grid.
    public static let detourFactor = 1.3

    public static func options(from a: GeoCoordinate, to b: GeoCoordinate, funds: Int64) -> [JourneyOption] {
        let straight = WGS84.haversineDistance(a, b)
        return TransportMode.allCases.compactMap { m in
            guard straight >= m.minimumDistance else { return nil }
            let d = m == .aircraft ? straight : straight * detourFactor
            if (m == .walk && d > 15_000) || (m == .run && d > 25_000) { return nil }
            let t = d / m.averageSpeed + m.overheadSeconds
            let fare = m.fareCents(distanceMeters: d)
            var note = m.realisticModeAvailable ? "" : "Shown as a timed transition in this version."
            if fare > funds { note = "Not enough funds." }
            return JourneyOption(mode: m, distanceMeters: d, durationSeconds: t, fareCents: fare, available: fare <= funds, note: note)
        }.sorted { $0.durationSeconds < $1.durationSeconds }
    }

    /// Game time that passes for a chosen journey under the travel settings.
    public static func gameTimeToAdvance(_ o: JourneyOption, settings: TravelSettings) -> Double {
        switch settings.style {
        case .quick: return o.durationSeconds
        case .realistic: return o.durationSeconds * settings.realisticTimeScale
        }
    }
}
