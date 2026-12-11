// Living Earth — independent in-game calendar, clock, seasons, events, weather, sun.
import Foundation
import simd

public enum TimeSpeed: String, Codable, CaseIterable, Sendable {
    case paused, realTime, normal, fast, ultra

    /// Game seconds per real second.
    public var multiplier: Double {
        switch self {
        case .paused: return 0
        case .realTime: return 1
        case .normal: return 60      // 1 game minute per real second
        case .fast: return 240
        case .ultra: return 1200
        }
    }

    public var displayName: String {
        switch self {
        case .paused: return "Paused"
        case .realTime: return "Real Time"
        case .normal: return "Normal"
        case .fast: return "Fast"
        case .ultra: return "Ultra"
        }
    }
}

public enum Season: String, Codable, CaseIterable, Sendable {
    case spring, summer, autumn, winter
    public static func of(month: Int, southernHemisphere: Bool = false) -> Season {
        let north: Season
        switch month {
        case 3...5: north = .spring
        case 6...8: north = .summer
        case 9...11: north = .autumn
        default: north = .winter
        }
        guard southernHemisphere else { return north }
        switch north {
        case .spring: return .autumn
        case .summer: return .winter
        case .autumn: return .spring
        case .winter: return .summer
        }
    }
}

public struct GameClock: Codable, Equatable, Sendable {
    public var date: Date
    public var speed: TimeSpeed
    public var timeZoneID: String
    /// When false, citizens never age.
    public var agingEnabled: Bool
    /// Multiplier on aging relative to the calendar (e.g. 12 = one year per in-game month).
    public var agingRate: Double

    public init(date: Date, speed: TimeSpeed = .normal, timeZoneID: String = "America/New_York",
                agingEnabled: Bool = true, agingRate: Double = 1) {
        self.date = date; self.speed = speed; self.timeZoneID = timeZoneID
        self.agingEnabled = agingEnabled; self.agingRate = agingRate
    }

    public static func startingAtRealDate(_ now: Date = Date()) -> GameClock { GameClock(date: now) }

    public static func custom(year: Int, month: Int, day: Int, hour: Int = 8, timeZoneID: String = "America/New_York") -> GameClock {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: timeZoneID) ?? .gmt
        let d = c.date(from: DateComponents(year: year, month: month, day: day, hour: hour)) ?? Date()
        return GameClock(date: d, timeZoneID: timeZoneID)
    }

    public var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: timeZoneID) ?? .gmt
        return c
    }

    /// Advances by real elapsed seconds; returns game seconds advanced.
    @discardableResult
    public mutating func tick(realSeconds: Double) -> Double {
        let g = realSeconds * speed.multiplier
        date = date.addingTimeInterval(g)
        return g
    }

    public mutating func advance(gameSeconds: Double) { date = date.addingTimeInterval(gameSeconds) }

    public var components: DateComponents {
        calendar.dateComponents([.year, .month, .day, .hour, .minute, .second, .weekday], from: date)
    }

    /// Fractional hour of day 0..<24.
    public var hourOfDay: Double {
        let c = components
        return Double(c.hour ?? 0) + Double(c.minute ?? 0) / 60 + Double(c.second ?? 0) / 3600
    }

    public var isWeekday: Bool {
        let w = components.weekday ?? 2
        return w != 1 && w != 7
    }

    public var season: Season { Season.of(month: components.month ?? 1) }

    public var displayTime: String {
        let f = DateFormatter()
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.locale = Locale(identifier: "en_US")
        f.dateFormat = "EEE, MMM d yyyy  h:mm a"
        return f.string(from: date)
    }
}

// MARK: - Events

public enum EventRule: Codable, Equatable, Sendable {
    case annual(month: Int, day: Int)
    /// e.g. Thanksgiving = nthWeekday(month: 11, weekday: 5 /*Thu*/, n: 4)
    case nthWeekday(month: Int, weekday: Int, n: Int)
    case once(year: Int, month: Int, day: Int)
    case weekly(weekday: Int)

    public func occurs(on comps: DateComponents) -> Bool {
        guard let y = comps.year, let m = comps.month, let d = comps.day else { return false }
        switch self {
        case .annual(let mm, let dd): return m == mm && d == dd
        case .once(let yy, let mm, let dd): return y == yy && m == mm && d == dd
        case .weekly(let wd): return comps.weekday == wd
        case .nthWeekday(let mm, let wd, let n):
            guard m == mm, comps.weekday == wd else { return false }
            return (d - 1) / 7 + 1 == n
        }
    }
}

public enum EventKind: String, Codable, Sendable {
    case holiday, festival, concert, sports, birthday, fictional, custom
}

public struct GameEvent: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var kind: EventKind
    public var rule: EventRule
    public var startHour: Double
    public var endHour: Double
    public var locationName: String?
    public var enabled: Bool
    public var isFictional: Bool
    public init(id: String, name: String, kind: EventKind, rule: EventRule, startHour: Double = 0, endHour: Double = 24,
                locationName: String? = nil, enabled: Bool = true, isFictional: Bool = false) {
        self.id = id; self.name = name; self.kind = kind; self.rule = rule; self.startHour = startHour
        self.endHour = endHour; self.locationName = locationName; self.enabled = enabled; self.isFictional = isFictional
    }
}

public struct EventCalendar: Codable, Equatable, Sendable {
    public var events: [GameEvent]

    public init(events: [GameEvent] = EventCalendar.defaults) { self.events = events }

    public static let defaults: [GameEvent] = [
        GameEvent(id: "newyear", name: "New Year's Day", kind: .holiday, rule: .annual(month: 1, day: 1)),
        GameEvent(id: "valentines", name: "Valentine's Day", kind: .holiday, rule: .annual(month: 2, day: 14)),
        GameEvent(id: "july4", name: "Independence Day", kind: .holiday, rule: .annual(month: 7, day: 4)),
        GameEvent(id: "halloween", name: "Halloween", kind: .holiday, rule: .annual(month: 10, day: 31), startHour: 16),
        GameEvent(id: "thanksgiving", name: "Thanksgiving", kind: .holiday, rule: .nthWeekday(month: 11, weekday: 5, n: 4)),
        GameEvent(id: "christmaseve", name: "Christmas Eve", kind: .holiday, rule: .annual(month: 12, day: 24)),
        GameEvent(id: "christmas", name: "Christmas", kind: .holiday, rule: .annual(month: 12, day: 25)),
        GameEvent(id: "nye", name: "New Year's Eve", kind: .holiday, rule: .annual(month: 12, day: 31), startHour: 18,
                  locationName: "Times Square"),
        GameEvent(id: "santa", name: "Santa Claus Visit", kind: .fictional, rule: .annual(month: 12, day: 24),
                  startHour: 22, endHour: 24, enabled: true, isFictional: true),
        GameEvent(id: "parkconcert", name: "Summer Park Concert", kind: .concert, rule: .weekly(weekday: 7),
                  startHour: 19, endHour: 22, locationName: "Bryant Park"),
        GameEvent(id: "streetfair", name: "Spring Street Fair", kind: .festival, rule: .annual(month: 5, day: 18),
                  startHour: 11, endHour: 18),
        GameEvent(id: "basketball", name: "City Basketball Game", kind: .sports, rule: .weekly(weekday: 4),
                  startHour: 19.5, endHour: 22),
    ]

    public func events(on comps: DateComponents) -> [GameEvent] {
        events.filter { $0.enabled && $0.rule.occurs(on: comps) }
    }

    public func activeEvents(clock: GameClock) -> [GameEvent] {
        let h = clock.hourOfDay
        return events(on: clock.components).filter { h >= $0.startHour && h < $0.endHour }
    }

    public mutating func setEnabled(_ id: String, _ on: Bool) {
        if let i = events.firstIndex(where: { $0.id == id }) { events[i].enabled = on }
    }

    public mutating func add(_ e: GameEvent) {
        events.removeAll { $0.id == e.id }
        events.append(e)
    }
}

// MARK: - Weather

public enum Precipitation: String, Codable, Sendable { case none, rain, snow, storm }

public struct WeatherState: Codable, Equatable, Sendable {
    public var temperatureC: Double
    public var cloudCover: Double      // 0...1
    public var precipitation: Precipitation
    public var intensity: Double       // 0...1
    public var windSpeed: Double       // m/s
    public var fog: Double             // 0...1
}

/// Deterministic seasonal weather generator. Climate normals approximate a temperate
/// coastal city (NYC-like); this is a game model, not a forecast.
public enum WeatherModel {
    static let meanHighC: [Double] = [4, 6, 10, 17, 22, 27, 29, 29, 25, 19, 13, 7]
    static let meanLowC: [Double] = [-3, -2, 2, 7, 13, 18, 21, 21, 17, 11, 5, 0]
    static let wetDayChance: [Double] = [0.35, 0.33, 0.37, 0.36, 0.36, 0.34, 0.33, 0.30, 0.28, 0.28, 0.31, 0.34]

    public static func weather(for clock: GameClock, seed: UInt64 = 7) -> WeatherState {
        let c = clock.components
        let month: Int = (c.month ?? 1) - 1
        let year: Int = c.year ?? 2026
        let dayIndex: Int = year * 400 + (month + 1) * 32 + (c.day ?? 1)
        var rng = SeededRandom(seed: seed &* 31 &+ UInt64(dayIndex))
        let anomaly: Double = Double(rng.range(-4, 4))
        let h: Double = clock.hourOfDay
        // Diurnal curve: minimum ~05:00, maximum ~15:00.
        let phase: Double = (h - 5) / 24 * 2 * Double.pi
        let diurnal: Double = (1 - cos(phase)) / 2
        let low: Double = meanLowC[month], high: Double = meanHighC[month]
        let temp: Double = low + (high - low) * diurnal + anomaly
        let wet: Bool = Double(rng.nextFloat()) < wetDayChance[month]
        let startHour: Double = Double(rng.range(0, 18))
        let endHour: Double = startHour + Double(rng.range(2, 8))
        let raining: Bool = wet && h >= startHour && h < endHour
        let intensity: Double = raining ? Double(rng.range(0.2, 1)) : 0
        let precip: Precipitation
        if !raining { precip = .none } else if temp <= 0.5 { precip = .snow } else if intensity > 0.85 { precip = .storm } else { precip = .rain }
        let cloud: Double = wet ? Double(rng.range(0.6, 1)) : Double(rng.range(0, 0.6))
        let foggy: Bool = h < 9 && Double(rng.nextFloat()) < 0.15
        let fog: Double = foggy ? Double(rng.range(0.2, 0.6)) : 0.05
        return WeatherState(temperatureC: temp, cloudCover: cloud, precipitation: precip, intensity: intensity,
                            windSpeed: Double(rng.range(1, 9)), fog: fog)
    }
}

// MARK: - Sun and moon

public enum Astronomy {
    /// Solar direction (engine axes: +X east, +Y up, −Z north) using the NOAA approximation.
    public static func sunDirection(date: Date, latitude: Double, longitude: Double) -> (direction: Vec3, elevationDegrees: Double) {
        let deg: Double = Double.pi / 180
        let jd: Double = date.timeIntervalSince1970 / 86_400 + 2_440_587.5
        let n: Double = jd - 2_451_545.0
        let L: Double = (280.460 + 0.9856474 * n).truncatingRemainder(dividingBy: 360)
        let gDeg: Double = (357.528 + 0.9856003 * n).truncatingRemainder(dividingBy: 360)
        let g: Double = gDeg * deg
        let lambda: Double = (L + 1.915 * sin(g) + 0.020 * sin(2 * g)) * deg
        let epsilon: Double = (23.439 - 0.0000004 * n) * deg
        let ra: Double = atan2(cos(epsilon) * sin(lambda), cos(lambda))
        let dec: Double = asin(sin(epsilon) * sin(lambda))
        let gmst: Double = (18.697374558 + 24.06570982441908 * n).truncatingRemainder(dividingBy: 24)
        let lst: Double = (gmst * 15 + longitude) * deg
        let ha: Double = lst - ra
        let lat: Double = latitude * deg
        let sinElev: Double = sin(lat) * sin(dec) + cos(lat) * cos(dec) * cos(ha)
        let elev: Double = asin(sinElev)
        let azY: Double = -sin(ha)
        let azX: Double = tan(dec) * cos(lat) - sin(lat) * cos(ha)
        let az: Double = atan2(azY, azX) // from north, clockwise
        let x = Float(cos(elev) * sin(az))        // east
        let y = Float(sinElev)                    // up
        let z = Float(-cos(elev) * cos(az))       // north is -Z
        return (Vec3(x, y, z), elev / deg)
    }

    /// Moon phase 0 (new) ... 0.5 (full) ... 1 (new), from the synodic month.
    public static func moonPhase(date: Date) -> Double {
        let knownNew = Date(timeIntervalSince1970: 947_182_440) // 2000-01-06 18:14 UTC
        let synodic = 29.530588853 * 86_400
        let p = date.timeIntervalSince(knownNew).truncatingRemainder(dividingBy: synodic) / synodic
        return p < 0 ? p + 1 : p
    }
}
