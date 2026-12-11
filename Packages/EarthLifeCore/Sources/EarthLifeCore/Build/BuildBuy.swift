// Households & real estate — interactive Build and Buy mode data model.
// Interiors are procedurally generated or handcrafted; they are NOT claimed to match
// real private residences.
import Foundation
import simd

public struct FurnitureDefinition: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var kind: ObjectKind
    public var size: Vec3              // width (x), height (y), depth (z) in metres
    public var priceCents: Int64
    public var color: RGB
    public var material: String        // "wood", "fabric", "metal", "ceramic", "glass", "plastic"
    /// Interaction point offset in local space (feet position for the character).
    public var useOffset: Vec3
}

public enum FurnitureCatalog {
    static func f(_ id: String, _ name: String, _ kind: ObjectKind, _ w: Float, _ h: Float, _ d: Float, _ price: Int64,
                  _ color: RGB, _ material: String, use: Vec3? = nil) -> FurnitureDefinition {
        FurnitureDefinition(id: id, name: name, kind: kind, size: Vec3(w, h, d), priceCents: price, color: color,
                            material: material, useOffset: use ?? Vec3(0, 0, d / 2 + 0.45))
    }

    public static let all: [FurnitureDefinition] = [
        f("bed.double", "Double Bed", .bed, 1.6, 0.55, 2.1, 899_00, RGB.fromSRGB(0.85, 0.85, 0.82), "fabric", use: Vec3(1.1, 0, 0)),
        f("bed.single", "Single Bed", .bed, 1.0, 0.5, 2.0, 499_00, RGB.fromSRGB(0.6, 0.7, 0.8), "fabric", use: Vec3(0.8, 0, 0)),
        f("sofa.3seat", "Three-Seat Sofa", .sofa, 2.1, 0.85, 0.9, 1_199_00, RGB.fromSRGB(0.35, 0.38, 0.42), "fabric"),
        f("chair.dining", "Dining Chair", .chair, 0.45, 0.9, 0.5, 89_00, RGB.fromSRGB(0.45, 0.3, 0.18), "wood"),
        f("chair.armchair", "Armchair", .chair, 0.85, 0.9, 0.85, 549_00, RGB.fromSRGB(0.6, 0.45, 0.3), "fabric"),
        f("table.dining", "Dining Table", .diningTable, 1.6, 0.75, 0.9, 399_00, RGB.fromSRGB(0.5, 0.33, 0.2), "wood"),
        f("kitchen.fridge", "Refrigerator", .fridge, 0.75, 1.8, 0.7, 1_299_00, RGB.fromSRGB(0.85, 0.86, 0.87), "metal"),
        f("kitchen.stove", "Stove & Oven", .stove, 0.76, 0.92, 0.65, 899_00, RGB.fromSRGB(0.2, 0.2, 0.21), "metal"),
        f("kitchen.counter", "Kitchen Counter", .counter, 1.2, 0.92, 0.65, 459_00, RGB.fromSRGB(0.9, 0.9, 0.88), "ceramic"),
        f("kitchen.sink", "Kitchen Sink", .sink, 0.9, 0.92, 0.65, 329_00, RGB.fromSRGB(0.9, 0.9, 0.9), "metal"),
        f("bath.shower", "Shower Stall", .shower, 0.9, 2.1, 0.9, 799_00, RGB.fromSRGB(0.92, 0.94, 0.95), "glass"),
        f("bath.tub", "Bathtub", .bathtub, 1.7, 0.6, 0.8, 999_00, RGB.fromSRGB(0.96, 0.96, 0.96), "ceramic"),
        f("bath.toilet", "Toilet", .toilet, 0.4, 0.8, 0.7, 249_00, RGB.fromSRGB(0.97, 0.97, 0.97), "ceramic"),
        f("bath.sink", "Bathroom Sink", .sink, 0.6, 0.85, 0.45, 199_00, RGB.fromSRGB(0.97, 0.97, 0.97), "ceramic"),
        f("elec.tv", "Television", .television, 1.4, 1.3, 0.45, 799_00, RGB.fromSRGB(0.05, 0.05, 0.06), "plastic", use: Vec3(0, 0, 2.6)),
        f("elec.computer", "Computer Desk", .computer, 1.2, 0.75, 0.6, 1_099_00, RGB.fromSRGB(0.3, 0.3, 0.32), "wood"),
        f("storage.wardrobe", "Wardrobe", .wardrobe, 1.2, 2.0, 0.6, 699_00, RGB.fromSRGB(0.55, 0.4, 0.26), "wood"),
        f("storage.bookshelf", "Bookshelf", .bookshelf, 0.9, 1.9, 0.35, 249_00, RGB.fromSRGB(0.4, 0.27, 0.16), "wood"),
        f("deco.mirror", "Standing Mirror", .mirror, 0.6, 1.7, 0.1, 159_00, RGB.fromSRGB(0.8, 0.82, 0.85), "glass"),
        f("deco.lamp", "Floor Lamp", .lamp, 0.35, 1.6, 0.35, 129_00, RGB.fromSRGB(0.95, 0.9, 0.75), "metal"),
        f("deco.plant", "Potted Plant", .plant, 0.5, 1.2, 0.5, 69_00, RGB.fromSRGB(0.2, 0.45, 0.2), "ceramic"),
        f("deco.rug", "Area Rug", .rug, 2.0, 0.01, 1.4, 189_00, RGB.fromSRGB(0.6, 0.25, 0.2), "fabric"),
        f("bed.nightstand", "Nightstand", .nightstand, 0.5, 0.55, 0.4, 119_00, RGB.fromSRGB(0.5, 0.35, 0.22), "wood"),
        f("fit.treadmill", "Treadmill", .treadmill, 0.8, 1.4, 1.8, 1_499_00, RGB.fromSRGB(0.15, 0.15, 0.16), "metal", use: Vec3(0, 0.15, 0)),
        // Commercial fixtures (shops/café lots)
        f("shop.register", "Checkout Counter", .shopRegister, 1.6, 1.0, 0.7, 0, RGB.fromSRGB(0.3, 0.3, 0.32), "wood"),
        f("shop.rack", "Clothing Rack", .clothingRack, 1.5, 1.6, 0.5, 0, RGB.fromSRGB(0.7, 0.7, 0.72), "metal"),
        f("shop.shelf", "Grocery Shelf", .groceryShelf, 2.0, 1.8, 0.6, 0, RGB.fromSRGB(0.85, 0.85, 0.85), "metal"),
        f("cafe.counter", "Café Counter", .cafeCounter, 2.4, 1.05, 0.7, 0, RGB.fromSRGB(0.35, 0.22, 0.14), "wood"),
        f("cafe.table", "Café Table & Chairs", .cafeTable, 0.8, 0.75, 0.8, 0, RGB.fromSRGB(0.15, 0.15, 0.15), "metal"),
        f("park.bench", "Park Bench", .parkBench, 1.8, 0.85, 0.6, 0, RGB.fromSRGB(0.35, 0.25, 0.15), "wood"),
    ]

    private static let index = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })
    public static func definition(_ id: String) -> FurnitureDefinition? { index[id] }
    public static var buyable: [FurnitureDefinition] { all.filter { $0.priceCents > 0 } }
}

public struct PlacedFurniture: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var definitionID: String
    public var position: Vec3          // lot-local, floor centre of the object
    public var rotationQuarterTurns: Int
    public var colorOverride: RGB?

    public init(id: String, definitionID: String, position: Vec3, rotationQuarterTurns: Int = 0, colorOverride: RGB? = nil) {
        self.id = id; self.definitionID = definitionID; self.position = position
        self.rotationQuarterTurns = rotationQuarterTurns; self.colorOverride = colorOverride
    }

    public var yaw: Float { Float(rotationQuarterTurns % 4) * .pi / 2 }

    public func footprint(_ def: FurnitureDefinition) -> (min: Vec2, max: Vec2) {
        let swapXZ = rotationQuarterTurns % 2 == 1
        let hx = (swapXZ ? def.size.z : def.size.x) / 2, hz = (swapXZ ? def.size.x : def.size.z) / 2
        return (Vec2(position.x - hx, position.z - hz), Vec2(position.x + hx, position.z + hz))
    }

    public func useWorldPoint(_ def: FurnitureDefinition, lotOrigin: Vec3) -> Vec3 {
        let r = Mat4(rotationY: yaw)
        return lotOrigin + position + r.transformDirection(def.useOffset)
    }
}

public enum FloorMaterial: String, Codable, CaseIterable, Sendable {
    case oakPlank, walnutPlank, whiteTile, marble, concrete, carpetGrey, carpetBeige, herringbone
    public var displayName: String {
        switch self {
        case .oakPlank: return "Oak Plank"
        case .walnutPlank: return "Walnut Plank"
        case .whiteTile: return "White Tile"
        case .marble: return "Marble"
        case .concrete: return "Polished Concrete"
        case .carpetGrey: return "Grey Carpet"
        case .carpetBeige: return "Beige Carpet"
        case .herringbone: return "Herringbone Parquet"
        }
    }
    public var baseColor: RGB {
        switch self {
        case .oakPlank: return .fromSRGB(0.62, 0.45, 0.28)
        case .walnutPlank: return .fromSRGB(0.33, 0.21, 0.13)
        case .whiteTile: return .fromSRGB(0.9, 0.9, 0.88)
        case .marble: return .fromSRGB(0.88, 0.87, 0.85)
        case .concrete: return .fromSRGB(0.55, 0.55, 0.54)
        case .carpetGrey: return .fromSRGB(0.45, 0.46, 0.48)
        case .carpetBeige: return .fromSRGB(0.75, 0.68, 0.56)
        case .herringbone: return .fromSRGB(0.55, 0.38, 0.22)
        }
    }
    public var roughness: Float {
        switch self {
        case .marble, .whiteTile: return 0.25
        case .concrete: return 0.5
        case .carpetGrey, .carpetBeige: return 0.95
        default: return 0.55
        }
    }
}

public struct Room: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var minXZ: Vec2
    public var maxXZ: Vec2
    public var wallColor: RGB
    public var floor: FloorMaterial
    public var lightColor: RGB = RGB(1.0, 0.86, 0.7)
    public var lightIntensity: Float = 1.0
}

public struct Wall: Codable, Equatable, Sendable {
    public var a: Vec2
    public var b: Vec2
    public var height: Float = 2.8
    public var thickness: Float = 0.12
    /// Door openings along the wall: (centre distance from a, width).
    public var doors: [Vec2] = []
}

public enum BuildError: Error, Equatable {
    case unknownFurniture, outOfBounds, overlaps(String), insufficientFunds, notFound
}

/// An interior lot (apartment, shop) in lot-local coordinates, placed in the world at `worldOrigin`.
public struct InteriorLot: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var address: String
    public var worldOrigin: Vec3
    public var size: Vec2
    public var rooms: [Room]
    public var walls: [Wall]
    public var furniture: [PlacedFurniture]
    public var entrance: Vec3          // lot-local
    public var isResidential: Bool
    public var monthlyRentCents: Int64
    public var purchasePriceCents: Int64
    public var isHandcrafted: Bool

    public func definitionFor(_ p: PlacedFurniture) -> FurnitureDefinition? { FurnitureCatalog.definition(p.definitionID) }

    public func canPlace(_ p: PlacedFurniture, ignoring: String? = nil) -> Result<Void, BuildError> {
        guard let def = FurnitureCatalog.definition(p.definitionID) else { return .failure(.unknownFurniture) }
        let fp = p.footprint(def)
        if fp.min.x < 0 || fp.min.y < 0 || fp.max.x > size.x || fp.max.y > size.y { return .failure(.outOfBounds) }
        if def.kind == .rug { return .success(()) }
        for other in furniture where other.id != p.id && other.id != ignoring {
            guard let od = FurnitureCatalog.definition(other.definitionID), od.kind != .rug else { continue }
            let o = other.footprint(od)
            let eps: Float = 0.01
            if fp.min.x < o.max.x - eps && fp.max.x > o.min.x + eps && fp.min.y < o.max.y - eps && fp.max.y > o.min.y + eps {
                return .failure(.overlaps(other.id))
            }
        }
        return .success(())
    }

    public mutating func place(_ p: PlacedFurniture) throws {
        if case .failure(let e) = canPlace(p) { throw e }
        furniture.removeAll { $0.id == p.id }
        furniture.append(p)
    }

    public mutating func move(_ id: String, to position: Vec3) throws {
        guard let i = furniture.firstIndex(where: { $0.id == id }) else { throw BuildError.notFound }
        var p = furniture[i]
        p.position = position
        if case .failure(let e) = canPlace(p, ignoring: id) { throw e }
        furniture[i] = p
    }

    public mutating func rotate(_ id: String) throws {
        guard let i = furniture.firstIndex(where: { $0.id == id }) else { throw BuildError.notFound }
        var p = furniture[i]
        p.rotationQuarterTurns = (p.rotationQuarterTurns + 1) % 4
        if case .failure(let e) = canPlace(p, ignoring: id) { throw e }
        furniture[i] = p
    }

    @discardableResult
    public mutating func remove(_ id: String) -> PlacedFurniture? {
        guard let i = furniture.firstIndex(where: { $0.id == id }) else { return nil }
        return furniture.remove(at: i)
    }

    public mutating func setWallColor(room: String, _ c: RGB) {
        if let i = rooms.firstIndex(where: { $0.id == room }) { rooms[i].wallColor = c }
    }

    public mutating func setFloor(room: String, _ m: FloorMaterial) {
        if let i = rooms.firstIndex(where: { $0.id == room }) { rooms[i].floor = m }
    }

    public func room(at p: Vec3) -> Room? {
        rooms.first { p.x >= $0.minXZ.x && p.x <= $0.maxXZ.x && p.z >= $0.minXZ.y && p.z <= $0.maxXZ.y }
    }

    /// Interactable objects for the life simulation (world-space use points).
    public func interactables() -> [InteractableObject] {
        furniture.compactMap { p in
            guard let d = definitionFor(p), !d.kind.advertisementsEmpty else { return nil }
            return InteractableObject(id: "\(id)/\(p.id)", kind: d.kind, lotID: id,
                                      position: p.useWorldPoint(d, lotOrigin: worldOrigin), yaw: p.yaw, catalogID: d.id)
        }
    }

    /// Resale value: 60% of furniture price.
    public var furnitureValueCents: Int64 {
        furniture.reduce(0) { $0 + (FurnitureCatalog.definition($1.definitionID)?.priceCents ?? 0) }
    }
}

extension ObjectKind {
    var advertisementsEmpty: Bool { ObjectAdvertisements.list(for: self).isEmpty }
}

/// Handcrafted V0.1.0 lots. The apartment is a fictional one-bedroom layout.
public enum LotTemplates {
    public static func midtownApartment(id: String = "apt.midtown.4b", worldOrigin: Vec3) -> InteriorLot {
        let w = RGB.fromSRGB(0.92, 0.9, 0.86)
        let rooms = [
            Room(id: "living", name: "Living Room", minXZ: Vec2(0, 0), maxXZ: Vec2(6, 5), wallColor: w, floor: .oakPlank),
            Room(id: "kitchen", name: "Kitchen", minXZ: Vec2(6, 0), maxXZ: Vec2(10, 5), wallColor: RGB.fromSRGB(0.85, 0.88, 0.86), floor: .whiteTile),
            Room(id: "bedroom", name: "Bedroom", minXZ: Vec2(0, 5), maxXZ: Vec2(6, 9.5), wallColor: RGB.fromSRGB(0.78, 0.82, 0.88), floor: .carpetBeige),
            Room(id: "bath", name: "Bathroom", minXZ: Vec2(6, 5), maxXZ: Vec2(10, 9.5), wallColor: RGB.fromSRGB(0.95, 0.95, 0.95), floor: .marble),
        ]
        let walls = [
            Wall(a: Vec2(0, 0), b: Vec2(10, 0), doors: [Vec2(3, 1.0)]),       // front wall with entrance
            Wall(a: Vec2(10, 0), b: Vec2(10, 9.5)),
            Wall(a: Vec2(10, 9.5), b: Vec2(0, 9.5)),
            Wall(a: Vec2(0, 9.5), b: Vec2(0, 0)),
            Wall(a: Vec2(0, 5), b: Vec2(6, 5), doors: [Vec2(4.8, 0.9)]),       // living | bedroom
            Wall(a: Vec2(6, 5), b: Vec2(10, 5), doors: [Vec2(1.0, 0.8)]),      // kitchen | bath
            Wall(a: Vec2(6, 0), b: Vec2(6, 5), doors: [Vec2(2.5, 1.4)]),       // living | kitchen (wide opening)
        ]
        func p(_ id: String, _ def: String, _ x: Float, _ z: Float, _ rot: Int = 0) -> PlacedFurniture {
            PlacedFurniture(id: id, definitionID: def, position: Vec3(x, 0, z), rotationQuarterTurns: rot, colorOverride: nil)
        }
        let furniture = [
            // Living room
            p("sofa", "sofa.3seat", 2.6, 3.9, 2), p("tv", "elec.tv", 2.6, 0.5), p("rug", "deco.rug", 2.6, 2.4),
            p("armchair", "chair.armchair", 5.0, 2.6, 3), p("lamp", "deco.lamp", 0.5, 4.4), p("plant", "deco.plant", 5.4, 0.5),
            p("books", "storage.bookshelf", 0.3, 2.3, 1), p("desk", "elec.computer", 4.8, 4.4, 2),
            // Kitchen
            p("fridge", "kitchen.fridge", 9.5, 0.45), p("stove", "kitchen.stove", 8.6, 0.4), p("counter", "kitchen.counter", 7.55, 0.4),
            p("ksink", "kitchen.sink", 6.48, 0.4), p("table", "table.dining", 8.0, 3.0), p("chair1", "chair.dining", 7.6, 3.75, 2),
            p("chair2", "chair.dining", 8.4, 3.75, 2), p("chair3", "chair.dining", 8.0, 2.25),
            // Bedroom
            p("bed", "bed.double", 1.2, 7.5, 1), p("night", "bed.nightstand", 0.3, 5.9), p("wardrobe", "storage.wardrobe", 4.0, 9.15, 2),
            p("mirror", "deco.mirror", 5.85, 7.0, 3), p("treadmill", "fit.treadmill", 5.2, 6.6),
            // Bathroom
            p("shower", "bath.shower", 9.5, 9.0), p("toilet", "bath.toilet", 7.0, 9.1, 2), p("bsink", "bath.sink", 8.2, 9.25, 2),
        ]
        return InteriorLot(id: id, name: "Apartment 4B", address: "Fictional unit, Midtown Manhattan", worldOrigin: worldOrigin,
                           size: Vec2(10, 9.5), rooms: rooms, walls: walls, furniture: furniture, entrance: Vec3(3, 0, -0.6),
                           isResidential: true, monthlyRentCents: PriceList.apartmentMonthlyRentCents,
                           purchasePriceCents: PriceList.apartmentPurchaseCents, isHandcrafted: true)
    }

    public static func shop(id: String, name: String, kind: POIKind, worldOrigin: Vec3) -> InteriorLot {
        let rooms = [Room(id: "floor", name: name, minXZ: Vec2(0, 0), maxXZ: Vec2(12, 10),
                          wallColor: RGB.fromSRGB(0.95, 0.94, 0.9), floor: kind == .cafe ? .herringbone : .concrete,
                          lightColor: RGB(1, 0.95, 0.88), lightIntensity: 1.4)]
        let walls = [Wall(a: Vec2(0, 0), b: Vec2(12, 0), height: 3.5, doors: [Vec2(6, 2)]),
                     Wall(a: Vec2(12, 0), b: Vec2(12, 10), height: 3.5),
                     Wall(a: Vec2(12, 10), b: Vec2(0, 10), height: 3.5),
                     Wall(a: Vec2(0, 10), b: Vec2(0, 0), height: 3.5)]
        var furn: [PlacedFurniture] = []
        func add(_ id: String, _ def: String, _ x: Float, _ z: Float, _ r: Int = 0) {
            furn.append(PlacedFurniture(id: id, definitionID: def, position: Vec3(x, 0, z), rotationQuarterTurns: r, colorOverride: nil))
        }
        switch kind {
        case .clothingStore:
            add("register", "shop.register", 10, 8.5, 2)
            for i in 0..<4 { add("rack\(i)", "shop.rack", 2.5 + Float(i) * 2.2, 4.5) }
            add("mirror", "deco.mirror", 0.3, 8, 1)
        case .groceryStore:
            add("register", "shop.register", 10, 2, 2)
            for i in 0..<3 { add("shelf\(i)", "shop.shelf", 3 + Float(i) * 2.5, 6.5, 1) }
        case .cafe:
            add("counter", "cafe.counter", 6, 8.8, 2)
            for i in 0..<3 { add("table\(i)", "cafe.table", 2.5 + Float(i) * 3.5, 4) }
        default: break
        }
        return InteriorLot(id: id, name: name, address: "Fictional storefront", worldOrigin: worldOrigin, size: Vec2(12, 10),
                           rooms: rooms, walls: walls, furniture: furn, entrance: Vec3(6, 0, -0.6), isResidential: false,
                           monthlyRentCents: 0, purchasePriceCents: 0, isHandcrafted: true)
    }
}
