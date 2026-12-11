// Converts streamed chunk data into gameplay structures: collision prisms and a
// walkable navigation grid. Rendering meshes are built by the app's renderer.
import Foundation
import simd

public enum WorldAssembler {
    /// Adds building prism colliders for a chunk. Returns handles so the chunk can be unloaded.
    public static func addColliders(_ chunk: ChunkData, to world: CollisionWorld) -> [ColliderHandle] {
        chunk.buildings.compactMap { b in
            guard b.footprint.count >= 3, b.height > 0.5 else { return nil }
            return world.add(.prism(footprint: b.footprint, minY: b.minHeight, maxY: b.height))
        }
    }

    /// Builds a navigation grid over a rectangular area. Everything is walkable (sidewalk cost)
    /// except buildings and water; roadway centres are discouraged; footpaths/parks preferred.
    public static func buildNavGrid(chunks: [ChunkData], minXZ: Vec2, maxXZ: Vec2, cellSize: Float = 1) -> NavGrid {
        let g = NavGrid(originX: minXZ.x, originZ: minXZ.y, sizeX: maxXZ.x - minXZ.x, sizeZ: maxXZ.y - minXZ.y,
                        cellSize: cellSize, fill: NavCost.sidewalk.rawValue)
        for c in chunks {
            for a in c.areas where a.kind == .park || a.kind == .plaza || a.kind == .grass {
                g.rasterize(polygon: a.polygon, value: NavCost.plaza.rawValue)
            }
            for r in c.roads where r.roadClass.isDrivable && !r.flags.contains(.tunnel) {
                // Leave ~3 m sidewalk at each side as cheap; carriageway is costly.
                g.rasterize(polyline: r.points, radius: max(1, r.width / 2 - 0.5), value: NavCost.road.rawValue)
            }
            for r in c.roads where r.roadClass == .footway || r.roadClass == .pedestrian || r.roadClass == .path {
                g.rasterize(polyline: r.points, radius: max(0.75, r.width / 2), value: NavCost.sidewalk.rawValue)
            }
        }
        for c in chunks {
            for a in c.areas where a.kind == .water { g.rasterize(polygon: a.polygon, value: NavCost.blocked.rawValue) }
            for b in c.buildings where b.minHeight < 2 { g.rasterize(polygon: b.footprint, value: NavCost.blocked.rawValue) }
        }
        return g
    }

    /// Finds a building footprint suitable to host an interior lot near a point.
    public static func nearestBuilding(to p: Vec2, in chunks: [ChunkData], minArea: Float = 80) -> BuildingFeature? {
        var best: BuildingFeature?
        var bestD = Float.greatestFiniteMagnitude
        for c in chunks {
            for b in c.buildings where abs(Geometry2D.signedArea(b.footprint)) >= minArea {
                let d = simd_distance(Geometry2D.centroid(b.footprint), p)
                if d < bestD { bestD = d; best = b }
            }
        }
        return best
    }

    /// Point on a building's footprint edge closest to `p` pushed outward by `offset` (a doorway).
    public static func entrancePoint(of b: BuildingFeature, near p: Vec2, offset: Float = 1.2) -> Vec2 {
        var best = b.footprint.first ?? p
        var bestD = Float.greatestFiniteMagnitude
        var j = b.footprint.count - 1
        for i in 0..<b.footprint.count {
            let q = Geometry2D.closestPointOnSegment(p, b.footprint[j], b.footprint[i])
            let d = simd_distance(q, p)
            if d < bestD { bestD = d; best = q }
            j = i
        }
        let c = Geometry2D.centroid(b.footprint)
        let dir = simd_length(best - c) > 1e-4 ? simd_normalize(best - c) : Vec2(0, -1)
        return best + dir * offset
    }
}

/// Generates fictional citizens for a neighbourhood.
public enum CitizenFactory {
    static let firstNames = ["Avery", "Jordan", "Maya", "Leo", "Sofia", "Mateo", "Priya", "Daniel", "Chloe", "Isaac",
                             "Amara", "Noah", "Hana", "Lucas", "Zoe", "Omar", "Elena", "Marcus", "Nia", "Theo",
                             "Grace", "Rafael", "Iris", "Kenji", "Lena", "Samuel", "Aisha", "Felix", "Rosa", "Ethan"]
    static let lastNames = ["Rivera", "Chen", "Okafor", "Novak", "Patel", "Brooks", "Kowalski", "Haddad", "Moreau", "Sato",
                            "Delgado", "Mensah", "Larsen", "Kim", "O'Neill", "Silva", "Ibrahim", "Fischer", "Nguyen", "Romano"]
    static let workplaces = ["Midtown Studio", "Broadway Theater Co.", "Corner Café", "City Grocery", "Lexington School",
                             "Fifth Ave Boutique", "Harbor Media", "Union Gym", "Hudson Photo Lab", "Startup Loft"]
    static let hobbies = ["painting", "chess", "running", "cooking", "photography", "guitar", "gaming", "yoga", "reading", "dancing"]

    public static func make(count: Int, seed: UInt64, clock: GameClock) -> (citizens: [Citizen], households: [Household]) {
        var rng = SeededRandom(seed: seed)
        var citizens: [Citizen] = []
        var households: [Household] = []
        var i = 0
        while i < count {
            let last = lastNames[Int(rng.next() % UInt64(lastNames.count))]
            let size = min(count - i, 1 + Int(rng.next() % 3))
            var h = Household(name: "\(last) Household", funds: Int64(rng.range(8_000, 60_000)) * 100)
            for _ in 0..<size {
                let first = firstNames[Int(rng.next() % UInt64(firstNames.count))]
                let age = Double(rng.range(19, 72))
                let birth = clock.date.addingTimeInterval(-age * 365.2425 * 86_400 - Double(rng.range(0, 300)) * 86_400)
                var p = Personality(randomWith: &rng)
                if rng.nextFloat() < 0.3 { p.traits.insert(.outgoing) }
                let pron: Pronouns = [.sheHer, .heHim, .theyThem][Int(rng.next() % 3)]
                var c = Citizen(firstName: first, lastName: last, pronouns: pron, birthDate: birth,
                                appearance: HumanAppearance.random(&rng), personality: p)
                c.householdID = h.id
                c.hobbies = [hobbies[Int(rng.next() % UInt64(hobbies.count))]]
                c.aspiration = Aspiration.allCases[Int(rng.next() % UInt64(Aspiration.allCases.count))]
                if age < 67 && rng.nextFloat() < 0.85 {
                    let track = CareerTrack.allCases[Int(rng.next() % UInt64(CareerTrack.allCases.count))]
                    var job = Employment(track: track, workplaceName: workplaces[Int(rng.next() % UInt64(workplaces.count))])
                    job.level = 1 + Int(rng.next() % 3)
                    c.job = job
                    c.careerInterests = [track]
                    let start = Double(rng.range(7, 11).rounded())
                    c.schedule = [DailyScheduleEntry(startHour: Double(rng.range(22, 24)), endHour: Double(rng.range(6, 8)), activity: .sleep),
                                  DailyScheduleEntry(startHour: start, endHour: start + 8, activity: .work, weekdaysOnly: true),
                                  DailyScheduleEntry(startHour: 18, endHour: 19, activity: rng.nextFloat() < 0.4 ? .exercise : .socialize)]
                }
                c.needs = Needs(all: Double(rng.range(0.45, 0.95)))
                c.addItem("food.groceries", quantity: Int(rng.next() % 4))
                h.memberIDs.append(c.id)
                citizens.append(c)
                i += 1
            }
            households.append(h)
        }
        // Seed some acquaintances between households.
        for _ in 0..<(count * 2) {
            let a = Int(rng.next() % UInt64(citizens.count)), b = Int(rng.next() % UInt64(citizens.count))
            guard a != b else { continue }
            var r = Relationship()
            r.friendship = Double(rng.range(-10, 45)); r.familiarity = Double(rng.range(5, 50))
            citizens[a].relationships[citizens[b].id] = r
            citizens[b].relationships[citizens[a].id] = r
        }
        return (citizens, households)
    }
}
