import XCTest
import simd
@testable import EarthLifeCore

final class LifeSimulationTests: XCTestCase {
    let start = GameClock.custom(year: 2026, month: 3, day: 10, hour: 10)

    func testNeedsDecayAndSleepRestoresEnergy() {
        var n = Needs(all: 1)
        n.decay(hours: 7, personality: Personality(), asleep: false)
        XCTAssertLessThan(n[.hunger], 0.05)
        XCTAssertLessThan(n[.bladder], 0.01)
        n[.energy] = 0.1
        n.decay(hours: 7.5, personality: Personality(), asleep: true)
        XCTAssertGreaterThan(n[.energy], 0.99)
    }

    func testUtilityPrefersUrgentNeed() {
        var c = Citizen(firstName: "T", lastName: "T", birthDate: Date(timeIntervalSince1970: 0))
        c.needs = Needs(all: 0.9)
        c.needs[.bladder] = 0.05
        let toilet = ObjectAdvertisements.list(for: .toilet)[0]
        let tv = ObjectAdvertisements.list(for: .television)[0]
        XCTAssertGreaterThan(UtilityAI.score(toilet, for: c, distance: 5, funds: 0, activity: .freeTime),
                             UtilityAI.score(tv, for: c, distance: 1, funds: 0, activity: .freeTime))
    }

    func testUtilityRespectsFundsAndItems() {
        let c = Citizen(firstName: "T", lastName: "T", birthDate: Date(timeIntervalSince1970: 0))
        let coffee = ObjectAdvertisements.list(for: .cafeCounter)[0]
        XCTAssertEqual(UtilityAI.score(coffee, for: c, distance: 0, funds: 100, activity: .freeTime), -1)
        let snack = ObjectAdvertisements.list(for: .fridge)[0]
        XCTAssertEqual(UtilityAI.score(snack, for: c, distance: 0, funds: 0, activity: .freeTime), -1)
    }

    func makeSim() -> (LifeSimulation, UUID) {
        let sim = LifeSimulation(clock: start, seed: 1)
        var h = Household(name: "Test", funds: 100_000)
        var c = Citizen(firstName: "Ava", lastName: "Test", birthDate: Date(timeIntervalSince1970: 0))
        c.householdID = h.id
        c.needs = Needs(all: 0.9)
        h.memberIDs = [c.id]
        sim.add(h); sim.add(c)
        let lot = LotTemplates.midtownApartment(worldOrigin: .zero)
        sim.setObjects(lot.interactables())
        sim.embodied = [c.id]
        sim.setPosition(c.id, Vec3(3, 0, 2))
        return (sim, c.id)
    }

    func testEmbodiedCitizenWalksToToiletAndUsesIt() {
        let (sim, id) = makeSim()
        var c = sim.citizens[id]!
        c.needs[.bladder] = 0.02
        sim.update(c)
        sim.step(gameSeconds: 1)
        guard case .moving(let target, let then) = sim.states[id]! else { return XCTFail("expected moving, got \(sim.states[id]!)") }
        XCTAssertEqual(then?.advertisement.action, .useToilet)
        sim.setPosition(id, target)            // the embodiment layer walked there
        sim.step(gameSeconds: 1)
        guard case .performing = sim.states[id]! else { return XCTFail("expected performing") }
        for _ in 0..<20 { sim.step(gameSeconds: 60) }
        XCTAssertGreaterThan(sim.citizens[id]!.needs[.bladder], 0.6)
    }

    func testPlayerCommandCookThenEat() {
        let (sim, id) = makeSim()
        var c = sim.citizens[id]!
        c.isPlayerControlled = true
        c.addItem("food.groceries", quantity: 1)
        sim.update(c)
        XCTAssertTrue(sim.command(id, objectID: "apt.midtown.4b/stove", action: .cookMeal))
        guard case .moving(let t, _) = sim.states[id]! else { return XCTFail() }
        sim.setPosition(id, t)
        sim.step(gameSeconds: 1)
        for _ in 0..<60 { sim.step(gameSeconds: 60) }
        XCTAssertTrue(sim.citizens[id]!.inventory.contains { $0.itemID == "food.meal" })
        XCTAssertFalse(sim.citizens[id]!.inventory.contains { $0.itemID == "food.groceries" })
        XCTAssertTrue(sim.command(id, objectID: "apt.midtown.4b/table", action: .eatMeal))
        XCTAssertFalse(sim.command(id, objectID: "apt.midtown.4b/stove", action: .cookMeal)) // no groceries left
    }

    func testSocialInteractionChangesRelationship() {
        let (sim, id) = makeSim()
        var b = Citizen(firstName: "Ben", lastName: "Other", birthDate: Date(timeIntervalSince1970: 0))
        b.personality.extraversion = 0.9
        sim.add(b)
        for _ in 0..<10 { sim.resolveSocial(id, b.id, .chat) }
        let r = sim.citizens[id]!.relationships[b.id]!
        XCTAssertGreaterThan(r.familiarity, 10)
        XCTAssertNotEqual(r.friendship, 0)
        XCTAssertFalse(sim.citizens[id]!.memories.isEmpty)
    }

    func testStatisticalSimulationPaysWages() {
        let sim = LifeSimulation(clock: GameClock.custom(year: 2026, month: 3, day: 10, hour: 0), seed: 2)
        var h = Household(name: "W", funds: 0)
        var c = Citizen(firstName: "W", lastName: "W", birthDate: Date(timeIntervalSince1970: 0))
        c.job = Employment(track: .teacher, workplaceName: "School")
        c.householdID = h.id
        h.memberIDs = [c.id]
        sim.add(h); sim.add(c)
        sim.step(gameSeconds: 24 * 3600)
        XCTAssertGreaterThan(sim.households[h.id]!.account.balanceCents, 0)
        XCTAssertTrue(sim.households[h.id]!.account.ledger.allSatisfy { $0.category == .wage })
    }

    func testCatchUpIsCapped() {
        let (sim, _) = makeSim()
        let hours = sim.catchUp(realSecondsAway: 30 * 86_400, speedWhileAway: .normal)
        XCTAssertEqual(hours, 7 * 24)
    }

    func testMonthlyRentCharged() {
        let sim = LifeSimulation(clock: GameClock.custom(year: 2026, month: 3, day: 31, hour: 20), seed: 3)
        var h = Household(name: "R", funds: 10_000_00)
        h.tenure = .renting(lotID: "apt", monthlyRentCents: 3_000_00)
        sim.add(h)
        sim.tick(realSeconds: 1)             // establishes the current day
        sim.tick(realSeconds: 6 * 60)        // 6 game hours at Normal speed: crosses midnight into April 1st
        XCTAssertEqual(sim.households[h.id]!.account.balanceCents, 7_000_00)
    }

    func testEmbodimentBudget() {
        let sim = LifeSimulation(clock: start)
        sim.maxEmbodied = 3
        var positions: [UUID: Vec3] = [:]
        for i in 0..<10 {
            let c = Citizen(firstName: "N\(i)", lastName: "X", birthDate: Date(timeIntervalSince1970: 0))
            sim.add(c)
            positions[c.id] = Vec3(Float(i) * 10, 0, 0)
        }
        sim.updateEmbodiment(focus: .zero, candidatePositions: positions)
        XCTAssertEqual(sim.embodied.count, 3)
    }

    func testBehaviourTreeSendsWorkerToWork() {
        var c = Citizen(firstName: "J", lastName: "J", birthDate: Date(timeIntervalSince1970: 0))
        c.job = Employment(track: .retail, workplaceName: "Shop")
        c.needs = Needs(all: 0.8)
        let ctx = BTContext(citizen: c, hour: 10, isWeekday: true, atHome: true)
        _ = CitizenBrain.makeTree().tick(ctx)
        XCTAssertEqual(ctx.decision, .goToWork)
        let night = BTContext(citizen: c, hour: 2, isWeekday: true, atHome: false)
        _ = CitizenBrain.makeTree().tick(night)
        XCTAssertEqual(night.decision, .goHome)
    }

    func testCitizenFactory() {
        let (cs, hs) = CitizenFactory.make(count: 15, seed: 9, clock: start)
        XCTAssertEqual(cs.count, 15)
        XCTAssertEqual(hs.flatMap(\.memberIDs).count, 15)
        XCTAssertEqual(Set(cs.map(\.id)).count, 15)
        XCTAssertTrue(cs.allSatisfy { $0.ageStage(at: self.start.date) >= .youngAdult })
    }
}

final class EconomyCalendarTests: XCTestCase {
    func testBankAccount() throws {
        var a = BankAccount(balanceCents: 1000)
        try a.deposit(500, .wage, memo: "w", date: Date())
        XCTAssertThrowsError(try a.withdraw(5000, .rent, memo: "r", date: Date())) { e in
            XCTAssertEqual(e as? EconomyError, .insufficientFunds(neededCents: 5000, availableCents: 1500))
        }
        try a.withdraw(300, .food, memo: "f", date: Date())
        XCTAssertEqual(a.balanceCents, 1200)
        XCTAssertEqual(BankAccount.format(123_456_78), "EC 123,456.78")
        XCTAssertEqual(BankAccount.format(-5), "-EC 0.05")
    }

    func testCareerPromotionAndWage() {
        var j = Employment(track: .actor, workplaceName: "Studio")
        let w1 = j.workShift(hours: 8, mood: 1, skill: 5)
        XCTAssertEqual(w1, 8 * 1800)
        for _ in 0..<20 { _ = j.workShift(hours: 8, mood: 1, skill: 10) }
        XCTAssertTrue(j.evaluatePromotion())
        XCTAssertEqual(j.level, 2)
        XCTAssertGreaterThan(j.fame, 0)
        XCTAssertEqual(CareerTrack.allCases.count, 10)
    }

    func testClockSpeedsAndHolidays() {
        var clock = GameClock.custom(year: 2026, month: 11, day: 26, hour: 9)   // Thanksgiving 2026 (4th Thu)
        let cal = EventCalendar()
        XCTAssertTrue(cal.events(on: clock.components).contains { $0.id == "thanksgiving" })
        clock.speed = .paused
        XCTAssertEqual(clock.tick(realSeconds: 10), 0)
        clock.speed = .normal
        clock.tick(realSeconds: 60)
        XCTAssertEqual(clock.hourOfDay, 10, accuracy: 1e-6)
        let xmasEve = GameClock.custom(year: 2026, month: 12, day: 24, hour: 22, timeZoneID: "America/New_York")
        let active = cal.activeEvents(clock: xmasEve)
        XCTAssertTrue(active.contains { $0.id == "santa" && $0.isFictional })
        var custom = cal
        custom.setEnabled("santa", false)
        XCTAssertFalse(custom.activeEvents(clock: xmasEve).contains { $0.id == "santa" })
        XCTAssertEqual(Season.of(month: 1), .winter)
        XCTAssertEqual(Season.of(month: 1, southernHemisphere: true), .summer)
    }

    func testWeatherIsDeterministicAndSeasonal() {
        let jan = GameClock.custom(year: 2026, month: 1, day: 15, hour: 6)
        XCTAssertEqual(WeatherModel.weather(for: jan), WeatherModel.weather(for: jan))
        let jul = GameClock.custom(year: 2026, month: 7, day: 15, hour: 15)
        XCTAssertGreaterThan(WeatherModel.weather(for: jul).temperatureC, WeatherModel.weather(for: jan).temperatureC)
        XCTAssertNotEqual(WeatherModel.weather(for: jul).precipitation, .snow)
    }

    func testJourneyPlanner() {
        let ts = GeoCoordinate(latitude: 40.7580, longitude: -73.9855)
        let jfk = GeoCoordinate(latitude: 40.6413, longitude: -73.7781)
        let opts = JourneyPlanner.options(from: ts, to: jfk, funds: 1_000_00)
        XCTAssertFalse(opts.contains { $0.mode == .aircraft })     // too short for a flight
        XCTAssertFalse(opts.contains { $0.mode == .walk })         // > 15 km
        XCTAssertTrue(opts.contains { $0.mode == .subway })
        let london = GeoCoordinate(latitude: 51.47, longitude: -0.4543)
        XCTAssertTrue(JourneyPlanner.options(from: jfk, to: london, funds: 10_000_00).contains { $0.mode == .aircraft })
        let walk = JourneyPlanner.options(from: ts, to: GeoCoordinate(latitude: 40.7527, longitude: -73.9772), funds: 0)
            .first { $0.mode == .walk }!
        var s = TravelSettings(); s.style = .realistic; s.realisticTimeScale = 0.5
        XCTAssertEqual(JourneyPlanner.gameTimeToAdvance(walk, settings: s), walk.durationSeconds * 0.5, accuracy: 1e-6)
    }

    func testPerformanceGovernor() {
        let g = PerformanceGovernor(settings: .preset(.high))
        for _ in 0..<200 { g.record(frameMs: 25) }
        XCTAssertLessThan(g.settings.renderScale, 0.85)
        g.apply(thermal: .critical, lowPowerMode: false)
        XCTAssertFalse(g.settings.shadowsEnabled)
        XCTAssertLessThanOrEqual(g.settings.maxActiveNPCs, 6)
        XCTAssertFalse(g.reductions.isEmpty)
        XCTAssertEqual(GraphicsPreset.allCases.count, 4)
    }
}

final class CharacterWardrobeFamilyTests: XCTestCase {
    func testFaceFitRecoversMeasurements() {
        var truth: [FaceMorph: Float] = [:]
        truth[.jawWidth] = 0.6; truth[.noseWidth] = -0.5; truth[.mouthWidth] = 0.4; truth[.eyeSpacing] = -0.3
        let m = FaceMeasurements(values: FaceMorphModel.predict(truth).filter { $0.key != .noseProjection })
        let fit = FaceFitter.fit(m, photoCount: 1)
        XCTAssertLessThan(fit.residualRMS, 0.01)
        XCTAssertEqual(fit.weights[.noseWidth] ?? 0, -0.5, accuracy: 0.1)
        XCTAssertEqual(fit.weights[.mouthWidth] ?? 0, 0.4, accuracy: 0.1)
        XCTAssertTrue(fit.isApproximation)
        XCTAssertTrue(fit.note.contains("Approximation"))
    }

    func testFaceFitClampsOutliers() {
        var m = FaceMeasurements()
        m.values[.noseWidth] = 5
        let fit = FaceFitter.fit(m)
        XCTAssertEqual(fit.weights[.noseWidth], 1)
    }

    func testLinearSolve() {
        let x = LinearAlgebra.solve([[2, 1], [1, 3]], [3, 5])!
        XCTAssertEqual(x[0], 0.8, accuracy: 1e-9)
        XCTAssertEqual(x[1], 1.4, accuracy: 1e-9)
        XCTAssertNil(LinearAlgebra.solve([[1, 2], [2, 4]], [1, 2]))
    }

    func testWardrobeCatalogMeetsTargets() {
        let c = WardrobeCatalog.self
        XCTAssertEqual(c.tops.count, 25)
        XCTAssertEqual(c.bottoms.count, 20)
        XCTAssertEqual(c.footwear.count, 15)
        XCTAssertEqual(c.outerwear.count, 10)
        XCTAssertEqual(c.formal.count, 10)
        XCTAssertEqual(c.sleepwear.count, 10)
        XCTAssertEqual(c.swimwear.count, 10)
        XCTAssertEqual(c.accessories.count, 10)
        XCTAssertEqual(c.hairstyles.count, 20)
        XCTAssertEqual(Set(c.builtin.map(\.id)).count, c.builtin.count, "duplicate item IDs")
        for cat in ClothingCategory.allCases { XCTAssertFalse(c.items(category: cat).isEmpty, "\(cat) empty") }
    }

    func testOutfitLayering() {
        var o = Outfit()
        o.equip(WardrobeCatalog.item("top.tee.crew")!)
        o.equip(WardrobeCatalog.item("bottom.chino")!)
        o.equip(WardrobeCatalog.item("formal.gown.evening")!)
        XCTAssertNil(o.pieces[.top]); XCTAssertNil(o.pieces[.bottom])
        o.equip(WardrobeCatalog.item("top.tee.crew")!, color: RGB(1, 0, 0))
        XCTAssertNil(o.pieces[.fullBody])
        XCTAssertEqual(o.pieces[.top]?.color, RGB(1, 0, 0))
        XCTAssertTrue(OutfitSet.defaultSet.ownedItemIDs.contains("formal.suit.classic"))
    }

    func testWardrobePackImport() throws {
        var item = WardrobeCatalog.item("top.tee.crew")!
        item.id = "pack.test.tee"; item.name = "Imported Tee"
        let pack = WardrobePack(packID: "test", name: "Test", license: "CC0-1.0", items: [item])
        XCTAssertEqual(try WardrobeCatalog.importPack(JSONEncoder().encode(pack)), 1)
        XCTAssertEqual(WardrobeCatalog.item("pack.test.tee")?.sourcePack, "test")
    }

    func testGeneticsBlend() {
        var r = SeededRandom(seed: 1)
        let a = HumanAppearance.random(&r), b = HumanAppearance.random(&r)
        let c = Genetics.child(of: a, and: b, seed: 5)
        XCTAssertEqual(c, Genetics.child(of: a, and: b, seed: 5))
        XCTAssertTrue((min(a.heightMeters, b.heightMeters) - 0.07)...(max(a.heightMeters, b.heightMeters) + 0.07) ~= c.heightMeters)
        XCTAssertTrue(c.reconstructionNote?.contains("not DNA") ?? false)
    }

    func testFamilyTreeQueries() {
        var t = FamilyTree()
        let names = ["gp1", "gp2", "p1", "p2", "aunt", "me", "sib", "cousin", "kid"]
        var id: [String: UUID] = [:]
        for n in names { let p = FamilyPerson(name: n); id[n] = p.id; t.add(p) }
        t.addParent(id["gp1"]!, of: id["p1"]!); t.addParent(id["gp2"]!, of: id["p1"]!)
        t.addParent(id["gp1"]!, of: id["aunt"]!)
        t.addParent(id["p1"]!, of: id["me"]!); t.addParent(id["p2"]!, of: id["me"]!)
        t.addParent(id["p1"]!, of: id["sib"]!)
        t.addParent(id["aunt"]!, of: id["cousin"]!)
        t.addParent(id["me"]!, of: id["kid"]!, kind: .adoptive)
        t.addPartnership(id["p1"]!, id["p2"]!, married: true)
        t.addParent(id["kid"]!, of: id["gp1"]!)  // would create a cycle: ignored
        XCTAssertEqual(Set(t.siblings(of: id["me"]!)), [id["sib"]!])
        XCTAssertEqual(Set(t.grandparents(of: id["me"]!)), [id["gp1"]!, id["gp2"]!])
        XCTAssertEqual(t.cousins(of: id["me"]!), [id["cousin"]!])
        XCTAssertEqual(t.relationshipLabel(of: id["me"]!, to: id["kid"]!), "Adoptive parent")
        XCTAssertEqual(t.relationshipLabel(of: id["p2"]!, to: id["p1"]!), "Spouse")
        XCTAssertFalse(t.isAncestor(id["kid"]!, of: id["gp1"]!))
        XCTAssertEqual(t.generation(2, from: id["me"]!).count, 2)
    }

    func testGEDCOMImport() {
        let ged = """
        0 HEAD
        0 @I1@ INDI
        1 NAME John /Example/
        1 BIRT
        2 DATE 12 MAR 1950
        0 @I2@ INDI
        1 NAME Mary /Example/
        0 @I3@ INDI
        1 NAME Kid /Example/
        1 BIRT
        2 DATE 1980
        0 @F1@ FAM
        1 HUSB @I1@
        1 WIFE @I2@
        1 MARR
        1 CHIL @I3@
        0 TRLR
        """
        let r = GEDCOMImporter.parse(ged)
        XCTAssertEqual(r.tree.people.count, 3)
        let kid = r.idMap["@I3@"]!
        XCTAssertEqual(r.tree.parents(of: kid).count, 2)
        XCTAssertEqual(r.tree.people[r.idMap["@I1@"]!]?.birthYear, 1950)
        XCTAssertEqual(r.tree.people[r.idMap["@I1@"]!]?.name, "John Example")
        XCTAssertEqual(r.tree.relationshipLabel(of: r.idMap["@I2@"]!, to: r.idMap["@I1@"]!), "Spouse")
        XCTAssertTrue(r.warnings.isEmpty)
    }
}

final class BuildAndSaveTests: XCTestCase {
    func testApartmentTemplateIsValidAndComplete() {
        let lot = LotTemplates.midtownApartment(worldOrigin: .zero)
        for f in lot.furniture {
            if case .failure(let e) = lot.canPlace(f) { XCTFail("\(f.id) invalid: \(e)") }
        }
        let kinds = Set(lot.interactables().map(\.kind))
        for k: ObjectKind in [.bed, .sofa, .fridge, .stove, .diningTable, .shower, .toilet, .television, .wardrobe, .computer] {
            XCTAssertTrue(kinds.contains(k), "apartment missing \(k)")
        }
    }

    func testBuildModeOperations() throws {
        var lot = LotTemplates.midtownApartment(worldOrigin: .zero)
        XCTAssertThrowsError(try lot.place(PlacedFurniture(id: "x", definitionID: "deco.plant", position: Vec3(2.6, 0, 3.9))))
        XCTAssertThrowsError(try lot.place(PlacedFurniture(id: "y", definitionID: "deco.plant", position: Vec3(50, 0, 50))))
        try lot.place(PlacedFurniture(id: "z", definitionID: "deco.plant", position: Vec3(9.5, 0, 2.5)))
        try lot.rotate("z")
        try lot.move("z", to: Vec3(9.5, 0, 3.5))
        XCTAssertNotNil(lot.remove("z"))
        lot.setWallColor(room: "living", RGB(1, 0, 0))
        lot.setFloor(room: "kitchen", .marble)
        XCTAssertEqual(lot.rooms.first { $0.id == "living" }?.wallColor, RGB(1, 0, 0))
        XCTAssertEqual(lot.room(at: Vec3(8, 0, 2))?.floor, .marble)
    }

    func tempStore() throws -> SaveStore {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ele-saves-\(UUID().uuidString)")
        return try SaveStore(root: dir)
    }

    func makeSave(_ store: SaveStore) throws -> EarthSave {
        let tpl = EarthMasterTemplate(packs: [.init(regionID: "r", fileName: "r.elrp", contentHash: 1, isProcedural: false)])
        var s = EarthSave(name: "Earth 1", template: tpl, clock: GameClock.custom(year: 2026, month: 1, day: 1))
        let (cs, hs) = CitizenFactory.make(count: 4, seed: 1, clock: s.delta.clock)
        s.delta.citizens = cs; s.delta.households = hs; s.delta.activeHouseholdID = hs[0].id
        try store.write(s)
        return s
    }

    func testSaveLoadCloneIndependence() throws {
        let store = try tempStore()
        let s = try makeSave(store)
        let clone = try store.clone(s.id, name: "Alt Timeline")
        var c = try store.load(clone.id).save
        c.delta.citizens[0].firstName = "Changed"
        try store.write(c)
        XCTAssertNotEqual(try store.load(s.id).save.delta.citizens[0].firstName, "Changed")
        XCTAssertEqual(try store.load(clone.id).save.clonedFrom, s.id)
        XCTAssertEqual(store.list().count, 2)
        let reset = try store.reset(clone.id, clock: GameClock.custom(year: 2030, month: 1, day: 1))
        XCTAssertTrue(reset.delta.citizens.isEmpty)
        try store.delete(clone.id)
        XCTAssertEqual(store.list().count, 1)
    }

    func testCorruptSaveRecoversFromBackup() throws {
        let store = try tempStore()
        var s = try makeSave(store)
        s.name = "Second write"
        try store.write(s)   // first write becomes the backup
        let primary = store.root.appendingPathComponent(s.id.uuidString).appendingPathComponent("save.json")
        try Data("{corrupt".utf8).write(to: primary)
        let (loaded, recovered) = try store.load(s.id)
        XCTAssertTrue(recovered)
        XCTAssertEqual(loaded.name, "Earth 1")
    }

    func testHouseholdExportImportRemapsIDs() throws {
        let store = try tempStore()
        var s = try makeSave(store)
        let hh = s.delta.households[0]
        let before = s.delta.households.count
        let data = try store.exportHousehold(hh.id, from: s)
        let imported = try store.importHousehold(data, into: &s)
        XCTAssertNotEqual(imported.id, hh.id)
        XCTAssertEqual(imported.memberIDs.count, hh.memberIDs.count)
        XCTAssertTrue(Set(imported.memberIDs).isDisjoint(with: Set(hh.memberIDs)))
        XCTAssertEqual(s.delta.households.count, before + 1)
    }
}
