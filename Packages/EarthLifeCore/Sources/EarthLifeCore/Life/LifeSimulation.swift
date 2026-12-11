// Living Earth — the life simulation orchestrator.
//
// Level-of-detail simulation:
//  * Embodied citizens (nearby, rendered; target 10–20) run the full behaviour tree +
//    utility AI, walk to objects and perform timed actions.
//  * All other persistent citizens run a cheap statistical schedule model once per game hour.
//  * After the app was closed, `catchUp` replays elapsed time statistically (capped).
import Foundation
import simd

public struct PendingAction: Codable, Equatable, Sendable {
    public var advertisement: Advertisement
    public var objectID: String?
    public var targetCitizen: UUID?
}

public enum ActivityState: Codable, Equatable, Sendable {
    case idle
    case moving(target: Vec3, then: PendingAction?)
    case performing(PendingAction, remainingHours: Double)
    case away(until: Date, reason: String)

    public var pose: CharacterPose {
        switch self {
        case .idle: return .idle
        case .moving: return .walking
        case .performing(let a, _): return a.advertisement.action.pose
        case .away: return .idle
        }
    }

    public var label: String {
        switch self {
        case .idle: return "Idle"
        case .moving(_, let then): return then.map { "Going to \($0.advertisement.action.displayName.lowercased())" } ?? "Walking"
        case .performing(let a, _): return a.advertisement.action.displayName
        case .away(_, let r): return r
        }
    }
}

public struct SimLogEntry: Codable, Equatable, Sendable {
    public var date: Date
    public var citizenID: UUID?
    public var text: String
}

public final class LifeSimulation {
    public var clock: GameClock
    public var events: EventCalendar
    public private(set) var citizens: [UUID: Citizen] = [:]
    public private(set) var households: [UUID: Household] = [:]
    public private(set) var objects: [String: InteractableObject] = [:]
    public private(set) var states: [UUID: ActivityState] = [:]
    public private(set) var log: [SimLogEntry] = []
    /// Positions of embodied citizens, written by the embodiment layer each frame.
    public private(set) var positions: [UUID: Vec3] = [:]
    public var embodied: Set<UUID> = []
    public var homeAnchors: [UUID: Vec3] = [:]      // household -> home entry point
    public var workAnchor: Vec3 = .zero              // where commuting citizens leave the map
    public var autonomyForPlayer = false
    public var maxEmbodied = 16
    private var rng: SeededRandom
    private var statisticalAccumulator: Double = 0
    private var lastDay: Int = -1
    private let brain = CitizenBrain.makeTree()

    public init(clock: GameClock, seed: UInt64 = 42) {
        self.clock = clock
        self.events = EventCalendar()
        rng = SeededRandom(seed: seed)
    }

    // MARK: Registry

    public func add(_ c: Citizen) { citizens[c.id] = c; states[c.id] = states[c.id] ?? .idle }
    public func update(_ c: Citizen) { citizens[c.id] = c }
    public func remove(citizen id: UUID) { citizens[id] = nil; states[id] = nil; embodied.remove(id); positions[id] = nil }
    public func add(_ h: Household) { households[h.id] = h }
    public func update(_ h: Household) { households[h.id] = h }
    public func add(_ o: InteractableObject) { objects[o.id] = o }
    public func removeObject(_ id: String) { objects[id] = nil }
    public func setObjects(_ list: [InteractableObject]) { objects = Dictionary(uniqueKeysWithValues: list.map { ($0.id, $0) }) }

    public func setPosition(_ id: UUID, _ p: Vec3) { positions[id] = p }

    public func household(of c: Citizen) -> Household? { c.householdID.flatMap { households[$0] } }

    func post(_ text: String, _ id: UUID? = nil) {
        log.append(SimLogEntry(date: clock.date, citizenID: id, text: text))
        if log.count > 300 { log.removeFirst(log.count - 300) }
    }

    // MARK: Money helpers

    @discardableResult
    public func charge(_ citizenID: UUID, cents: Int64, _ category: TransactionCategory, memo: String) -> Bool {
        guard let hid = citizens[citizenID]?.householdID, var h = households[hid] else { return false }
        do { try h.account.withdraw(cents, category, memo: memo, date: clock.date) } catch { return false }
        households[hid] = h
        return true
    }

    public func pay(_ citizenID: UUID, cents: Int64, _ category: TransactionCategory, memo: String) {
        guard cents > 0, let hid = citizens[citizenID]?.householdID, var h = households[hid] else { return }
        try? h.account.deposit(cents, category, memo: memo, date: clock.date)
        households[hid] = h
    }

    func funds(of c: Citizen) -> Int64 { household(of: c)?.account.balanceCents ?? 0 }

    // MARK: Player commands

    /// Queues an object interaction for a citizen (player command or autonomy).
    public func command(_ id: UUID, objectID: String, action: ActionID) -> Bool {
        guard let o = objects[objectID], let ad = o.advertisements.first(where: { $0.action == action }),
              let c = citizens[id] else { return false }
        if UtilityAI.score(ad, for: c, distance: 0, funds: funds(of: c), activity: .freeTime) < 0 { return false }
        states[id] = .moving(target: o.position, then: PendingAction(advertisement: ad, objectID: objectID, targetCitizen: nil))
        return true
    }

    public func socialCommand(_ id: UUID, target: UUID, action: ActionID) -> Bool {
        guard action.isSocial, citizens[id] != nil, citizens[target] != nil else { return false }
        let ad = Advertisement(action, rates: [.social: 0.8, .fun: 0.2], hours: 0.25)
        let p = positions[target] ?? .zero
        states[id] = .moving(target: p, then: PendingAction(advertisement: ad, objectID: nil, targetCitizen: target))
        return true
    }

    /// Phone call: instant social action that needs no target nearby.
    public func phoneCall(_ id: UUID, target: UUID) {
        let ad = Advertisement(.callFriend, rates: [.social: 0.9, .fun: 0.2], hours: 0.3)
        states[id] = .performing(PendingAction(advertisement: ad, objectID: nil, targetCitizen: target), remainingHours: ad.durationHours)
    }

    public func cancel(_ id: UUID) { releaseObject(of: id); states[id] = .idle }

    // MARK: Simulation tick

    /// Advances the simulation by real elapsed seconds at the current clock speed.
    public func tick(realSeconds: Double) {
        let g = clock.tick(realSeconds: realSeconds)
        guard g > 0 else { return }
        step(gameSeconds: g)
    }

    public func step(gameSeconds g: Double) {
        let hours = g / 3600
        dailyEvents()
        for id in Array(citizens.keys) {
            if embodied.contains(id) { detailedUpdate(id, hours: hours) }
        }
        // Evaluate each completed game hour at its own time of day (not all at "now").
        let startDate = clock.date.addingTimeInterval(-g)
        var hoursToBoundary = 1 - statisticalAccumulator
        statisticalAccumulator += hours
        while statisticalAccumulator >= 1 {
            statisticalAccumulator -= 1
            let when = startDate.addingTimeInterval(hoursToBoundary * 3600)
            for id in citizens.keys where !embodied.contains(id) { statisticalHour(id, at: when) }
            hoursToBoundary += 1
        }
    }

    /// Replays elapsed real time while the app was closed (statistical only, max 7 game days).
    public func catchUp(realSecondsAway: Double, speedWhileAway: TimeSpeed = .normal) -> Int {
        let g = min(realSecondsAway * speedWhileAway.multiplier, 7 * 86_400)
        let hours = Int(g / 3600)
        let wasEmbodied = embodied
        embodied = []
        for _ in 0..<hours {
            clock.advance(gameSeconds: 3600)
            dailyEvents()
            for id in citizens.keys { statisticalHour(id, at: clock.date) }
        }
        embodied = wasEmbodied
        if hours > 0 { post("Caught up \(hours) in-game hour(s) since your last session.") }
        return hours
    }

    private func dailyEvents() {
        let comps = clock.components
        let day = (comps.year ?? 0) * 400 + (comps.month ?? 0) * 32 + (comps.day ?? 0)
        guard day != lastDay else { return }
        let firstRun = lastDay == -1
        lastDay = day
        if firstRun { return }
        for e in events.events(on: comps) { post("Today: \(e.name)\(e.isFictional ? " (fictional event)" : "")") }
        // Birthdays and aging.
        for (id, var c) in citizens {
            let bc = clock.calendar.dateComponents([.month, .day], from: c.birthDate)
            if bc.month == comps.month && bc.day == comps.day && clock.agingEnabled {
                let age = Int(c.ageYears(at: clock.date).rounded())
                c.remember("Turned \(age)", impact: 0.6, date: clock.date)
                c.needs[.emotional] += 0.2
                citizens[id] = c
                post("🎂 \(c.fullName) is celebrating their birthday (\(age)).", id)
            }
        }
        // Monthly rent on the 1st.
        if comps.day == 1 {
            for (hid, var h) in households {
                if case .renting(let lot, let rent) = h.tenure {
                    do { try h.account.withdraw(rent, .rent, memo: "Rent: \(lot)", date: clock.date) }
                    catch { post("⚠️ Household \(h.name) could not pay rent.") }
                    households[hid] = h
                }
            }
        }
    }

    // MARK: Detailed (embodied) simulation

    private func detailedUpdate(_ id: UUID, hours: Double) {
        guard var c = citizens[id] else { return }
        let state = states[id] ?? .idle
        var asleep = false
        if case .performing(let a, _) = state, a.advertisement.action == .sleep || a.advertisement.action == .nap { asleep = true }
        c.needs.decay(hours: hours, personality: c.personality, asleep: asleep)
        citizens[id] = c

        switch state {
        case .idle:
            if c.isPlayerControlled && !autonomyForPlayer {
                // Players still auto-respond to critical bladder/energy failure.
                if c.needs[.energy] <= 0.01 { post("\(c.firstName) passed out from exhaustion.", id); forceSleep(id) }
                return
            }
            decide(id)
        case .moving(let target, let then):
            guard let p = positions[id] else { return }
            let d = simd_distance(Vec2(p.x, p.z), Vec2(target.x, target.z))
            if d < 0.8 {
                if let a = then { begin(id, a) } else { states[id] = .idle }
            }
        case .performing(let a, let remaining):
            applyRates(id, a.advertisement, hours: hours)
            let left = remaining - hours
            if left <= 0 {
                complete(id, a)
            } else if asleep, let cc = citizens[id], cc.needs[.energy] >= 0.99,
                      cc.scheduledActivity(hour: clock.hourOfDay, isWeekday: clock.isWeekday) != .sleep {
                complete(id, a)   // wake up early when fully rested
            } else {
                states[id] = .performing(a, remainingHours: left)
            }
        case .away(let until, _):
            if clock.date >= until { returnFromAway(id) }
        }
    }

    private func forceSleep(_ id: UUID) {
        let ad = Advertisement(.nap, rates: [.energy: 0.12], hours: 2)
        states[id] = .performing(PendingAction(advertisement: ad, objectID: nil, targetCitizen: nil), remainingHours: 2)
    }

    private func decide(_ id: UUID) {
        guard let c = citizens[id] else { return }
        let atHome = c.location == .home
        let ctx = BTContext(citizen: c, hour: clock.hourOfDay, isWeekday: clock.isWeekday, atHome: atHome)
        _ = brain.tick(ctx)
        switch ctx.decision ?? .useUtility {
        case .goToWork:
            states[id] = .moving(target: workAnchor, then: PendingAction(advertisement: Advertisement(.goToWork, rates: [:], hours: 0), objectID: nil, targetCitizen: nil))
        case .goHome:
            let home = c.householdID.flatMap { homeAnchors[$0] } ?? .zero
            states[id] = .moving(target: home, then: PendingAction(advertisement: Advertisement(.goHome, rates: [:], hours: 0), objectID: nil, targetCitizen: nil))
        case .attendEvent, .useUtility:
            chooseUtilityAction(id)
        }
    }

    public func candidates(for id: UUID) -> [ActionCandidate] {
        guard let c = citizens[id] else { return [] }
        let here = positions[id] ?? .zero
        let activity = c.scheduledActivity(hour: clock.hourOfDay, isWeekday: clock.isWeekday)
        let money = funds(of: c)
        var out: [ActionCandidate] = []
        for o in objects.values where o.occupiedBy == nil || o.occupiedBy == id {
            let dist = Double(simd_distance(here, o.position))
            if dist > 220 { continue }
            for ad in o.advertisements {
                let s = UtilityAI.score(ad, for: c, distance: dist, funds: money, activity: activity)
                out.append(ActionCandidate(objectID: o.id, targetCitizen: nil, advertisement: ad, position: o.position, score: s))
            }
        }
        // Social candidates: nearby embodied citizens that are not busy sleeping/away.
        for other in embodied where other != id {
            guard let op = positions[other], let oc = citizens[other] else { continue }
            if case .away = states[other] ?? .idle { continue }
            if case .performing(let a, _) = states[other] ?? .idle, a.advertisement.action == .sleep { continue }
            let dist = Double(simd_distance(here, op))
            if dist > 40 { continue }
            let rel = c.relationships[other] ?? Relationship()
            var actions: [ActionID] = [.chat, .joke, .compliment]
            if rel.friendship > 30 { actions.append(.hug) }
            if rel.friendship > 20 && c.relationshipPreferences.interestedInRomance &&
                c.relationshipPreferences.attractedTo.contains(oc.pronouns) && c.ageStage(at: clock.date) >= .youngAdult &&
                oc.ageStage(at: clock.date) >= .youngAdult { actions.append(.flirt) }
            for a in actions {
                let ad = Advertisement(a, rates: [.social: 0.8, .fun: 0.15], hours: 0.25)
                let s = UtilityAI.score(ad, for: c, distance: dist, funds: money, activity: activity)
                out.append(ActionCandidate(objectID: nil, targetCitizen: other, advertisement: ad, position: op, score: s))
            }
        }
        return out
    }

    private func chooseUtilityAction(_ id: UUID) {
        guard let pick = UtilityAI.choose(candidates(for: id), rng: &rng) else {
            // Nothing appealing: wander a little.
            let here = positions[id] ?? .zero
            let target = here + Vec3(rng.range(-6, 6), 0, rng.range(-6, 6))
            states[id] = .moving(target: target, then: nil)
            return
        }
        if let oid = pick.objectID { objects[oid]?.occupiedBy = id }
        states[id] = .moving(target: pick.position ?? .zero,
                             then: PendingAction(advertisement: pick.advertisement, objectID: pick.objectID, targetCitizen: pick.targetCitizen))
    }

    private func begin(_ id: UUID, _ a: PendingAction) {
        switch a.advertisement.action {
        case .goToWork:
            guard let c = citizens[id], c.job != nil else { states[id] = .idle; return }
            let endHour = c.schedule.first { $0.activity == .work }?.endHour ?? 17
            let hoursLeft = max(0.5, endHour - clock.hourOfDay)
            var cc = c; cc.location = .work; citizens[id] = cc
            states[id] = .away(until: clock.date.addingTimeInterval(hoursLeft * 3600), reason: "At work")
            charge(id, cents: PriceList.subwayFareCents, .transport, memo: "Subway fare")
            post("\(c.firstName) left for work.", id)
            return
        case .goHome:
            if var c = citizens[id] { c.location = .home; citizens[id] = c }
            states[id] = .idle
            return
        default: break
        }
        if a.advertisement.costCents > 0 {
            guard charge(id, cents: a.advertisement.costCents, .shopping, memo: a.advertisement.action.displayName) else {
                post("\(citizens[id]?.firstName ?? "Someone") couldn't afford \(a.advertisement.action.displayName.lowercased()).", id)
                releaseObject(of: id); states[id] = .idle; return
            }
        }
        if a.advertisement.consumesItem, let item = a.advertisement.requiresItem, var c = citizens[id] {
            guard c.removeItem(item) else { releaseObject(of: id); states[id] = .idle; return }
            citizens[id] = c
        }
        if a.advertisement.action.isSocial, let t = a.targetCitizen { resolveSocial(id, t, a.advertisement.action) }
        states[id] = .performing(a, remainingHours: a.advertisement.durationHours)
    }

    private func applyRates(_ id: UUID, _ ad: Advertisement, hours: Double) {
        guard var c = citizens[id] else { return }
        for (need, rate) in ad.needRates { c.needs[need] += rate * hours }
        // Skill gain for practice actions.
        switch ad.action {
        case .cookMeal: c.skills["cooking", default: 0] = min(10, c.skills["cooking", default: 0] + hours * 0.3)
        case .exercise: c.skills["fitness", default: 0] = min(10, c.skills["fitness", default: 0] + hours * 0.3)
        case .readBook: c.skills["logic", default: 0] = min(10, c.skills["logic", default: 0] + hours * 0.2)
        case .chat, .joke: c.skills["charisma", default: 0] = min(10, c.skills["charisma", default: 0] + hours * 0.2)
        default: break
        }
        citizens[id] = c
    }

    private func complete(_ id: UUID, _ a: PendingAction) {
        if let item = a.advertisement.producesItem, var c = citizens[id] {
            c.addItem(item, quantity: item == "food.groceries" ? 4 : 1)
            citizens[id] = c
        }
        if a.advertisement.action == .callFriend, let t = a.targetCitizen { resolveSocial(id, t, .chat) }
        releaseObject(of: id)
        states[id] = .idle
    }

    private func releaseObject(of id: UUID) {
        for (k, o) in objects where o.occupiedBy == id { objects[k]?.occupiedBy = nil }
    }

    private func returnFromAway(_ id: UUID) {
        guard var c = citizens[id] else { states[id] = .idle; return }
        if c.location == .work, var job = c.job {
            let hours = 8.0
            let wage = job.workShift(hours: hours, mood: c.needs.mood, skill: c.skills[job.track.primarySkill] ?? 0)
            if job.evaluatePromotion() {
                c.remember("Promoted to \(job.currentLevel.title)", impact: 0.8, date: clock.date)
                post("⭐ \(c.firstName) was promoted to \(job.currentLevel.title)!", id)
            }
            c.job = job
            c.needs[.energy] -= 0.25; c.needs[.fun] -= 0.15; c.needs[.hunger] -= 0.3
            c.location = .outdoors(x: workAnchor.x, z: workAnchor.z)
            citizens[id] = c
            pay(id, cents: wage, .wage, memo: "Wages: \(job.track.displayName)")
            post("\(c.firstName) earned \(BankAccount.format(wage)) at work.", id)
        }
        states[id] = .idle
    }

    public func resolveSocial(_ a: UUID, _ b: UUID, _ action: ActionID) {
        guard var ca = citizens[a], var cb = citizens[b] else { return }
        let out = SocialModel.resolve(action, actor: ca, target: cb, rng: &rng)
        var ra = ca.relationships[b] ?? Relationship()
        var rb = cb.relationships[a] ?? Relationship()
        ra.friendship = min(100, max(-100, ra.friendship + out.friendshipDelta))
        rb.friendship = min(100, max(-100, rb.friendship + out.friendshipDelta * 0.9))
        ra.romance = min(100, max(0, ra.romance + out.romanceDelta))
        rb.romance = min(100, max(0, rb.romance + out.romanceDelta * 0.9))
        ra.familiarity = min(100, ra.familiarity + 2); rb.familiarity = min(100, rb.familiarity + 2)
        ra.lastInteraction = clock.date; rb.lastInteraction = clock.date
        ca.needs[.social] += out.socialNeedGain; cb.needs[.social] += out.socialNeedGain * 0.8
        let verb = action.displayName.lowercased()
        if out.success {
            ca.remember("\(verb.capitalized) with \(cb.firstName) went well", impact: 0.2, date: clock.date, with: b)
        } else {
            ca.remember("\(verb.capitalized) with \(cb.firstName) went badly", impact: -0.3, date: clock.date, with: b)
        }
        if action == .flirt && out.success && ra.romance > 60 && rb.romance > 60 && !ra.isPartner {
            ra.isPartner = true; rb.isPartner = true
            post("💕 \(ca.firstName) and \(cb.firstName) are now partners.", a)
        }
        ca.relationships[b] = ra; cb.relationships[a] = rb
        citizens[a] = ca; citizens[b] = cb
        post("\(ca.firstName) → \(cb.firstName): \(action.displayName) \(out.success ? "✓" : "✗")", a)
    }

    public func propose(_ a: UUID, _ b: UUID) -> Bool {
        guard var ca = citizens[a], var cb = citizens[b], var ra = ca.relationships[b], var rb = cb.relationships[a],
              ra.isPartner, ra.romance > 75, rb.romance > 70 else { return false }
        ra.isSpouse = true; rb.isSpouse = true
        ca.relationships[b] = ra; cb.relationships[a] = rb
        ca.remember("Married \(cb.firstName)", impact: 1, date: clock.date, with: b)
        cb.remember("Married \(ca.firstName)", impact: 1, date: clock.date, with: a)
        citizens[a] = ca; citizens[b] = cb
        post("💍 \(ca.firstName) and \(cb.firstName) got married!", a)
        return true
    }

    // MARK: Statistical (distant) simulation

    func statisticalHour(_ id: UUID, at date: Date) {
        guard var c = citizens[id] else { return }
        let comps = clock.calendar.dateComponents([.hour, .minute, .weekday], from: date)
        let hour = Double(comps.hour ?? 0) + Double(comps.minute ?? 0) / 60
        let weekday = comps.weekday.map { $0 != 1 && $0 != 7 } ?? true
        let act = c.scheduledActivity(hour: hour, isWeekday: weekday)
        c.needs.decay(hours: 1, personality: c.personality, asleep: act == .sleep)
        let h = Int(hour)
        if [8, 13, 19].contains(h) { c.needs[.hunger] = max(c.needs[.hunger], 0.85) }
        if h == 7 { c.needs[.hygiene] = max(c.needs[.hygiene], 0.9); c.needs[.bladder] = 1 }
        if h % 4 == 0 { c.needs[.bladder] = 1 }
        c.needs[.comfort] = max(c.needs[.comfort], 0.55)
        switch act {
        case .work:
            if var job = c.job {
                let wage = job.workShift(hours: 1, mood: c.needs.mood, skill: c.skills[job.track.primarySkill] ?? 0)
                if job.evaluatePromotion() { c.remember("Promoted to \(job.currentLevel.title)", impact: 0.8, date: date) }
                c.job = job
                c.location = .work
                citizens[id] = c
                pay(id, cents: wage, .wage, memo: "Wages: \(job.track.displayName)")
                return
            }
        case .socialize, .freeTime:
            c.needs[.social] = min(1, c.needs[.social] + 0.08)
            c.needs[.fun] = min(1, c.needs[.fun] + 0.1)
        case .exercise:
            c.skills["fitness", default: 0] = min(10, c.skills["fitness", default: 0] + 0.2)
            c.needs[.fun] = min(1, c.needs[.fun] + 0.05)
        default: break
        }
        if act != .work && c.location == .work { c.location = .home }
        citizens[id] = c
    }

    // MARK: Embodiment budget

    /// Picks up to `maxEmbodied` citizens closest to the focus to simulate in detail.
    public func updateEmbodiment(focus: Vec3, candidatePositions: [UUID: Vec3], radius: Float = 150) {
        let sorted = candidatePositions.filter { simd_distance($0.value, focus) <= radius }
            .sorted { simd_distance($0.value, focus) < simd_distance($1.value, focus) }
        var set = Set(sorted.prefix(maxEmbodied).map(\.key))
        for (id, c) in citizens where c.isPlayerControlled { set.insert(id) }
        for id in embodied.subtracting(set) {
            releaseObject(of: id)
            states[id] = .idle
            positions[id] = nil
        }
        for (id, p) in candidatePositions where set.contains(id) && positions[id] == nil { positions[id] = p }
        embodied = set
    }
}
