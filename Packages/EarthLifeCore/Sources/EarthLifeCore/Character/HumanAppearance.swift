// Digital Human Creator — appearance genome and morph target vocabulary.
// The same morph names drive the procedural human mesh (app renderer), the
// photo face-fitting optimiser and fictional genetic inheritance.
import Foundation
import simd

public enum FaceMorph: String, Codable, CaseIterable, Sendable {
    case faceWidth, faceLength, jawWidth, jawAngle, chinLength, chinWidth, cheekboneWidth,
         foreheadHeight, eyeSpacing, eyeSize, eyeHeight, eyeTilt, browHeight, browThickness,
         noseWidth, noseLength, noseBridge, noseTip, mouthWidth, lipFullness, upperLipHeight,
         earSize, earHeight
}

public enum BodyMorph: String, Codable, CaseIterable, Sendable {
    case weight, muscle, shoulderWidth, chest, waist, hipWidth, legLength, armLength, neckLength, headSize
}

public struct RGB: Codable, Equatable, Hashable, Sendable {
    public var r: Float, g: Float, b: Float
    public init(_ r: Float, _ g: Float, _ b: Float) { self.r = r; self.g = g; self.b = b }
    public var vec: Vec3 { Vec3(r, g, b) }
    public init(_ v: Vec3) { r = v.x; g = v.y; b = v.z }
    public static func lerp(_ a: RGB, _ b: RGB, _ t: Float) -> RGB {
        RGB(a.r + (b.r - a.r) * t, a.g + (b.g - a.g) * t, a.b + (b.b - a.b) * t)
    }
    /// sRGB-encoded (0...1) to linear.
    public static func fromSRGB(_ r: Float, _ g: Float, _ b: Float) -> RGB {
        func lin(_ c: Float) -> Float { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return RGB(lin(r), lin(g), lin(b))
    }
    public var srgb: (Float, Float, Float) {
        func enc(_ c: Float) -> Float { c <= 0.0031308 ? c * 12.92 : 1.055 * pow(max(c, 0), 1 / 2.4) - 0.055 }
        return (enc(r), enc(g), enc(b))
    }
}

public struct Makeup: Codable, Equatable, Sendable {
    public var lipColor = RGB(0.45, 0.08, 0.1)
    public var lipIntensity: Float = 0
    public var eyeShadowColor = RGB(0.2, 0.12, 0.1)
    public var eyeShadowIntensity: Float = 0
    public var blush: Float = 0
    public init() {}
}

public struct HumanAppearance: Codable, Equatable, Sendable {
    /// Morph weights in −1...1 (0 = base mesh).
    public var face: [FaceMorph: Float] = [:]
    public var body: [BodyMorph: Float] = [:]
    public var heightMeters: Float = 1.72
    /// Linear-space albedo.
    public var skinTone = RGB.fromSRGB(0.80, 0.62, 0.52)
    public var skinRoughness: Float = 0.55
    public var freckles: Float = 0
    public var eyeColor = RGB.fromSRGB(0.35, 0.25, 0.15)
    public var hairStyleID = "hair.short.crop"
    public var hairColor = RGB.fromSRGB(0.20, 0.13, 0.08)
    public var facialHairID: String? = nil
    public var makeup = Makeup()
    /// Present when created from photographs: identifier of the on-device projected texture.
    public var projectedTextureID: String? = nil
    /// Human-readable provenance shown in the likeness preview.
    public var reconstructionNote: String? = nil

    public init() {}

    public func faceWeight(_ m: FaceMorph) -> Float { face[m] ?? 0 }
    public func bodyWeight(_ m: BodyMorph) -> Float { body[m] ?? 0 }

    public mutating func clampAll() {
        for k in face.keys { face[k] = ELEMath.clamp(face[k]!, -1, 1) }
        for k in body.keys { body[k] = ELEMath.clamp(body[k]!, -1, 1) }
        heightMeters = ELEMath.clamp(heightMeters, 0.45, 2.15)
    }

    public static func random(_ rng: inout SeededRandom) -> HumanAppearance {
        var a = HumanAppearance()
        for m in FaceMorph.allCases { a.face[m] = rng.range(-0.6, 0.6) }
        for m in BodyMorph.allCases { a.body[m] = rng.range(-0.5, 0.5) }
        a.heightMeters = rng.range(1.55, 1.92)
        let skinPalette: [RGB] = [
            .fromSRGB(0.96, 0.80, 0.69), .fromSRGB(0.89, 0.70, 0.57), .fromSRGB(0.78, 0.57, 0.44),
            .fromSRGB(0.63, 0.44, 0.33), .fromSRGB(0.47, 0.31, 0.22), .fromSRGB(0.33, 0.21, 0.15)]
        a.skinTone = RGB.lerp(skinPalette[Int(rng.next() % 6)], skinPalette[Int(rng.next() % 6)], rng.nextFloat())
        let hairPalette: [RGB] = [
            .fromSRGB(0.05, 0.04, 0.035), .fromSRGB(0.22, 0.14, 0.09), .fromSRGB(0.45, 0.30, 0.17),
            .fromSRGB(0.75, 0.60, 0.38), .fromSRGB(0.55, 0.22, 0.10), .fromSRGB(0.70, 0.70, 0.68)]
        a.hairColor = hairPalette[Int(rng.next() % UInt64(hairPalette.count))]
        let eyes: [RGB] = [.fromSRGB(0.30, 0.20, 0.12), .fromSRGB(0.25, 0.40, 0.55), .fromSRGB(0.35, 0.45, 0.30), .fromSRGB(0.15, 0.10, 0.07)]
        a.eyeColor = eyes[Int(rng.next() % UInt64(eyes.count))]
        let styles = WardrobeCatalog.hairstyles.map { $0.id }
        if !styles.isEmpty { a.hairStyleID = styles[Int(rng.next() % UInt64(styles.count))] }
        return a
    }
}

/// Fictional genetic inheritance: an artistic blend of two digital parents,
/// NOT a scientific model of DNA.
public enum Genetics {
    public static func child(of a: HumanAppearance, and b: HumanAppearance, seed: UInt64) -> HumanAppearance {
        var rng = SeededRandom(seed: seed)
        var c = HumanAppearance()
        for m in FaceMorph.allCases {
            let t = rng.nextFloat()
            c.face[m] = ELEMath.lerp(a.faceWeight(m), b.faceWeight(m), t) + rng.range(-0.15, 0.15)
        }
        for m in BodyMorph.allCases {
            c.body[m] = ELEMath.lerp(a.bodyWeight(m), b.bodyWeight(m), rng.nextFloat()) + rng.range(-0.1, 0.1)
        }
        c.heightMeters = (a.heightMeters + b.heightMeters) / 2 + rng.range(-0.06, 0.06)
        c.skinTone = RGB.lerp(a.skinTone, b.skinTone, rng.range(0.3, 0.7))
        // Dominant-ish pick for eye and hair colour with occasional blend.
        c.eyeColor = rng.nextFloat() < 0.5 ? a.eyeColor : b.eyeColor
        c.hairColor = rng.nextFloat() < 0.7 ? (rng.nextFloat() < 0.5 ? a.hairColor : b.hairColor)
                                            : RGB.lerp(a.hairColor, b.hairColor, 0.5)
        c.freckles = max(0, (a.freckles + b.freckles) / 2 + rng.range(-0.1, 0.1))
        c.hairStyleID = "hair.short.crop"
        c.clampAll()
        c.reconstructionNote = "Fictional inherited appearance (artistic simulation, not DNA)."
        return c
    }
}
