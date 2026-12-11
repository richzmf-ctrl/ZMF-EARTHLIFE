// Living Earth — local decision making: utility AI + behaviour trees.
// Runs entirely on device; no language model or network is involved.
import Foundation
import simd

// MARK: - Utility AI

public struct ActionCandidate: Equatable, Sendable {
    public var objectID: String?          // nil for social / travel actions
    public var targetCitizen: UUID?
    public var advertisement: Advertisement
    public var position: Vec3?
    public var score: Double
}

public enum UtilityAI {
    /// Diminishing-returns response curve: low needs matter far more than high ones.
    public static func urgency(_ value: Double) -> Double {
        let v = min(1, max(0, value))
        return pow(1 - v, 2.2) * 10 + (v < 0.15 ? 6 : 0)
    }

    public static func score(_ ad: Advertisement, for c: Citizen, distance: Double, funds: Int64,
                             activity: ScheduledActivity) -> Double {
        if ad.costCents > funds { return -1 }
        if let item = ad.requiresItem, !c.inventory.contains(where: { $0.itemID == item && $0.quantity > 0 }) { return -1 }
        var gain = 0.0
        for (need, delta) in ad.totalDelta {
            let before = c.needs[need]
            let after = min(1, max(0, before + delta))
            gain += urgency(before) - urgency(after)
        }
        // Producing an item (cooking, groceries) is valuable when hungry and stock is low.
        if ad.producesItem == "food.meal" { gain += urgency(c.needs[.hunger]) * 0.9 }
        if ad.producesItem == "food.groceries" {
            let stock = c.inventory.first { $0.itemID == "food.groceries" }?.quantity ?? 0
            gain += stock == 0 ? 3 + urgency(c.needs[.hunger]) * 0.5 : 0.2
        }
        // Personality and schedule biases.
        let p = c.personality
        switch ad.action {
        case .exercise: gain *= p.traits.contains(.active) ? 1.6 : (p.traits.contains(.lazy) ? 0.5 : 1)
                        if activity == .exercise { gain += 4 }
        case .readBook: gain *= p.traits.contains(.bookworm) ? 1.8 : 1
        case .watchTV: gain *= p.traits.contains(.lazy) ? 1.4 : 1
        case .cookMeal: gain *= p.traits.contains(.foodie) ? 1.4 : 1
        case .sleep: if activity == .sleep { gain += 6 } else if c.needs[.energy] > 0.35 { gain *= 0.2 }
        case .buyClothes: gain *= p.traits.contains(.frugal) ? 0.4 : 1
        default: break
        }
        if ad.action.isSocial { gain *= 0.6 + p.extraversion * 0.8 }
        // Travel cost: ~1 point per 40 m.
        return gain - distance / 40 - Double(ad.costCents) / 5000
    }

    /// Chooses among the top candidates with softmax-like weighting for natural variety.
    public static func choose(_ candidates: [ActionCandidate], rng: inout SeededRandom) -> ActionCandidate? {
        let valid = candidates.filter { $0.score > 0.05 }.sorted { $0.score > $1.score }
        guard !valid.isEmpty else { return nil }
        let top = Array(valid.prefix(3))
        let best = top[0].score
        let weights = top.map { exp(($0.score - best) * 1.5) }
        let total = weights.reduce(0, +)
        var r = Double(rng.nextFloat()) * total
        for (i, w) in weights.enumerated() {
            r -= w
            if r <= 0 { return top[i] }
        }
        return top[0]
    }
}

// MARK: - Behaviour trees

public enum BTStatus: Sendable { case success, failure, running }

public class BTNode {
    public init() {}
    public func tick(_ ctx: BTContext) -> BTStatus { .failure }
}

/// Blackboard passed through the tree.
public final class BTContext {
    public var citizen: Citizen
    public var hour: Double
    public var isWeekday: Bool
    public var atHome: Bool
    public var decision: CitizenDecision?
    public init(citizen: Citizen, hour: Double, isWeekday: Bool, atHome: Bool) {
        self.citizen = citizen; self.hour = hour; self.isWeekday = isWeekday; self.atHome = atHome
    }
}

public final class BTSequence: BTNode {
    let children: [BTNode]
    public init(_ c: [BTNode]) { children = c }
    public override func tick(_ ctx: BTContext) -> BTStatus {
        for c in children {
            let s = c.tick(ctx)
            if s != .success { return s }
        }
        return .success
    }
}

public final class BTSelector: BTNode {
    let children: [BTNode]
    public init(_ c: [BTNode]) { children = c }
    public override func tick(_ ctx: BTContext) -> BTStatus {
        for c in children {
            let s = c.tick(ctx)
            if s != .failure { return s }
        }
        return .failure
    }
}

public final class BTCondition: BTNode {
    let predicate: (BTContext) -> Bool
    public init(_ p: @escaping (BTContext) -> Bool) { predicate = p }
    public override func tick(_ ctx: BTContext) -> BTStatus { predicate(ctx) ? .success : .failure }
}

public final class BTAction: BTNode {
    let body: (BTContext) -> BTStatus
    public init(_ b: @escaping (BTContext) -> BTStatus) { body = b }
    public override func tick(_ ctx: BTContext) -> BTStatus { body(ctx) }
}

public enum CitizenDecision: Equatable, Sendable {
    case goToWork
    case goHome
    case useUtility          // fall through to utility AI over nearby objects / citizens
    case attendEvent(String)
}

/// Standard top-level citizen tree: obligations first, then needs-driven utility.
public enum CitizenBrain {
    public static func makeTree() -> BTNode {
        BTSelector([
            // Critical needs override everything.
            BTSequence([
                BTCondition { ctx in NeedKind.allCases.contains { ctx.citizen.needs[$0] < 0.12 && $0 != .emotional } },
                BTAction { ctx in ctx.decision = .useUtility; return .success },
            ]),
            // Work hours: commute to work.
            BTSequence([
                BTCondition { ctx in ctx.citizen.scheduledActivity(hour: ctx.hour, isWeekday: ctx.isWeekday) == .work },
                BTCondition { ctx in ctx.citizen.location != .work },
                BTAction { ctx in ctx.decision = .goToWork; return .success },
            ]),
            // Night: head home to sleep.
            BTSequence([
                BTCondition { ctx in ctx.citizen.scheduledActivity(hour: ctx.hour, isWeekday: ctx.isWeekday) == .sleep },
                BTCondition { ctx in !ctx.atHome },
                BTAction { ctx in ctx.decision = .goHome; return .success },
            ]),
            BTAction { ctx in ctx.decision = .useUtility; return .success },
        ])
    }
}
