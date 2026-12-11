// Expandable wardrobe system.
//
// Every catalogue item is a *parametric garment*: the app's ClothingMeshGenerator builds a
// real skinned 3D shell around the character body from these parameters, so each entry is
// wearable in game. Items differ in shape (coverage, sleeves, neckline, flare), material and
// pattern. Additional items can be imported as JSON asset packs (`WardrobePack`).
import Foundation
import simd

public enum GarmentSlot: String, Codable, CaseIterable, Sendable {
    case top, bottom, fullBody, outerwear, footwear, accessory, hair

    /// Render/layer order from skin outward.
    public var layer: Int {
        switch self {
        case .bottom: return 1
        case .top: return 2
        case .fullBody: return 2
        case .footwear: return 1
        case .outerwear: return 3
        case .accessory: return 4
        case .hair: return 5
        }
    }
}

public enum ClothingCategory: String, Codable, CaseIterable, Sendable {
    case everyday, formal, athletic, sleepwear, party, swimwear, summer, winter, careerUniform, holidayCostume

    public var displayName: String {
        switch self {
        case .careerUniform: return "Career Uniforms"
        case .holidayCostume: return "Holiday Costumes"
        default: return rawValue.prefix(1).uppercased() + rawValue.dropFirst()
        }
    }
}

public enum FabricMaterial: String, Codable, CaseIterable, Sendable {
    case cotton, denim, wool, silk, leather, synthetic, knit, linen, satin, rubber

    public var roughness: Float {
        switch self {
        case .silk, .satin: return 0.35
        case .leather: return 0.45
        case .rubber: return 0.6
        case .synthetic: return 0.55
        case .denim: return 0.8
        case .wool, .knit: return 0.9
        case .cotton, .linen: return 0.85
        }
    }
    public var sheen: Float {
        switch self {
        case .silk, .satin: return 0.8
        case .wool, .knit: return 0.4
        case .leather: return 0.2
        default: return 0.1
        }
    }
}

public enum FabricPattern: String, Codable, CaseIterable, Sendable {
    case solid, stripes, check, dots, floral, heather
}

public enum AccessoryKind: String, Codable, Sendable {
    case cap, beanie, fedora, glasses, sunglasses, necklace, earrings, watch, scarf, bag
}

/// Shape parameters consumed by the procedural garment mesh generator.
public struct GarmentShape: Codable, Equatable, Sendable {
    /// Torso coverage end: 0 = chest (crop), 1 = waist, 1.3 = hip, 2 = mid-thigh, 3 = knee, 4 = ankle.
    public var torsoLength: Float = 0
    /// 0 = high neck, 1 = deep neckline.
    public var neckline: Float = 0.2
    /// 0 = sleeveless, 0.35 = short, 0.7 = elbow/3-4, 1 = long.
    public var sleeveLength: Float = 0
    /// Leg coverage for bottoms: 0 = none, 0.3 = shorts, 0.55 = knee, 1 = full length.
    public var legLength: Float = 0
    /// Extra radius in metres from the body surface.
    public var thickness: Float = 0.008
    /// Skirt/dress flare: 0 = fitted, 1 = wide A-line.
    public var flare: Float = 0
    /// Separate legs (trousers) vs a single tube (skirt).
    public var splitLegs = true
    /// Footwear: shaft height (0 = low shoe, 1 = knee boot), heel height in metres.
    public var shaftHeight: Float = 0
    public var heelHeight: Float = 0
    public var accessory: AccessoryKind? = nil
    // Hair
    public var hairLength: Float = 0
    public var hairVolume: Float = 0.5
    public var hairCurl: Float = 0
    public var bangs = false
    public var ponytail = false
    public var bun = false

    public init() {}
}

public struct WardrobeItem: Codable, Identifiable, Equatable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var slot: GarmentSlot
    public var categories: Set<ClothingCategory>
    public var material: FabricMaterial
    public var pattern: FabricPattern
    public var defaultColor: RGB
    public var secondaryColor: RGB
    public var priceCents: Int64
    public var shape: GarmentShape
    public var colorCustomizable = true
    public var sourcePack = "builtin"

    public static func == (a: WardrobeItem, b: WardrobeItem) -> Bool { a.id == b.id }
    public func hash(into h: inout Hasher) { h.combine(id) }
}

public struct ItemSelection: Codable, Equatable, Sendable {
    public var itemID: String
    public var color: RGB
    public var material: FabricMaterial
    public init(itemID: String, color: RGB, material: FabricMaterial) {
        self.itemID = itemID; self.color = color; self.material = material
    }
    public init(_ item: WardrobeItem) { self.init(itemID: item.id, color: item.defaultColor, material: item.material) }
}

public struct Outfit: Codable, Equatable, Sendable {
    public var pieces: [GarmentSlot: ItemSelection] = [:]
    public var accessories: [ItemSelection] = []
    public init() {}

    /// Equipping a full-body item removes top+bottom and vice versa.
    public mutating func equip(_ item: WardrobeItem, color: RGB? = nil, material: FabricMaterial? = nil) {
        let sel = ItemSelection(itemID: item.id, color: color ?? item.defaultColor, material: material ?? item.material)
        switch item.slot {
        case .accessory:
            accessories.removeAll { $0.itemID == item.id }
            accessories.append(sel)
            if accessories.count > 4 { accessories.removeFirst() }
        case .fullBody:
            pieces[.top] = nil; pieces[.bottom] = nil; pieces[.fullBody] = sel
        case .top, .bottom:
            pieces[.fullBody] = nil; pieces[item.slot] = sel
        default:
            pieces[item.slot] = sel
        }
    }

    public mutating func unequip(_ slot: GarmentSlot) { pieces[slot] = nil }

    /// All selections ordered by layer for rendering.
    public var layered: [ItemSelection] {
        let ordered = pieces.sorted { $0.key.layer < $1.key.layer }.map(\.value)
        return ordered + accessories
    }
}

public struct OutfitSet: Codable, Equatable, Sendable {
    public var outfits: [ClothingCategory: Outfit]
    public var current: ClothingCategory
    public var ownedItemIDs: Set<String>

    public var active: Outfit { outfits[current] ?? Outfit() }

    public static var defaultSet: OutfitSet {
        var set = OutfitSet(outfits: [:], current: .everyday, ownedItemIDs: [])
        let c = WardrobeCatalog.self
        func make(_ ids: [String]) -> Outfit {
            var o = Outfit()
            for id in ids { if let i = c.item(id) { o.equip(i); set.ownedItemIDs.insert(id) } }
            return o
        }
        set.outfits[.everyday] = make(["top.tee.crew", "bottom.jeans.straight", "feet.sneakers.low"])
        set.outfits[.formal] = make(["formal.suit.classic", "feet.oxford"])
        set.outfits[.athletic] = make(["top.tank.sport", "bottom.shorts.running", "feet.sneakers.runner"])
        set.outfits[.sleepwear] = make(["sleep.pajama.set"])
        set.outfits[.swimwear] = make(["swim.trunks.classic"])
        set.outfits[.party] = make(["top.shirt.silk", "bottom.trousers.slim", "feet.chelsea"])
        set.outfits[.winter] = make(["top.sweater.knit", "bottom.jeans.straight", "outer.parka", "feet.boots.winter", "acc.beanie"])
        set.outfits[.summer] = make(["top.tee.vneck", "bottom.shorts.chino", "feet.sandals"])
        return set
    }

    public mutating func switchTo(_ c: ClothingCategory) { current = c; if outfits[c] == nil { outfits[c] = Outfit() } }

    public mutating func equip(_ item: WardrobeItem, color: RGB? = nil, material: FabricMaterial? = nil) {
        var o = outfits[current] ?? Outfit()
        o.equip(item, color: color, material: material)
        outfits[current] = o
        ownedItemIDs.insert(item.id)
    }
}

/// Importable clothing asset pack (JSON). No paid DLC required.
public struct WardrobePack: Codable, Sendable {
    public var packID: String
    public var name: String
    public var license: String
    public var items: [WardrobeItem]
}

public enum WardrobeCatalog {
    private static func item(_ id: String, _ name: String, _ slot: GarmentSlot, _ cats: Set<ClothingCategory>,
                             _ mat: FabricMaterial, _ color: RGB, price: Int64, pattern: FabricPattern = .solid,
                             secondary: RGB = RGB(0.9, 0.9, 0.9), _ configure: (inout GarmentShape) -> Void) -> WardrobeItem {
        var s = GarmentShape()
        configure(&s)
        return WardrobeItem(id: id, name: name, slot: slot, categories: cats, material: mat, pattern: pattern,
                            defaultColor: color, secondaryColor: secondary, priceCents: price, shape: s)
    }

    private static let white = RGB.fromSRGB(0.92, 0.92, 0.9), black = RGB.fromSRGB(0.06, 0.06, 0.07)
    private static let navy = RGB.fromSRGB(0.11, 0.15, 0.3), denim = RGB.fromSRGB(0.22, 0.32, 0.5)
    private static let grey = RGB.fromSRGB(0.45, 0.45, 0.47), red = RGB.fromSRGB(0.6, 0.1, 0.12)
    private static let khaki = RGB.fromSRGB(0.68, 0.6, 0.45), olive = RGB.fromSRGB(0.33, 0.36, 0.2)
    private static let brown = RGB.fromSRGB(0.35, 0.22, 0.13), pink = RGB.fromSRGB(0.9, 0.6, 0.68)
    private static let teal = RGB.fromSRGB(0.1, 0.45, 0.48), cream = RGB.fromSRGB(0.93, 0.88, 0.78)

    public static let tops: [WardrobeItem] = [
        item("top.tee.crew", "Crew-Neck Tee", .top, [.everyday, .summer], .cotton, white, price: 1500) { $0.torsoLength = 1.3; $0.sleeveLength = 0.35; $0.neckline = 0.1 },
        item("top.tee.vneck", "V-Neck Tee", .top, [.everyday, .summer], .cotton, grey, price: 1500) { $0.torsoLength = 1.3; $0.sleeveLength = 0.35; $0.neckline = 0.5 },
        item("top.tee.long", "Long-Sleeve Tee", .top, [.everyday], .cotton, navy, price: 2000) { $0.torsoLength = 1.3; $0.sleeveLength = 1; $0.neckline = 0.1 },
        item("top.tee.striped", "Breton Stripe Tee", .top, [.everyday], .cotton, white, price: 2500, pattern: .stripes, secondary: navy) { $0.torsoLength = 1.3; $0.sleeveLength = 0.85; $0.neckline = 0.25 },
        item("top.tee.crop", "Cropped Tee", .top, [.everyday, .summer, .party], .cotton, pink, price: 1800) { $0.torsoLength = 0.4; $0.sleeveLength = 0.3; $0.neckline = 0.2 },
        item("top.tank.basic", "Ribbed Tank", .top, [.everyday, .summer], .knit, white, price: 1200) { $0.torsoLength = 1.2; $0.neckline = 0.45 },
        item("top.tank.sport", "Sport Tank", .top, [.athletic], .synthetic, black, price: 2200) { $0.torsoLength = 1.1; $0.neckline = 0.35; $0.thickness = 0.005 },
        item("top.shirt.oxford", "Oxford Shirt", .top, [.everyday, .careerUniform], .cotton, RGB.fromSRGB(0.7, 0.8, 0.92), price: 4500) { $0.torsoLength = 1.45; $0.sleeveLength = 1; $0.neckline = 0.15 },
        item("top.shirt.flannel", "Flannel Shirt", .top, [.everyday, .winter], .wool, red, price: 3800, pattern: .check, secondary: black) { $0.torsoLength = 1.45; $0.sleeveLength = 1; $0.thickness = 0.012 },
        item("top.shirt.linen", "Linen Camp Shirt", .top, [.summer], .linen, cream, price: 4200) { $0.torsoLength = 1.35; $0.sleeveLength = 0.35; $0.neckline = 0.4 },
        item("top.shirt.silk", "Silk Shirt", .top, [.party, .formal], .silk, black, price: 7800) { $0.torsoLength = 1.35; $0.sleeveLength = 1; $0.neckline = 0.45 },
        item("top.blouse.ruffle", "Ruffle Blouse", .top, [.everyday, .party], .silk, cream, price: 5600) { $0.torsoLength = 1.2; $0.sleeveLength = 0.7; $0.neckline = 0.3; $0.flare = 0.2 },
        item("top.blouse.floral", "Floral Blouse", .top, [.summer], .synthetic, pink, price: 3900, pattern: .floral, secondary: teal) { $0.torsoLength = 1.2; $0.sleeveLength = 0.35; $0.neckline = 0.35 },
        item("top.polo", "Piqué Polo", .top, [.everyday, .careerUniform], .cotton, navy, price: 3200) { $0.torsoLength = 1.3; $0.sleeveLength = 0.35; $0.neckline = 0.2 },
        item("top.henley", "Henley", .top, [.everyday], .cotton, olive, price: 2900) { $0.torsoLength = 1.3; $0.sleeveLength = 1; $0.neckline = 0.3 },
        item("top.sweater.knit", "Cable Knit Sweater", .top, [.winter], .knit, cream, price: 6500) { $0.torsoLength = 1.35; $0.sleeveLength = 1; $0.neckline = 0.1; $0.thickness = 0.018 },
        item("top.sweater.turtleneck", "Turtleneck", .top, [.winter, .formal], .wool, black, price: 5800) { $0.torsoLength = 1.3; $0.sleeveLength = 1; $0.neckline = 0; $0.thickness = 0.012 },
        item("top.sweater.cardigan", "Cardigan", .top, [.everyday, .winter], .knit, grey, price: 5200) { $0.torsoLength = 1.4; $0.sleeveLength = 1; $0.neckline = 0.6; $0.thickness = 0.014 },
        item("top.hoodie", "Pullover Hoodie", .top, [.everyday, .athletic, .winter], .cotton, grey, price: 4800, pattern: .heather) { $0.torsoLength = 1.35; $0.sleeveLength = 1; $0.neckline = 0.05; $0.thickness = 0.016 },
        item("top.sweatshirt", "Crew Sweatshirt", .top, [.everyday, .athletic], .cotton, navy, price: 4200) { $0.torsoLength = 1.3; $0.sleeveLength = 1; $0.neckline = 0.1; $0.thickness = 0.014 },
        item("top.jersey.team", "Team Jersey", .top, [.athletic, .careerUniform], .synthetic, teal, price: 6000, pattern: .stripes, secondary: white) { $0.torsoLength = 1.4; $0.sleeveLength = 0.3; $0.neckline = 0.4 },
        item("top.apron.cafe", "Café Uniform Top", .top, [.careerUniform], .cotton, black, price: 2500, pattern: .solid) { $0.torsoLength = 2.4; $0.sleeveLength = 0.35; $0.neckline = 0.2; $0.splitLegs = false },
        item("top.cardigan.teacher", "Teacher's Cardigan Set", .top, [.careerUniform], .knit, brown, price: 4400) { $0.torsoLength = 1.5; $0.sleeveLength = 1; $0.neckline = 0.5 },
        item("top.sweater.holiday", "Holiday Sweater", .top, [.holidayCostume, .winter], .knit, red, price: 3900, pattern: .dots, secondary: white) { $0.torsoLength = 1.35; $0.sleeveLength = 1; $0.thickness = 0.016 },
        item("top.camisole", "Satin Camisole", .top, [.party, .sleepwear], .satin, RGB.fromSRGB(0.5, 0.1, 0.25), price: 3400) { $0.torsoLength = 1.1; $0.neckline = 0.6; $0.thickness = 0.004 },
    ]

    public static let bottoms: [WardrobeItem] = [
        item("bottom.jeans.straight", "Straight Jeans", .bottom, [.everyday], .denim, denim, price: 5900) { $0.legLength = 1; $0.thickness = 0.01 },
        item("bottom.jeans.skinny", "Skinny Jeans", .bottom, [.everyday, .party], .denim, black, price: 5900) { $0.legLength = 1; $0.thickness = 0.005 },
        item("bottom.jeans.wide", "Wide-Leg Jeans", .bottom, [.everyday], .denim, RGB.fromSRGB(0.45, 0.55, 0.7), price: 6900) { $0.legLength = 1; $0.flare = 0.6 },
        item("bottom.chino", "Chinos", .bottom, [.everyday, .careerUniform], .cotton, khaki, price: 4900) { $0.legLength = 1 },
        item("bottom.trousers.slim", "Slim Trousers", .bottom, [.party, .formal], .wool, black, price: 7900) { $0.legLength = 1; $0.thickness = 0.007 },
        item("bottom.trousers.pleated", "Pleated Trousers", .bottom, [.formal], .wool, grey, price: 8900) { $0.legLength = 1; $0.flare = 0.25 },
        item("bottom.cargo", "Cargo Pants", .bottom, [.everyday], .cotton, olive, price: 5400) { $0.legLength = 1; $0.thickness = 0.016; $0.flare = 0.2 },
        item("bottom.joggers", "Joggers", .bottom, [.athletic, .everyday], .cotton, grey, price: 3900, pattern: .heather) { $0.legLength = 0.95; $0.thickness = 0.012 },
        item("bottom.leggings", "Leggings", .bottom, [.athletic], .synthetic, black, price: 3500) { $0.legLength = 0.95; $0.thickness = 0.003 },
        item("bottom.shorts.chino", "Chino Shorts", .bottom, [.summer], .cotton, khaki, price: 3500) { $0.legLength = 0.35 },
        item("bottom.shorts.denim", "Denim Shorts", .bottom, [.summer], .denim, denim, price: 3500) { $0.legLength = 0.22 },
        item("bottom.shorts.running", "Running Shorts", .bottom, [.athletic], .synthetic, navy, price: 2800) { $0.legLength = 0.2; $0.flare = 0.3 },
        item("bottom.skirt.mini", "Mini Skirt", .bottom, [.party, .summer], .denim, black, price: 3900) { $0.legLength = 0.25; $0.splitLegs = false; $0.flare = 0.3 },
        item("bottom.skirt.pencil", "Pencil Skirt", .bottom, [.formal, .careerUniform], .wool, navy, price: 5900) { $0.legLength = 0.55; $0.splitLegs = false },
        item("bottom.skirt.pleated", "Pleated Midi Skirt", .bottom, [.everyday], .satin, RGB.fromSRGB(0.7, 0.55, 0.3), price: 6400) { $0.legLength = 0.75; $0.splitLegs = false; $0.flare = 0.7 },
        item("bottom.skirt.maxi", "Maxi Skirt", .bottom, [.summer], .linen, teal, price: 5800, pattern: .floral, secondary: cream) { $0.legLength = 1; $0.splitLegs = false; $0.flare = 0.8 },
        item("bottom.corduroy", "Corduroy Trousers", .bottom, [.winter], .cotton, brown, price: 6200) { $0.legLength = 1; $0.thickness = 0.013 },
        item("bottom.track", "Track Pants", .bottom, [.athletic], .synthetic, black, price: 4200, pattern: .stripes, secondary: white) { $0.legLength = 1; $0.flare = 0.1 },
        item("bottom.overalls", "Work Trousers", .bottom, [.careerUniform], .denim, navy, price: 6000) { $0.legLength = 1; $0.thickness = 0.015 },
        item("bottom.costume.elf", "Elf Costume Tights", .bottom, [.holidayCostume], .knit, RGB.fromSRGB(0.1, 0.5, 0.15), price: 2500, pattern: .stripes, secondary: red) { $0.legLength = 1; $0.thickness = 0.003 },
    ]

    public static let footwear: [WardrobeItem] = [
        item("feet.sneakers.low", "Canvas Sneakers", .footwear, [.everyday], .cotton, white, price: 5500) { _ in },
        item("feet.sneakers.runner", "Running Shoes", .footwear, [.athletic], .synthetic, RGB.fromSRGB(0.95, 0.4, 0.1), price: 11000) { $0.thickness = 0.015 },
        item("feet.sneakers.high", "High-Top Sneakers", .footwear, [.everyday], .leather, black, price: 9500) { $0.shaftHeight = 0.15 },
        item("feet.oxford", "Oxford Shoes", .footwear, [.formal, .careerUniform], .leather, brown, price: 14000) { $0.heelHeight = 0.02 },
        item("feet.loafers", "Loafers", .footwear, [.everyday, .formal], .leather, black, price: 12000) { $0.heelHeight = 0.015 },
        item("feet.chelsea", "Chelsea Boots", .footwear, [.party, .winter], .leather, black, price: 16000) { $0.shaftHeight = 0.25; $0.heelHeight = 0.03 },
        item("feet.boots.winter", "Winter Boots", .footwear, [.winter], .leather, brown, price: 15000) { $0.shaftHeight = 0.35; $0.thickness = 0.02 },
        item("feet.boots.knee", "Knee Boots", .footwear, [.party, .winter], .leather, black, price: 19000) { $0.shaftHeight = 1; $0.heelHeight = 0.06 },
        item("feet.heels.pump", "Pumps", .footwear, [.formal, .party], .leather, red, price: 13000) { $0.heelHeight = 0.08 },
        item("feet.heels.strappy", "Strappy Heels", .footwear, [.party], .satin, black, price: 12500) { $0.heelHeight = 0.09; $0.thickness = 0.004 },
        item("feet.sandals", "Sandals", .footwear, [.summer], .leather, brown, price: 4500) { $0.thickness = 0.004 },
        item("feet.flipflops", "Flip-Flops", .footwear, [.swimwear, .summer], .rubber, teal, price: 1500) { $0.thickness = 0.003 },
        item("feet.slippers", "House Slippers", .footwear, [.sleepwear], .knit, grey, price: 2500) { $0.thickness = 0.02 },
        item("feet.workboots", "Work Boots", .footwear, [.careerUniform], .leather, RGB.fromSRGB(0.55, 0.4, 0.2), price: 14000) { $0.shaftHeight = 0.3; $0.thickness = 0.02 },
        item("feet.cleats", "Athletic Cleats", .footwear, [.athletic], .synthetic, black, price: 9000) { $0.thickness = 0.012 },
    ]

    public static let outerwear: [WardrobeItem] = [
        item("outer.denim", "Denim Jacket", .outerwear, [.everyday], .denim, denim, price: 8900) { $0.torsoLength = 1.2; $0.sleeveLength = 1; $0.neckline = 0.5; $0.thickness = 0.02 },
        item("outer.leather", "Leather Jacket", .outerwear, [.party, .everyday], .leather, black, price: 29000) { $0.torsoLength = 1.2; $0.sleeveLength = 1; $0.neckline = 0.5; $0.thickness = 0.022 },
        item("outer.bomber", "Bomber Jacket", .outerwear, [.everyday], .synthetic, olive, price: 12000) { $0.torsoLength = 1.1; $0.sleeveLength = 1; $0.thickness = 0.03 },
        item("outer.trench", "Trench Coat", .outerwear, [.formal, .everyday], .cotton, khaki, price: 24000) { $0.torsoLength = 3; $0.sleeveLength = 1; $0.neckline = 0.55; $0.flare = 0.3; $0.splitLegs = false; $0.thickness = 0.025 },
        item("outer.parka", "Down Parka", .outerwear, [.winter], .synthetic, navy, price: 26000) { $0.torsoLength = 2.2; $0.sleeveLength = 1; $0.neckline = 0; $0.thickness = 0.06; $0.splitLegs = false },
        item("outer.peacoat", "Wool Peacoat", .outerwear, [.winter, .formal], .wool, navy, price: 22000) { $0.torsoLength = 2; $0.sleeveLength = 1; $0.neckline = 0.4; $0.thickness = 0.03; $0.splitLegs = false },
        item("outer.blazer", "Blazer", .outerwear, [.formal, .careerUniform], .wool, grey, price: 18000) { $0.torsoLength = 1.6; $0.sleeveLength = 1; $0.neckline = 0.7; $0.thickness = 0.02 },
        item("outer.windbreaker", "Windbreaker", .outerwear, [.athletic], .synthetic, teal, price: 8000) { $0.torsoLength = 1.3; $0.sleeveLength = 1; $0.neckline = 0.05; $0.thickness = 0.02 },
        item("outer.puffer.vest", "Puffer Vest", .outerwear, [.winter, .everyday], .synthetic, black, price: 9900) { $0.torsoLength = 1.3; $0.neckline = 0.05; $0.thickness = 0.045 },
        item("outer.santa", "Santa Suit Coat", .outerwear, [.holidayCostume], .wool, red, price: 9000, pattern: .solid, secondary: white) { $0.torsoLength = 2; $0.sleeveLength = 1; $0.thickness = 0.05; $0.splitLegs = false },
    ]

    public static let formal: [WardrobeItem] = [
        item("formal.suit.classic", "Classic Two-Piece Suit", .fullBody, [.formal], .wool, navy, price: 59000) { $0.torsoLength = 1.6; $0.sleeveLength = 1; $0.neckline = 0.6; $0.legLength = 1; $0.thickness = 0.015 },
        item("formal.suit.tuxedo", "Tuxedo", .fullBody, [.formal, .party], .wool, black, price: 89000, secondary: white) { $0.torsoLength = 1.6; $0.sleeveLength = 1; $0.neckline = 0.7; $0.legLength = 1; $0.thickness = 0.015 },
        item("formal.suit.threepiece", "Three-Piece Suit", .fullBody, [.formal], .wool, grey, price: 79000, pattern: .check, secondary: black) { $0.torsoLength = 1.65; $0.sleeveLength = 1; $0.neckline = 0.5; $0.legLength = 1; $0.thickness = 0.018 },
        item("formal.gown.evening", "Evening Gown", .fullBody, [.formal, .party], .satin, RGB.fromSRGB(0.15, 0.05, 0.3), price: 69000) { $0.torsoLength = 4; $0.neckline = 0.55; $0.flare = 0.9; $0.splitLegs = false },
        item("formal.gown.sleeved", "Long-Sleeve Gown", .fullBody, [.formal], .silk, RGB.fromSRGB(0.6, 0.05, 0.1), price: 74000) { $0.torsoLength = 4; $0.sleeveLength = 1; $0.neckline = 0.3; $0.flare = 0.6; $0.splitLegs = false },
        item("formal.dress.cocktail", "Cocktail Dress", .fullBody, [.party, .formal], .satin, black, price: 32000) { $0.torsoLength = 2.6; $0.neckline = 0.5; $0.flare = 0.3; $0.splitLegs = false },
        item("formal.dress.sheath", "Sheath Dress", .fullBody, [.formal, .careerUniform], .wool, grey, price: 28000) { $0.torsoLength = 3; $0.sleeveLength = 0.35; $0.neckline = 0.2; $0.splitLegs = false },
        item("formal.dress.wrap", "Wrap Dress", .fullBody, [.formal, .summer], .silk, teal, price: 26000, pattern: .floral, secondary: cream) { $0.torsoLength = 3; $0.sleeveLength = 0.7; $0.neckline = 0.6; $0.flare = 0.4; $0.splitLegs = false },
        item("formal.jumpsuit", "Tailored Jumpsuit", .fullBody, [.formal, .party], .silk, cream, price: 31000) { $0.torsoLength = 1.4; $0.sleeveLength = 0; $0.neckline = 0.5; $0.legLength = 1; $0.flare = 0.5 },
        item("formal.robe.graduation", "Ceremony Robe", .fullBody, [.formal, .careerUniform], .synthetic, black, price: 9000) { $0.torsoLength = 3.6; $0.sleeveLength = 1; $0.neckline = 0.3; $0.flare = 0.5; $0.splitLegs = false; $0.thickness = 0.03 },
    ]

    public static let sleepwear: [WardrobeItem] = [
        item("sleep.pajama.set", "Cotton Pajama Set", .fullBody, [.sleepwear], .cotton, RGB.fromSRGB(0.6, 0.7, 0.85), price: 4500, pattern: .stripes, secondary: white) { $0.torsoLength = 1.35; $0.sleeveLength = 1; $0.neckline = 0.4; $0.legLength = 1; $0.thickness = 0.012 },
        item("sleep.pajama.flannel", "Flannel Pajamas", .fullBody, [.sleepwear, .winter], .wool, red, price: 5200, pattern: .check, secondary: navy) { $0.torsoLength = 1.35; $0.sleeveLength = 1; $0.legLength = 1; $0.thickness = 0.015 },
        item("sleep.pajama.shorts", "Short Pajama Set", .fullBody, [.sleepwear, .summer], .cotton, pink, price: 3900, pattern: .dots, secondary: white) { $0.torsoLength = 1.3; $0.sleeveLength = 0.3; $0.legLength = 0.25 },
        item("sleep.nightgown", "Nightgown", .fullBody, [.sleepwear], .cotton, white, price: 4200) { $0.torsoLength = 3.2; $0.sleeveLength = 0.3; $0.neckline = 0.4; $0.flare = 0.4; $0.splitLegs = false },
        item("sleep.slip", "Satin Slip", .fullBody, [.sleepwear], .satin, RGB.fromSRGB(0.75, 0.6, 0.55), price: 5600) { $0.torsoLength = 2.5; $0.neckline = 0.6; $0.flare = 0.2; $0.splitLegs = false; $0.thickness = 0.004 },
        item("sleep.robe", "Bathrobe", .fullBody, [.sleepwear], .cotton, white, price: 6000) { $0.torsoLength = 3; $0.sleeveLength = 0.9; $0.neckline = 0.7; $0.thickness = 0.03; $0.splitLegs = false; $0.flare = 0.3 },
        item("sleep.onesie", "Fleece Onesie", .fullBody, [.sleepwear, .holidayCostume], .synthetic, RGB.fromSRGB(0.3, 0.2, 0.15), price: 4900) { $0.torsoLength = 1.4; $0.sleeveLength = 1; $0.neckline = 0.05; $0.legLength = 1; $0.thickness = 0.03 },
        item("sleep.lounge", "Lounge Set", .fullBody, [.sleepwear, .everyday], .knit, grey, price: 6500, pattern: .heather) { $0.torsoLength = 1.3; $0.sleeveLength = 1; $0.legLength = 1; $0.thickness = 0.014 },
        item("sleep.tee.shorts", "Sleep Tee & Shorts", .fullBody, [.sleepwear], .cotton, navy, price: 3200) { $0.torsoLength = 1.4; $0.sleeveLength = 0.35; $0.legLength = 0.3 },
        item("sleep.kimono", "Silk Kimono Robe", .fullBody, [.sleepwear], .silk, RGB.fromSRGB(0.1, 0.2, 0.35), price: 8800, pattern: .floral, secondary: pink) { $0.torsoLength = 3.2; $0.sleeveLength = 0.75; $0.neckline = 0.7; $0.flare = 0.3; $0.splitLegs = false },
    ]

    public static let swimwear: [WardrobeItem] = [
        item("swim.trunks.classic", "Swim Trunks", .fullBody, [.swimwear], .synthetic, teal, price: 3500) { $0.legLength = 0.3; $0.torsoLength = 0 },
        item("swim.trunks.board", "Board Shorts", .fullBody, [.swimwear, .summer], .synthetic, RGB.fromSRGB(0.95, 0.5, 0.1), price: 4500, pattern: .floral, secondary: white) { $0.legLength = 0.5; $0.flare = 0.2 },
        item("swim.brief", "Swim Briefs", .fullBody, [.swimwear], .synthetic, navy, price: 3000) { $0.legLength = 0.08; $0.thickness = 0.003 },
        item("swim.onepiece", "One-Piece Swimsuit", .fullBody, [.swimwear], .synthetic, black, price: 6500) { $0.torsoLength = 1.3; $0.neckline = 0.4; $0.legLength = 0.06; $0.thickness = 0.003 },
        item("swim.onepiece.sport", "Sport Swimsuit", .fullBody, [.swimwear, .athletic], .synthetic, RGB.fromSRGB(0.1, 0.3, 0.7), price: 5800, pattern: .stripes, secondary: white) { $0.torsoLength = 1.3; $0.neckline = 0.2; $0.legLength = 0.06; $0.thickness = 0.003 },
        item("swim.bikini", "Bikini", .fullBody, [.swimwear], .synthetic, red, price: 5500) { $0.torsoLength = 0.25; $0.neckline = 0.6; $0.legLength = 0.05; $0.thickness = 0.003 },
        item("swim.tankini", "Tankini", .fullBody, [.swimwear], .synthetic, teal, price: 5900, pattern: .dots, secondary: white) { $0.torsoLength = 1; $0.neckline = 0.4; $0.legLength = 0.08; $0.thickness = 0.003 },
        item("swim.rashguard", "Rash Guard Set", .fullBody, [.swimwear, .athletic], .synthetic, black, price: 7000) { $0.torsoLength = 1.3; $0.sleeveLength = 1; $0.legLength = 0.3; $0.thickness = 0.004 },
        item("swim.wetsuit", "Wetsuit", .fullBody, [.swimwear, .athletic], .rubber, black, price: 18000) { $0.torsoLength = 1.3; $0.sleeveLength = 1; $0.neckline = 0; $0.legLength = 1; $0.thickness = 0.006 },
        item("swim.coverup", "Beach Cover-Up", .fullBody, [.swimwear, .summer], .linen, white, price: 4800) { $0.torsoLength = 2.4; $0.sleeveLength = 0.5; $0.neckline = 0.5; $0.flare = 0.5; $0.splitLegs = false },
    ]

    public static let accessories: [WardrobeItem] = [
        item("acc.cap", "Baseball Cap", .accessory, [.everyday, .athletic], .cotton, navy, price: 2500) { $0.accessory = .cap },
        item("acc.beanie", "Knit Beanie", .accessory, [.winter], .knit, grey, price: 2200) { $0.accessory = .beanie },
        item("acc.fedora", "Fedora", .accessory, [.formal, .party], .wool, brown, price: 5500) { $0.accessory = .fedora },
        item("acc.glasses", "Round Glasses", .accessory, [.everyday], .synthetic, black, price: 9000) { $0.accessory = .glasses },
        item("acc.sunglasses", "Sunglasses", .accessory, [.summer, .swimwear], .synthetic, black, price: 8000) { $0.accessory = .sunglasses },
        item("acc.necklace", "Pendant Necklace", .accessory, [.party, .formal], .synthetic, RGB.fromSRGB(0.85, 0.7, 0.35), price: 12000) { $0.accessory = .necklace },
        item("acc.earrings", "Stud Earrings", .accessory, [.party, .formal, .everyday], .synthetic, RGB.fromSRGB(0.9, 0.9, 0.92), price: 7000) { $0.accessory = .earrings },
        item("acc.watch", "Wristwatch", .accessory, [.everyday, .formal], .leather, brown, price: 15000) { $0.accessory = .watch },
        item("acc.scarf", "Wool Scarf", .accessory, [.winter], .wool, red, price: 3500, pattern: .check, secondary: navy) { $0.accessory = .scarf },
        item("acc.bag", "Tote Bag", .accessory, [.everyday], .leather, brown, price: 9500) { $0.accessory = .bag },
    ]

    public static let hairstyles: [WardrobeItem] = {
        let specs: [(String, String, (inout GarmentShape) -> Void)] = [
            ("hair.buzz", "Buzz Cut", { $0.hairLength = 0.02; $0.hairVolume = 0.1 }),
            ("hair.short.crop", "Short Crop", { $0.hairLength = 0.08; $0.hairVolume = 0.35 }),
            ("hair.short.textured", "Textured Crop", { $0.hairLength = 0.1; $0.hairVolume = 0.5; $0.hairCurl = 0.3 }),
            ("hair.fade.curly", "Curly Top Fade", { $0.hairLength = 0.1; $0.hairVolume = 0.7; $0.hairCurl = 0.9 }),
            ("hair.afro", "Rounded Afro", { $0.hairLength = 0.25; $0.hairVolume = 1; $0.hairCurl = 1 }),
            ("hair.pompadour", "Pompadour", { $0.hairLength = 0.15; $0.hairVolume = 0.8 }),
            ("hair.side.part", "Side Part", { $0.hairLength = 0.12; $0.hairVolume = 0.4 }),
            ("hair.bob", "Chin Bob", { $0.hairLength = 0.35; $0.hairVolume = 0.5 }),
            ("hair.bob.bangs", "Bob with Bangs", { $0.hairLength = 0.35; $0.hairVolume = 0.5; $0.bangs = true }),
            ("hair.lob", "Shoulder Length", { $0.hairLength = 0.5; $0.hairVolume = 0.5 }),
            ("hair.long.straight", "Long Straight", { $0.hairLength = 0.85; $0.hairVolume = 0.45 }),
            ("hair.long.wavy", "Long Waves", { $0.hairLength = 0.85; $0.hairVolume = 0.65; $0.hairCurl = 0.45 }),
            ("hair.long.curly", "Long Curls", { $0.hairLength = 0.8; $0.hairVolume = 0.9; $0.hairCurl = 0.9 }),
            ("hair.ponytail.high", "High Ponytail", { $0.hairLength = 0.7; $0.hairVolume = 0.35; $0.ponytail = true }),
            ("hair.ponytail.low", "Low Ponytail", { $0.hairLength = 0.6; $0.hairVolume = 0.3; $0.ponytail = true; $0.hairCurl = 0.2 }),
            ("hair.bun.top", "Top Knot Bun", { $0.hairLength = 0.6; $0.hairVolume = 0.35; $0.bun = true }),
            ("hair.bun.low", "Low Chignon", { $0.hairLength = 0.6; $0.hairVolume = 0.3; $0.bun = true; $0.bangs = true }),
            ("hair.shag", "Layered Shag", { $0.hairLength = 0.45; $0.hairVolume = 0.75; $0.hairCurl = 0.35; $0.bangs = true }),
            ("hair.pixie", "Pixie Cut", { $0.hairLength = 0.1; $0.hairVolume = 0.4; $0.bangs = true }),
            ("hair.locs", "Shoulder Locs", { $0.hairLength = 0.55; $0.hairVolume = 0.7; $0.hairCurl = 0.6 }),
        ]
        return specs.map { id, name, cfg in
            WardrobeCatalog.item(id, name, .hair, [.everyday], .synthetic, RGB.fromSRGB(0.2, 0.13, 0.08), price: 0) { (s: inout GarmentShape) in cfg(&s) }
        }
    }()

    public static let builtin: [WardrobeItem] = tops + bottoms + footwear + outerwear + formal + sleepwear + swimwear + accessories + hairstyles

    private static var imported: [String: WardrobeItem] = [:]
    private static let lock = NSLock()

    public static var all: [WardrobeItem] {
        lock.lock(); defer { lock.unlock() }
        return builtin + imported.values.sorted { $0.id < $1.id }
    }

    public static func item(_ id: String) -> WardrobeItem? {
        if let b = builtinIndex[id] { return b }
        lock.lock(); defer { lock.unlock() }
        return imported[id]
    }

    private static let builtinIndex: [String: WardrobeItem] = Dictionary(uniqueKeysWithValues: builtin.map { ($0.id, $0) })

    /// Imports a JSON clothing pack. Returns the number of items added.
    @discardableResult
    public static func importPack(_ data: Data) throws -> Int {
        let pack = try JSONDecoder().decode(WardrobePack.self, from: data)
        lock.lock(); defer { lock.unlock() }
        var n = 0
        for var i in pack.items where builtinIndex[i.id] == nil {
            i.sourcePack = pack.packID
            imported[i.id] = i
            n += 1
        }
        return n
    }

    public static func items(slot: GarmentSlot? = nil, category: ClothingCategory? = nil) -> [WardrobeItem] {
        all.filter { (slot == nil || $0.slot == slot) && (category == nil || $0.categories.contains(category!)) }
    }
}
