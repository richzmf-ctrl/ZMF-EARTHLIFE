// Living Earth — needs, personality and identity data for digital citizens.
import Foundation
import simd

public enum NeedKind: String, Codable, CaseIterable, Sendable {
    case hunger, energy, hygiene, social, fun, comfort, bladder, emotional

    public var displayName: String {
        switch self {
        case .hunger: return "Hunger"
        case .energy: return "Energy"
        case .hygiene: return "Hygiene"
        case .social: return "Social"
        case .fun: return "Entertainment"
        case .comfort: return "Comfort"
        case .bladder: return "Bathroom"
        case .emotional: return "Well-being"
        }
    }

    /// Decay per in-game hour at neutral personality (fraction of the 0...1 bar).
    public var baseDecayPerHour: Double {
        switch self {
        case .hunger: return 1.0 / 7      // empty in ~7 h
        case .energy: return 1.0 / 17     // awake ~17 h
        case .hygiene: return 1.0 / 24
        case .social: return 1.0 / 20
        case .fun: return 1.0 / 14
        case .comfort: return 1.0 / 10
        case .bladder: return 1.0 / 5
        case .emotional: return 0         // derived from other needs
        }
    }
}

/// Need values in 0 (critical) ... 1 (fully satisfied).
public struct Needs: Codable, Equatable, Sendable {
    public var values: [NeedKind: Double]

    public init(all v: Double = 0.8) {
        values = Dictionary(uniqueKeysWithValues: NeedKind.allCases.map { ($0, v) })
    }

    public subscript(_ k: NeedKind) -> Double {
        get { values[k] ?? 0.5 }
        set { values[k] = min(1, max(0, newValue)) }
    }

    /// Overall mood −1...1 (weighted, with critical needs dominating).
    public var mood: Double {
        let physical = NeedKind.allCases.filter { $0 != .emotional }
        var total = 0.0, weight = 0.0
        for k in physical {
            let v = self[k]
            let w = v < 0.2 ? 3.0 : 1.0
            total += (v * 2 - 1) * w
            weight += w
        }
        return weight > 0 ? total / weight : 0
    }

    public var mostUrgent: NeedKind {
        NeedKind.allCases.filter { $0 != .emotional }.min { self[$0] < self[$1] } ?? .fun
    }

    /// Applies decay over `hours` of game time, modulated by personality.
    public mutating func decay(hours: Double, personality: Personality, asleep: Bool) {
        for k in NeedKind.allCases where k != .emotional {
            var rate = k.baseDecayPerHour * personality.decayMultiplier(for: k)
            if asleep {
                switch k {
                case .energy: rate = -1.0 / 7.5        // full rest in ~7.5 h
                case .hunger: rate *= 0.4
                case .bladder: rate *= 0.35
                case .social, .fun: rate *= 0.1
                default: break
                }
            }
            self[k] -= rate * hours
        }
        // Emotional well-being trends toward current mood.
        let target = (mood + 1) / 2
        self[.emotional] += (target - self[.emotional]) * min(1, hours * 0.5)
    }
}

public enum Trait: String, Codable, CaseIterable, Sendable {
    case outgoing, shy, active, lazy, foodie, neat, slob, creative, ambitious, romantic,
         bookworm, cheerful, gloomy, familyOriented, adventurous, musical, frugal, glutton

    public var displayName: String {
        switch self {
        case .familyOriented: return "Family-Oriented"
        default: return rawValue.prefix(1).uppercased() + rawValue.dropFirst()
        }
    }
}

/// Big-Five-style personality axes (0...1) plus discrete traits.
public struct Personality: Codable, Equatable, Sendable {
    public var openness: Double = 0.5
    public var conscientiousness: Double = 0.5
    public var extraversion: Double = 0.5
    public var agreeableness: Double = 0.5
    public var neuroticism: Double = 0.5
    public var traits: Set<Trait> = []

    public init() {}

    public init(randomWith rng: inout SeededRandom) {
        openness = Double(rng.nextFloat()); conscientiousness = Double(rng.nextFloat())
        extraversion = Double(rng.nextFloat()); agreeableness = Double(rng.nextFloat())
        neuroticism = Double(rng.nextFloat())
        var pool = Trait.allCases
        for _ in 0..<3 where !pool.isEmpty {
            let i = Int(rng.next() % UInt64(pool.count))
            traits.insert(pool.remove(at: i))
        }
    }

    public func decayMultiplier(for need: NeedKind) -> Double {
        switch need {
        case .social: return 0.6 + extraversion * 0.8 * (traits.contains(.outgoing) ? 1.25 : 1) * (traits.contains(.shy) ? 0.7 : 1)
        case .hunger: return traits.contains(.glutton) ? 1.3 : 1
        case .hygiene: return traits.contains(.neat) ? 1.2 : (traits.contains(.slob) ? 0.7 : 1)
        case .fun: return 0.7 + openness * 0.6
        case .energy: return traits.contains(.active) ? 0.9 : (traits.contains(.lazy) ? 1.2 : 1)
        default: return 1
        }
    }
}

public enum Pronouns: String, Codable, CaseIterable, Sendable {
    case sheHer = "she/her", heHim = "he/him", theyThem = "they/them", custom = "custom"
}

public enum AgeStage: String, Codable, CaseIterable, Sendable, Comparable {
    case infant, toddler, child, teen, youngAdult, adult, elder

    public static func < (a: AgeStage, b: AgeStage) -> Bool {
        allCases.firstIndex(of: a)! < allCases.firstIndex(of: b)!
    }

    public var displayName: String {
        switch self {
        case .infant: return "Infant"
        case .toddler: return "Toddler"
        case .child: return "Child"
        case .teen: return "Teenager"
        case .youngAdult: return "Young Adult"
        case .adult: return "Adult"
        case .elder: return "Elder"
        }
    }

    /// Ages are in in-game years.
    public static func stage(forAge years: Double) -> AgeStage {
        switch years {
        case ..<1: return .infant
        case ..<3: return .toddler
        case ..<13: return .child
        case ..<18: return .teen
        case ..<30: return .youngAdult
        case ..<65: return .adult
        default: return .elder
        }
    }

    /// Whether the 3D character pipeline fully supports this stage in V0.1.0.
    /// Younger stages use scaled adult proportions and are marked as in development.
    public var isFullySupportedIn3D: Bool { self >= .teen }

    /// Approximate standing height scale relative to an adult.
    public var heightScale: Float {
        switch self {
        case .infant: return 0.4
        case .toddler: return 0.5
        case .child: return 0.72
        case .teen: return 0.95
        default: return 1
        }
    }
}

public struct MemoryEntry: Codable, Equatable, Sendable {
    public var date: Date
    public var text: String
    public var emotionalImpact: Double   // −1...1
    public var otherCitizen: UUID?
    public init(date: Date, text: String, emotionalImpact: Double, otherCitizen: UUID? = nil) {
        self.date = date; self.text = text; self.emotionalImpact = emotionalImpact; self.otherCitizen = otherCitizen
    }
}

public struct InventoryItem: Codable, Equatable, Hashable, Sendable {
    public var itemID: String
    public var quantity: Int
    public init(itemID: String, quantity: Int) { self.itemID = itemID; self.quantity = quantity }
}

public enum Aspiration: String, Codable, CaseIterable, Sendable {
    case fameAndFortune, familyLife, knowledge, romance, fitness, creativity, wealth, popularity
}
