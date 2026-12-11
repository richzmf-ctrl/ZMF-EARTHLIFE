// Digital Human Creator — automatic facial approximation.
//
// Pipeline:  photo -> Apple Vision landmarks (app layer) -> FaceMeasurements
//            -> regularised least-squares fit of FaceMorph weights (this file)
//
// Measurements are scale-free ratios normalised by inter-pupillary distance, so the
// fit is independent of photo resolution and distance. The linear model below
// (`FaceMorphModel`) is the same one the procedural head mesh uses, so a fitted
// weight vector reproduces the measured proportions on the 3D character.
//
// A single photograph is an APPROXIMATION: depth, hidden profile geometry and
// occluded features cannot be recovered reliably from one image.
import Foundation
import simd

public enum FaceMeasurement: String, Codable, CaseIterable, Sendable {
    case faceWidth          // cheek-to-cheek contour width / IPD
    case faceLength         // brow line to chin / IPD
    case jawWidth           // jaw contour width at mouth level / IPD
    case chinLength         // lower lip to chin / IPD
    case noseWidth          // alar width / IPD
    case noseLength         // brow line to nose tip / IPD
    case mouthWidth         // lip corner distance / IPD
    case lipThickness       // outer-lip height / IPD
    case eyeWidth           // average eye width / IPD
    case eyeSpacing         // inner canthus distance / IPD
    case browToEye          // eyebrow to eye centre / IPD
    case noseProjection     // profile only: tip protrusion / face length
}

public struct FaceMeasurements: Codable, Equatable, Sendable {
    public var values: [FaceMeasurement: Float] = [:]
    public var confidence: Float = 1
    public init(values: [FaceMeasurement: Float] = [:], confidence: Float = 1) {
        self.values = values; self.confidence = confidence
    }

    /// Confidence-weighted average of several photographs.
    public static func combine(_ list: [FaceMeasurements]) -> FaceMeasurements {
        var sums: [FaceMeasurement: Float] = [:], weights: [FaceMeasurement: Float] = [:]
        for m in list {
            for (k, v) in m.values {
                sums[k, default: 0] += v * m.confidence
                weights[k, default: 0] += m.confidence
            }
        }
        var out = FaceMeasurements()
        for (k, s) in sums where (weights[k] ?? 0) > 0 { out.values[k] = s / weights[k]! }
        out.confidence = min(1, Float(list.count) / 3 * (list.map(\.confidence).max() ?? 0))
        return out
    }
}

/// Linear model: measurement = base + Σ_j J[measurement][morph] * w_j
public enum FaceMorphModel {
    /// Average adult proportions (ratios to inter-pupillary distance ≈ 63 mm).
    public static let base: [FaceMeasurement: Float] = [
        .faceWidth: 2.25, .faceLength: 1.95, .jawWidth: 1.85, .chinLength: 0.62,
        .noseWidth: 0.56, .noseLength: 0.82, .mouthWidth: 0.80, .lipThickness: 0.28,
        .eyeWidth: 0.47, .eyeSpacing: 0.52, .browToEye: 0.30, .noseProjection: 0.16,
    ]

    /// Sensitivities: how much each morph at weight 1 changes each measurement.
    public static let jacobian: [FaceMeasurement: [FaceMorph: Float]] = [
        .faceWidth: [.faceWidth: 0.30, .cheekboneWidth: 0.12, .jawWidth: 0.05],
        .faceLength: [.faceLength: 0.28, .chinLength: 0.10, .foreheadHeight: 0.06],
        .jawWidth: [.jawWidth: 0.30, .faceWidth: 0.10, .jawAngle: 0.06],
        .chinLength: [.chinLength: 0.18, .faceLength: 0.04],
        .noseWidth: [.noseWidth: 0.14],
        .noseLength: [.noseLength: 0.18, .faceLength: 0.03],
        .mouthWidth: [.mouthWidth: 0.18],
        .lipThickness: [.lipFullness: 0.10, .upperLipHeight: 0.03],
        .eyeWidth: [.eyeSize: 0.09],
        .eyeSpacing: [.eyeSpacing: 0.12, .eyeSize: -0.03],
        .browToEye: [.browHeight: 0.10],
        .noseProjection: [.noseBridge: 0.04, .noseTip: 0.03],
    ]

    public static func predict(_ w: [FaceMorph: Float]) -> [FaceMeasurement: Float] {
        var out = base
        for (m, row) in jacobian {
            for (morph, s) in row { out[m, default: 0] += s * (w[morph] ?? 0) }
        }
        return out
    }
}

public struct FaceFitResult: Sendable {
    public var weights: [FaceMorph: Float]
    public var residualRMS: Float
    public var usedMeasurements: Int
    public var isApproximation: Bool
    public var note: String
}

public enum FaceFitter {
    /// Solves (JᵀJ + λI) w = Jᵀ(m − base), then clamps weights to [−1, 1].
    public static func fit(_ m: FaceMeasurements, regularization lambda: Float = 0.001,
                           photoCount: Int = 1) -> FaceFitResult {
        let morphs = FaceMorph.allCases
        let rows = FaceMeasurement.allCases.filter { m.values[$0] != nil }
        let n = morphs.count
        var ata = [[Double]](repeating: [Double](repeating: 0, count: n), count: n)
        var atb = [Double](repeating: 0, count: n)
        for r in rows {
            let target = Double(m.values[r]! - (FaceMorphModel.base[r] ?? 0))
            let row = morphs.map { Double(FaceMorphModel.jacobian[r]?[$0] ?? 0) }
            for i in 0..<n where row[i] != 0 {
                atb[i] += row[i] * target
                for j in 0..<n where row[j] != 0 { ata[i][j] += row[i] * row[j] }
            }
        }
        for i in 0..<n { ata[i][i] += Double(lambda) }
        let solution = LinearAlgebra.solve(ata, atb) ?? [Double](repeating: 0, count: n)
        var weights: [FaceMorph: Float] = [:]
        for (i, morph) in morphs.enumerated() { weights[morph] = ELEMath.clamp(Float(solution[i]), -1, 1) }

        let pred = FaceMorphModel.predict(weights)
        var sq: Float = 0
        for r in rows { let d = (pred[r] ?? 0) - m.values[r]!; sq += d * d }
        let rms = rows.isEmpty ? 0 : (sq / Float(rows.count)).squareRoot()
        let approx = photoCount < 3 || m.values[.noseProjection] == nil
        let note = approx
            ? "Approximation from \(photoCount) photo(s): hidden facial depth and profile cannot be reliably determined."
            : "Fitted from \(photoCount) photos including a profile view."
        return FaceFitResult(weights: weights, residualRMS: rms, usedMeasurements: rows.count, isApproximation: approx, note: note)
    }
}

public enum LinearAlgebra {
    /// Gaussian elimination with partial pivoting. Returns nil for singular systems.
    public static func solve(_ a: [[Double]], _ b: [Double]) -> [Double]? {
        let n = b.count
        guard a.count == n else { return nil }
        var m = a
        var v = b
        for col in 0..<n {
            var pivot = col
            for r in (col + 1)..<max(n, col + 1) where abs(m[r][col]) > abs(m[pivot][col]) { pivot = r }
            guard abs(m[pivot][col]) > 1e-12 else { return nil }
            if pivot != col { m.swapAt(pivot, col); v.swapAt(pivot, col) }
            for r in (col + 1)..<max(n, col + 1) {
                let f = m[r][col] / m[col][col]
                if f == 0 { continue }
                for c in col..<n { m[r][c] -= f * m[col][c] }
                v[r] -= f * v[col]
            }
        }
        var x = [Double](repeating: 0, count: n)
        for r in stride(from: n - 1, through: 0, by: -1) {
            var s = v[r]
            for c in (r + 1)..<max(n, r + 1) { s -= m[r][c] * x[c] }
            x[r] = s / m[r][r]
        }
        return x
    }
}

/// Body proportion estimate from a full-body photo's 2D pose joints (app supplies
/// normalised joint distances). Produces BodyMorph weights and an approximate height.
public enum BodyFitter {
    public struct Input: Sendable {
        public var shoulderToHipRatio: Float?   // shoulder width / hip width
        public var legToTorsoRatio: Float?      // hip-to-ankle / neck-to-hip
        public var armToTorsoRatio: Float?      // shoulder-to-wrist / neck-to-hip
        public var knownHeightMeters: Float?
        public init(shoulderToHipRatio: Float? = nil, legToTorsoRatio: Float? = nil,
                    armToTorsoRatio: Float? = nil, knownHeightMeters: Float? = nil) {
            self.shoulderToHipRatio = shoulderToHipRatio; self.legToTorsoRatio = legToTorsoRatio
            self.armToTorsoRatio = armToTorsoRatio; self.knownHeightMeters = knownHeightMeters
        }
    }

    public static func fit(_ i: Input) -> (morphs: [BodyMorph: Float], height: Float?) {
        var w: [BodyMorph: Float] = [:]
        if let r = i.shoulderToHipRatio {
            // Average ≈ 1.25; ±0.25 maps to ±1.
            w[.shoulderWidth] = ELEMath.clamp((r - 1.25) / 0.25, -1, 1)
            w[.hipWidth] = ELEMath.clamp(-(r - 1.25) / 0.35, -1, 1)
        }
        if let r = i.legToTorsoRatio { w[.legLength] = ELEMath.clamp((r - 1.55) / 0.2, -1, 1) }
        if let r = i.armToTorsoRatio { w[.armLength] = ELEMath.clamp((r - 1.25) / 0.2, -1, 1) }
        return (w, i.knownHeightMeters)
    }
}
