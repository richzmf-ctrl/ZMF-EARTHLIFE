// Living Earth — persistent digital citizens, relationships and households.
// All citizens are fictional.
import Foundation
import simd

public struct Relationship: Codable, Equatable, Sendable {
    public var friendship: Double = 0     // −100...100
    public var romance: Double = 0        // 0...100
    public var familiarity: Double = 0    // 0...100 (how well they know each other)
    public var lastInteraction: Date?
    public var isPartner = false
    public var isSpouse = false
    public init() {}

    public var label: String {
        if isSpouse { return "Spouse" }
        if isPartner { return "Partner" }
        if romance > 40 { return "Romantic interest" }
        switch friendship {
        case ..<(-40): return "Enemy"
        case ..<(-10): return "Disliked"
        case ..<10: return familiarity > 5 ? "Acquaintance" : "Stranger"
        case ..<40: return "Friend"
        default: return "Good friend"
        }
    }
}

public struct DailyScheduleEntry: Codable, Equatable, Sendable {
    public var startHour: Double    // 0...24
    public var endHour: Double
    public var activity: ScheduledActivity
    public var weekdaysOnly: Bool
    public init(startHour: Double, endHour: Double, activity: ScheduledActivity, weekdaysOnly: Bool = false) {
        self.startHour = startHour; self.endHour = endHour; self.activity = activity; self.weekdaysOnly = weekdaysOnly
    }
    public func contains(hour: Double) -> Bool {
        startHour <= endHour ? (hour >= startHour && hour < endHour) : (hour >= startHour || hour < endHour)
    }
}

public enum ScheduledActivity: String, Codable, Sendable {
    case sleep, work, school, commute, freeTime, exercise, shopping, socialize
}

public enum CitizenLocation: Codable, Equatable, Sendable {
    case home
    case work
    case lot(String)                 // interior lot identifier
    case outdoors(x: Float, z: Float)
    case traveling(destination: String)
    case offscreen(regionID: String) // statistically simulated

    public var label: String {
        switch self {
        case .home: return "Home"
        case .work: return "Work"
        case .lot(let id): return id
        case .outdoors: return "Outdoors"
        case .traveling(let d): return "Traveling to \(d)"
        case .offscreen(let r): return "Elsewhere (\(r))"
        }
    }
}

public struct Citizen: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var firstName: String
    public var lastName: String
    public var pronouns: Pronouns
    public var customPronouns: String?
    public var birthDate: Date
    public var appearance: HumanAppearance
    public var outfits: OutfitSet
    public var personality: Personality
    public var likes: [String]
    public var dislikes: [String]
    public var hobbies: [String]
    public var aspiration: Aspiration
    public var relationshipPreferences: RelationshipPreferences
    public var careerInterests: [CareerTrack]
    public var householdID: UUID?
    public var job: Employment?
    public var needs: Needs
    public var relationships: [UUID: Relationship]
    public var memories: [MemoryEntry]
    public var inventory: [InventoryItem]
    public var schedule: [DailyScheduleEntry]
    public var location: CitizenLocation
    public var skills: [String: Double]
    public var isPlayerControlled: Bool
    /// Persistent citizens are fully simulated nearby and statistically elsewhere.
    public var isPersistent: Bool

    public init(id: UUID = UUID(), firstName: String, lastName: String, pronouns: Pronouns = .theyThem,
                birthDate: Date, appearance: HumanAppearance = HumanAppearance(), personality: Personality = Personality()) {
        self.id = id
        self.firstName = firstName
        self.lastName = lastName
        self.pronouns = pronouns
        self.birthDate = birthDate
        self.appearance = appearance
        self.outfits = OutfitSet.defaultSet
        self.personality = personality
        likes = []; dislikes = []; hobbies = []
        aspiration = .popularity
        relationshipPreferences = RelationshipPreferences()
        careerInterests = []
        needs = Needs()
        relationships = [:]
        memories = []
        inventory = []
        schedule = Citizen.defaultSchedule
        location = .home
        skills = [:]
        isPlayerControlled = false
        isPersistent = true
    }

    public var fullName: String { "\(firstName) \(lastName)" }

    public func ageYears(at date: Date) -> Double {
        date.timeIntervalSince(birthDate) / (365.2425 * 86_400)
    }

    public func ageStage(at date: Date) -> AgeStage { AgeStage.stage(forAge: ageYears(at: date)) }

    public static let defaultSchedule: [DailyScheduleEntry] = [
        DailyScheduleEntry(startHour: 23, endHour: 7, activity: .sleep),
        DailyScheduleEntry(startHour: 8.5, endHour: 17, activity: .work, weekdaysOnly: true),
        DailyScheduleEntry(startHour: 18, endHour: 19, activity: .exercise),
    ]

    public func scheduledActivity(hour: Double, isWeekday: Bool) -> ScheduledActivity {
        for e in schedule where e.contains(hour: hour) && (!e.weekdaysOnly || isWeekday) {
            if e.activity == .work && job == nil { continue }
            return e.activity
        }
        return .freeTime
    }

    public mutating func remember(_ text: String, impact: Double, date: Date, with other: UUID? = nil) {
        memories.append(MemoryEntry(date: date, text: text, emotionalImpact: impact, otherCitizen: other))
        if memories.count > 200 {
            // Keep the most emotionally significant memories when trimming.
            memories.sort { abs($0.emotionalImpact) > abs($1.emotionalImpact) }
            memories = Array(memories.prefix(150)).sorted { $0.date < $1.date }
        }
    }

    public mutating func addItem(_ id: String, quantity: Int = 1) {
        if let i = inventory.firstIndex(where: { $0.itemID == id }) { inventory[i].quantity += quantity }
        else { inventory.append(InventoryItem(itemID: id, quantity: quantity)) }
    }

    @discardableResult
    public mutating func removeItem(_ id: String, quantity: Int = 1) -> Bool {
        guard let i = inventory.firstIndex(where: { $0.itemID == id }), inventory[i].quantity >= quantity else { return false }
        inventory[i].quantity -= quantity
        if inventory[i].quantity == 0 { inventory.remove(at: i) }
        return true
    }
}

public struct RelationshipPreferences: Codable, Equatable, Sendable {
    public var interestedInRomance = true
    public var attractedTo: Set<Pronouns> = Set(Pronouns.allCases)
    public init() {}
}

public struct Household: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var memberIDs: [UUID]
    public var account: BankAccount
    public var homeLotID: String?
    public var tenure: Tenure
    public init(id: UUID = UUID(), name: String, memberIDs: [UUID] = [], funds: Int64 = 20_000_00) {
        self.id = id; self.name = name; self.memberIDs = memberIDs
        self.account = BankAccount(balanceCents: funds)
        self.tenure = .none
    }
}

public enum Tenure: Codable, Equatable, Sendable {
    case none
    case renting(lotID: String, monthlyRentCents: Int64)
    case owning(lotID: String, purchasePriceCents: Int64)
}
