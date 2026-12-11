// Living Earth — fictional in-game economy and careers.
// All money is fictional gameplay currency, displayed as "EC" (EarthCredits).
// Amounts are stored as integer cents to avoid floating-point drift.
import Foundation
import simd

public enum TransactionCategory: String, Codable, Sendable, CaseIterable {
    case wage, rent, propertyPurchase, propertySale, transport, food, shopping, furniture, clothing, bills, gift, other
}

public struct Transaction: Codable, Equatable, Sendable {
    public var date: Date
    public var amountCents: Int64       // positive = income
    public var category: TransactionCategory
    public var memo: String
}

public enum EconomyError: Error, Equatable {
    case insufficientFunds(neededCents: Int64, availableCents: Int64)
    case invalidAmount
}

public struct BankAccount: Codable, Equatable, Sendable {
    public private(set) var balanceCents: Int64
    public private(set) var ledger: [Transaction] = []

    public init(balanceCents: Int64) { self.balanceCents = balanceCents }

    public mutating func deposit(_ cents: Int64, _ category: TransactionCategory, memo: String, date: Date) throws {
        guard cents > 0 else { throw EconomyError.invalidAmount }
        balanceCents += cents
        record(Transaction(date: date, amountCents: cents, category: category, memo: memo))
    }

    public mutating func withdraw(_ cents: Int64, _ category: TransactionCategory, memo: String, date: Date) throws {
        guard cents > 0 else { throw EconomyError.invalidAmount }
        guard balanceCents >= cents else {
            throw EconomyError.insufficientFunds(neededCents: cents, availableCents: balanceCents)
        }
        balanceCents -= cents
        record(Transaction(date: date, amountCents: -cents, category: category, memo: memo))
    }

    private mutating func record(_ t: Transaction) {
        ledger.append(t)
        if ledger.count > 500 { ledger.removeFirst(ledger.count - 500) }
    }

    /// Spending by category since `date` (for the personal budget panel).
    public func spending(since date: Date) -> [TransactionCategory: Int64] {
        var out: [TransactionCategory: Int64] = [:]
        for t in ledger where t.date >= date && t.amountCents < 0 { out[t.category, default: 0] += -t.amountCents }
        return out
    }

    public static func format(_ cents: Int64) -> String {
        let sign = cents < 0 ? "-" : ""
        let a = abs(cents)
        let whole = a / 100, frac = a % 100
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.locale = Locale(identifier: "en_US")
        let w = f.string(from: NSNumber(value: whole)) ?? "\(whole)"
        return "\(sign)EC \(w).\(frac < 10 ? "0" : "")\(frac)"
    }
}

public enum CareerTrack: String, Codable, CaseIterable, Sendable {
    case actor, singer, filmmaker, photographer, contentCreator, retail, restaurant, teacher, businessOwner, athlete

    public var displayName: String {
        switch self {
        case .actor: return "Actor"
        case .singer: return "Singer"
        case .filmmaker: return "Filmmaker"
        case .photographer: return "Photographer"
        case .contentCreator: return "Content Creator"
        case .retail: return "Retail Worker"
        case .restaurant: return "Restaurant Worker"
        case .teacher: return "Teacher"
        case .businessOwner: return "Business Owner"
        case .athlete: return "Athlete"
        }
    }

    /// Level titles; index = level − 1.
    public var levels: [CareerLevel] {
        switch self {
        case .actor: return CareerLevel.ladder(["Extra", "Background Actor", "Bit Player", "Supporting Actor", "Lead Actor", "Star", "Icon"], baseHourlyCents: 1800)
        case .singer: return CareerLevel.ladder(["Busker", "Open-Mic Regular", "Session Singer", "Touring Vocalist", "Headliner", "Legend"], baseHourlyCents: 1600)
        case .filmmaker: return CareerLevel.ladder(["Production Assistant", "Camera Operator", "Editor", "Director of Photography", "Director", "Auteur"], baseHourlyCents: 1900)
        case .photographer: return CareerLevel.ladder(["Assistant", "Freelancer", "Staff Photographer", "Photo Editor", "Renowned Photographer"], baseHourlyCents: 1700)
        case .contentCreator: return CareerLevel.ladder(["Newcomer", "Micro-Creator", "Creator", "Influencer", "Media Personality"], baseHourlyCents: 1200)
        case .retail: return CareerLevel.ladder(["Sales Associate", "Senior Associate", "Shift Lead", "Assistant Manager", "Store Manager"], baseHourlyCents: 1650)
        case .restaurant: return CareerLevel.ladder(["Dishwasher", "Line Cook", "Server", "Sous Chef", "Head Chef", "Restaurateur"], baseHourlyCents: 1600)
        case .teacher: return CareerLevel.ladder(["Substitute", "Teacher", "Senior Teacher", "Department Head", "Principal"], baseHourlyCents: 2600)
        case .businessOwner: return CareerLevel.ladder(["Side Hustler", "Small Business Owner", "Entrepreneur", "CEO", "Mogul"], baseHourlyCents: 2200)
        case .athlete: return CareerLevel.ladder(["Amateur", "Semi-Pro", "Professional", "All-Star", "Champion", "Hall of Famer"], baseHourlyCents: 2000)
        }
    }

    public var primarySkill: String {
        switch self {
        case .actor: return "acting"
        case .singer: return "singing"
        case .filmmaker: return "filmmaking"
        case .photographer: return "photography"
        case .contentCreator: return "charisma"
        case .retail: return "charisma"
        case .restaurant: return "cooking"
        case .teacher: return "logic"
        case .businessOwner: return "business"
        case .athlete: return "fitness"
        }
    }
}

public struct CareerLevel: Codable, Equatable, Sendable {
    public var title: String
    public var hourlyWageCents: Int64
    public var performanceToPromote: Double
    public static func ladder(_ titles: [String], baseHourlyCents: Int64) -> [CareerLevel] {
        titles.enumerated().map { i, t in
            CareerLevel(title: t, hourlyWageCents: Int64(Double(baseHourlyCents) * pow(1.45, Double(i))),
                        performanceToPromote: 70 + Double(i) * 4)
        }
    }
}

public struct Employment: Codable, Equatable, Sendable {
    public var track: CareerTrack
    public var level: Int = 1
    public var performance: Double = 50     // 0...100
    public var hoursWorkedThisPeriod: Double = 0
    public var fame: Double = 0             // 0...100, entertainment careers
    public var workplaceName: String
    public init(track: CareerTrack, workplaceName: String) { self.track = track; self.workplaceName = workplaceName }

    public var currentLevel: CareerLevel { track.levels[min(level, track.levels.count) - 1] }

    /// Records a work shift, adjusting performance from mood and skill. Returns earned cents.
    public mutating func workShift(hours: Double, mood: Double, skill: Double) -> Int64 {
        hoursWorkedThisPeriod += hours
        performance = min(100, max(0, performance + hours * (0.6 * mood + 0.15 * skill / 10 + 0.1)))
        if [.actor, .singer, .filmmaker, .contentCreator, .athlete].contains(track) {
            fame = min(100, fame + hours * 0.02 * Double(level))
        }
        return Int64(Double(currentLevel.hourlyWageCents) * hours)
    }

    /// Promotes when performance passes the threshold. Returns true on promotion.
    public mutating func evaluatePromotion() -> Bool {
        guard level < track.levels.count, performance >= currentLevel.performanceToPromote else { return false }
        level += 1
        performance = 40
        return true
    }
}

/// Hollywood career expansion architecture: auditions/casting/productions are modelled
/// as data so future content packs can add gameplay. V0.1.0 includes the data model and
/// a basic audition roll only.
public struct CastingCall: Codable, Identifiable, Equatable, Sendable {
    public enum ProductionKind: String, Codable, Sendable { case movie, television, theater, commercial }
    public var id: UUID = UUID()
    public var title: String
    public var kind: ProductionKind
    public var roleName: String
    public var requiredLevel: Int
    public var payCents: Int64
    public var fameReward: Double

    /// Deterministic audition outcome from skill, level and a seed.
    public func audition(actingSkill: Double, careerLevel: Int, seed: UInt64) -> Bool {
        var rng = SeededRandom(seed: seed)
        let chance = 0.25 + actingSkill / 20 + Double(careerLevel - requiredLevel) * 0.12
        return Double(rng.nextFloat()) < min(0.95, max(0.05, chance))
    }
}

/// Price list for V0.1.0 shops and services (fictional).
public enum PriceList {
    public static let subwayFareCents: Int64 = 290
    public static let busFareCents: Int64 = 290
    public static let taxiBaseCents: Int64 = 300
    public static let taxiPerKmCents: Int64 = 218
    public static let ferryFareCents: Int64 = 0
    public static let coffeeCents: Int64 = 450
    public static let cafeMealCents: Int64 = 1450
    public static let groceryBagCents: Int64 = 3800
    public static let apartmentMonthlyRentCents: Int64 = 3_400_00
    public static let apartmentPurchaseCents: Int64 = 950_000_00
}
