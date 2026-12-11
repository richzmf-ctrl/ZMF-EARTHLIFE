// Living Earth — interactive objects and the actions they advertise.
// The same advertisements drive player commands and autonomous utility AI.
import Foundation
import simd

public enum ObjectKind: String, Codable, CaseIterable, Sendable {
    case bed, chair, sofa, diningTable, fridge, stove, counter, sink, shower, bathtub, toilet,
         television, computer, wardrobe, mirror, bookshelf, lamp, plant, rug, desk, nightstand,
         shopRegister, clothingRack, groceryShelf, cafeCounter, cafeTable, parkBench, treadmill, door

    public var displayName: String {
        switch self {
        case .diningTable: return "Dining Table"
        case .shopRegister: return "Register"
        case .clothingRack: return "Clothing Rack"
        case .groceryShelf: return "Grocery Shelf"
        case .cafeCounter: return "Café Counter"
        case .cafeTable: return "Café Table"
        case .parkBench: return "Park Bench"
        default: return rawValue.prefix(1).uppercased() + rawValue.dropFirst()
        }
    }
}

public enum ActionID: String, Codable, CaseIterable, Sendable {
    case sleep, nap, sit, relax, grabSnack, cookMeal, eatMeal, shower, bath, useToilet, washHands,
         watchTV, browseWeb, changeOutfit, checkMirror, readBook, exercise, buyGroceries, buyClothes,
         buyCoffee, eatAtCafe, chat, joke, compliment, flirt, hug, argue, callFriend, goToWork, goHome, wander

    public var displayName: String {
        switch self {
        case .grabSnack: return "Grab a Snack"
        case .cookMeal: return "Prepare Food"
        case .eatMeal: return "Eat Meal"
        case .useToilet: return "Use Toilet"
        case .washHands: return "Wash Hands"
        case .watchTV: return "Watch TV"
        case .browseWeb: return "Browse the Web"
        case .changeOutfit: return "Change Clothes"
        case .checkMirror: return "Check Mirror"
        case .readBook: return "Read a Book"
        case .buyGroceries: return "Buy Groceries"
        case .buyClothes: return "Shop for Clothes"
        case .buyCoffee: return "Buy Coffee"
        case .eatAtCafe: return "Eat at Café"
        case .callFriend: return "Call a Friend (Phone)"
        case .goToWork: return "Go to Work"
        case .goHome: return "Go Home"
        default: return rawValue.prefix(1).uppercased() + rawValue.dropFirst()
        }
    }

    /// Animation pose the embodied character uses while performing.
    public var pose: CharacterPose {
        switch self {
        case .sleep, .nap: return .lying
        case .sit, .relax, .watchTV, .eatMeal, .browseWeb, .readBook, .useToilet, .eatAtCafe: return .sitting
        case .exercise: return .running
        case .chat, .joke, .compliment, .flirt, .hug, .argue: return .talking
        case .callFriend: return .phone
        default: return .standingUse
        }
    }

    public var isSocial: Bool { [.chat, .joke, .compliment, .flirt, .hug, .argue].contains(self) }
}

public enum CharacterPose: String, Codable, Sendable {
    case idle, walking, running, sitting, lying, standingUse, talking, phone
}

public struct Advertisement: Codable, Equatable, Sendable {
    public var action: ActionID
    /// Need change per in-game hour while performing.
    public var needRates: [NeedKind: Double]
    public var durationHours: Double
    public var costCents: Int64
    public var requiresItem: String?
    public var producesItem: String?
    public var consumesItem: Bool

    public init(_ action: ActionID, rates: [NeedKind: Double], hours: Double, cost: Int64 = 0,
                requires: String? = nil, produces: String? = nil, consumes: Bool = false) {
        self.action = action; needRates = rates; durationHours = hours; costCents = cost
        requiresItem = requires; producesItem = produces; consumesItem = consumes
    }

    /// Total need change if performed to completion.
    public var totalDelta: [NeedKind: Double] { needRates.mapValues { $0 * durationHours } }
}

public struct InteractableObject: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var kind: ObjectKind
    public var lotID: String
    public var position: Vec3        // interaction point (feet), engine metres
    public var yaw: Float
    public var occupiedBy: UUID?
    public var catalogID: String?

    public init(id: String, kind: ObjectKind, lotID: String, position: Vec3, yaw: Float = 0, catalogID: String? = nil) {
        self.id = id; self.kind = kind; self.lotID = lotID; self.position = position; self.yaw = yaw; self.catalogID = catalogID
    }

    public var advertisements: [Advertisement] { ObjectAdvertisements.list(for: kind) }
}

public enum ObjectAdvertisements {
    public static func list(for kind: ObjectKind) -> [Advertisement] {
        switch kind {
        case .bed:
            return [Advertisement(.sleep, rates: [.energy: 0.14, .comfort: 0.1], hours: 7.5),
                    Advertisement(.nap, rates: [.energy: 0.12, .comfort: 0.1], hours: 1.5)]
        case .chair, .cafeTable:
            return [Advertisement(.sit, rates: [.comfort: 0.5], hours: 0.5)]
        case .sofa:
            return [Advertisement(.relax, rates: [.comfort: 0.6, .energy: 0.03], hours: 1),
                    Advertisement(.nap, rates: [.energy: 0.1, .comfort: 0.3], hours: 1.5)]
        case .parkBench:
            return [Advertisement(.relax, rates: [.comfort: 0.4, .fun: 0.15], hours: 0.75)]
        case .fridge:
            return [Advertisement(.grabSnack, rates: [.hunger: 1.2], hours: 0.25, requires: "food.groceries", consumes: true),
                    Advertisement(.cookMeal, rates: [.hunger: 0.1, .fun: 0.1], hours: 0.75, requires: "food.groceries",
                                  produces: "food.meal", consumes: true)]
        case .stove, .counter:
            return [Advertisement(.cookMeal, rates: [.hunger: 0.1, .fun: 0.15], hours: 0.75, requires: "food.groceries",
                                  produces: "food.meal", consumes: true)]
        case .diningTable:
            return [Advertisement(.eatMeal, rates: [.hunger: 1.6, .comfort: 0.2], hours: 0.5, requires: "food.meal", consumes: true)]
        case .shower:
            return [Advertisement(.shower, rates: [.hygiene: 2.5, .comfort: 0.3], hours: 0.33)]
        case .bathtub:
            return [Advertisement(.bath, rates: [.hygiene: 1.2, .comfort: 0.6, .fun: 0.2], hours: 0.75)]
        case .toilet:
            return [Advertisement(.useToilet, rates: [.bladder: 6, .hygiene: -0.2], hours: 0.15)]
        case .sink:
            return [Advertisement(.washHands, rates: [.hygiene: 1.0], hours: 0.1)]
        case .television:
            return [Advertisement(.watchTV, rates: [.fun: 0.45, .comfort: 0.1], hours: 1)]
        case .computer, .desk:
            return [Advertisement(.browseWeb, rates: [.fun: 0.35, .social: 0.1], hours: 1)]
        case .wardrobe:
            return [Advertisement(.changeOutfit, rates: [.comfort: 0.6], hours: 0.1)]
        case .mirror:
            return [Advertisement(.checkMirror, rates: [.emotional: 0.5], hours: 0.1)]
        case .bookshelf:
            return [Advertisement(.readBook, rates: [.fun: 0.3, .comfort: 0.05], hours: 1)]
        case .treadmill:
            return [Advertisement(.exercise, rates: [.fun: 0.2, .energy: -0.15, .hygiene: -0.3], hours: 0.75)]
        case .groceryShelf, .shopRegister:
            return [Advertisement(.buyGroceries, rates: [.fun: 0.05], hours: 0.3, cost: PriceList.groceryBagCents, produces: "food.groceries")]
        case .clothingRack:
            return [Advertisement(.buyClothes, rates: [.fun: 0.5], hours: 0.4)]
        case .cafeCounter:
            return [Advertisement(.buyCoffee, rates: [.energy: 0.6, .fun: 0.2], hours: 0.2, cost: PriceList.coffeeCents),
                    Advertisement(.eatAtCafe, rates: [.hunger: 1.6, .social: 0.3, .fun: 0.2], hours: 0.6, cost: PriceList.cafeMealCents)]
        case .lamp, .plant, .rug, .nightstand, .door:
            return []
        }
    }
}

/// Social interactions between two citizens.
public enum SocialModel {
    public struct Outcome: Equatable, Sendable {
        public var success: Bool
        public var friendshipDelta: Double
        public var romanceDelta: Double
        public var socialNeedGain: Double
    }

    public static func resolve(_ action: ActionID, actor: Citizen, target: Citizen, rng: inout SeededRandom) -> Outcome {
        let rel = actor.relationships[target.id] ?? Relationship()
        let compat = 1 - abs(actor.personality.extraversion - target.personality.extraversion) * 0.5
            - abs(actor.personality.openness - target.personality.openness) * 0.3
        let mood = (target.needs.mood + 1) / 2
        var chance = 0.45 + compat * 0.3 + mood * 0.2 + rel.friendship / 400
        var f = 0.0, r = 0.0, s = 0.25
        switch action {
        case .chat: chance += 0.25; f = 3; s = 0.3
        case .joke: f = 5; s = 0.3; if target.personality.traits.contains(.cheerful) { chance += 0.15 }
        case .compliment: f = 4; r = 1; s = 0.25
        case .flirt:
            let interested = target.relationshipPreferences.interestedInRomance &&
                target.relationshipPreferences.attractedTo.contains(actor.pronouns)
            chance = interested ? chance - 0.2 + rel.friendship / 200 + rel.romance / 150 : 0.02
            f = 1; r = 8; s = 0.25
        case .hug: chance = rel.friendship > 25 ? chance + 0.2 : chance - 0.35; f = 6; r = 1; s = 0.35
        case .argue: chance = 1; f = -12; s = -0.1
        default: break
        }
        let success = Double(rng.nextFloat()) < min(0.97, max(0.03, chance))
        if action == .argue { return Outcome(success: true, friendshipDelta: f, romanceDelta: -3, socialNeedGain: s) }
        return success ? Outcome(success: true, friendshipDelta: f, romanceDelta: r, socialNeedGain: s)
                       : Outcome(success: false, friendshipDelta: -abs(f) * 0.6, romanceDelta: -abs(r) * 0.5, socialNeedGain: 0.05)
    }
}
