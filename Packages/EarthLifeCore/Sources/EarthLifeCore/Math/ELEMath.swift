// ZMF EarthLife Engine — math utilities built on Apple SIMD.
import Foundation
import simd

public typealias Vec2 = SIMD2<Float>
public typealias Vec3 = SIMD3<Float>
public typealias Vec4 = SIMD4<Float>
public typealias Mat4 = simd_float4x4
public typealias Quat = simd_quatf

public enum ELEMath {
    public static func radians(_ degrees: Float) -> Float { degrees * .pi / 180 }
    public static func degrees(_ radians: Float) -> Float { radians * 180 / .pi }

    public static func clamp<T: Comparable>(_ v: T, _ lo: T, _ hi: T) -> T { min(max(v, lo), hi) }

    public static func lerp(_ a: Float, _ b: Float, _ t: Float) -> Float { a + (b - a) * t }

    public static func smoothstep(_ e0: Float, _ e1: Float, _ x: Float) -> Float {
        let t = clamp((x - e0) / (e1 - e0), 0, 1)
        return t * t * (3 - 2 * t)
    }

    /// Frame-rate independent exponential smoothing factor.
    public static func damp(_ sharpness: Float, _ dt: Float) -> Float { 1 - exp(-sharpness * dt) }

    /// Wraps an angle to (-pi, pi].
    public static func wrapAngle(_ a: Float) -> Float {
        var x = fmodf(a + .pi, 2 * .pi)
        if x < 0 { x += 2 * .pi }
        return x - .pi
    }
}

public extension Mat4 {
    static let identity = matrix_identity_float4x4

    init(translation t: Vec3) {
        self = matrix_identity_float4x4
        columns.3 = Vec4(t.x, t.y, t.z, 1)
    }

    init(scale s: Vec3) {
        self = Mat4(diagonal: Vec4(s.x, s.y, s.z, 1))
    }

    init(rotationY angle: Float) {
        let c = cos(angle), s = sin(angle)
        self = Mat4(columns: (Vec4(c, 0, -s, 0), Vec4(0, 1, 0, 0), Vec4(s, 0, c, 0), Vec4(0, 0, 0, 1)))
    }

    init(rotationX angle: Float) {
        let c = cos(angle), s = sin(angle)
        self = Mat4(columns: (Vec4(1, 0, 0, 0), Vec4(0, c, s, 0), Vec4(0, -s, c, 0), Vec4(0, 0, 0, 1)))
    }

    init(rotationZ angle: Float) {
        let c = cos(angle), s = sin(angle)
        self = Mat4(columns: (Vec4(c, s, 0, 0), Vec4(-s, c, 0, 0), Vec4(0, 0, 1, 0), Vec4(0, 0, 0, 1)))
    }

    init(quaternion q: Quat) { self = Mat4(q) }

    /// Right-handed perspective projection with reverse-Z-free [0,1] depth (Metal convention).
    static func perspective(fovyRadians fovy: Float, aspect: Float, near: Float, far: Float) -> Mat4 {
        let ys = 1 / tan(fovy * 0.5)
        let xs = ys / aspect
        let zs = far / (near - far)
        return Mat4(columns: (Vec4(xs, 0, 0, 0),
                              Vec4(0, ys, 0, 0),
                              Vec4(0, 0, zs, -1),
                              Vec4(0, 0, zs * near, 0)))
    }

    static func orthographic(left: Float, right: Float, bottom: Float, top: Float, near: Float, far: Float) -> Mat4 {
        let sx = 2 / (right - left), sy = 2 / (top - bottom), sz = 1 / (near - far)
        let tx = (left + right) / (left - right), ty = (top + bottom) / (bottom - top), tz = near / (near - far)
        return Mat4(columns: (Vec4(sx, 0, 0, 0), Vec4(0, sy, 0, 0), Vec4(0, 0, sz, 0), Vec4(tx, ty, tz, 1)))
    }

    /// Right-handed look-at view matrix.
    static func lookAt(eye: Vec3, target: Vec3, up: Vec3) -> Mat4 {
        let z = simd_normalize(eye - target)
        var x = simd_cross(up, z)
        if simd_length_squared(x) < 1e-8 { x = simd_cross(Vec3(0, 0, 1), z) }
        x = simd_normalize(x)
        let y = simd_cross(z, x)
        return Mat4(columns: (Vec4(x.x, y.x, z.x, 0),
                              Vec4(x.y, y.y, z.y, 0),
                              Vec4(x.z, y.z, z.z, 0),
                              Vec4(-simd_dot(x, eye), -simd_dot(y, eye), -simd_dot(z, eye), 1)))
    }

    var translation: Vec3 { Vec3(columns.3.x, columns.3.y, columns.3.z) }

    func transformPoint(_ p: Vec3) -> Vec3 {
        let r = self * Vec4(p.x, p.y, p.z, 1)
        return Vec3(r.x, r.y, r.z) / (r.w == 0 ? 1 : r.w)
    }

    func transformDirection(_ d: Vec3) -> Vec3 {
        let r = self * Vec4(d.x, d.y, d.z, 0)
        return Vec3(r.x, r.y, r.z)
    }

    /// Upper-left 3x3 inverse transpose packed in a 4x4, for normals.
    var normalMatrix: Mat4 {
        let m = simd_float3x3(Vec3(columns.0.x, columns.0.y, columns.0.z),
                              Vec3(columns.1.x, columns.1.y, columns.1.z),
                              Vec3(columns.2.x, columns.2.y, columns.2.z))
        let n = m.inverse.transpose
        return Mat4(columns: (Vec4(n.columns.0, 0), Vec4(n.columns.1, 0), Vec4(n.columns.2, 0), Vec4(0, 0, 0, 1)))
    }
}

/// Axis-aligned bounding box.
public struct AABB: Codable, Equatable, Sendable {
    public var min: Vec3
    public var max: Vec3

    public init(min: Vec3, max: Vec3) { self.min = min; self.max = max }

    public static let empty = AABB(min: Vec3(repeating: .greatestFiniteMagnitude),
                                   max: Vec3(repeating: -.greatestFiniteMagnitude))

    public var isEmpty: Bool { min.x > max.x || min.y > max.y || min.z > max.z }
    public var center: Vec3 { (min + max) * 0.5 }
    public var extents: Vec3 { (max - min) * 0.5 }

    public mutating func expand(_ p: Vec3) {
        min = simd_min(min, p)
        max = simd_max(max, p)
    }

    public mutating func expand(_ b: AABB) {
        guard !b.isEmpty else { return }
        min = simd_min(min, b.min)
        max = simd_max(max, b.max)
    }

    public func intersects(_ o: AABB) -> Bool {
        !(o.min.x > max.x || o.max.x < min.x || o.min.y > max.y || o.max.y < min.y || o.min.z > max.z || o.max.z < min.z)
    }

    public func contains(_ p: Vec3) -> Bool {
        p.x >= min.x && p.x <= max.x && p.y >= min.y && p.y <= max.y && p.z >= min.z && p.z <= max.z
    }

    public func translated(_ d: Vec3) -> AABB { AABB(min: min + d, max: max + d) }

    public func transformed(_ m: Mat4) -> AABB {
        var out = AABB.empty
        for i in 0..<8 {
            let c = Vec3(i & 1 == 0 ? min.x : max.x, i & 2 == 0 ? min.y : max.y, i & 4 == 0 ? min.z : max.z)
            out.expand(m.transformPoint(c))
        }
        return out
    }
}

/// View frustum extracted from a view-projection matrix (Metal clip space, z in [0,1]).
public struct Frustum: Sendable {
    /// Planes as (a,b,c,d); a point is inside when dot(abc, p) + d >= 0.
    public var planes: [Vec4]

    public init(viewProjection m: Mat4) {
        let r0 = Vec4(m.columns.0.x, m.columns.1.x, m.columns.2.x, m.columns.3.x)
        let r1 = Vec4(m.columns.0.y, m.columns.1.y, m.columns.2.y, m.columns.3.y)
        let r2 = Vec4(m.columns.0.z, m.columns.1.z, m.columns.2.z, m.columns.3.z)
        let r3 = Vec4(m.columns.0.w, m.columns.1.w, m.columns.2.w, m.columns.3.w)
        let raw = [r3 + r0, r3 - r0, r3 + r1, r3 - r1, r2, r3 - r2]
        planes = raw.map { p in
            let len = simd_length(Vec3(p.x, p.y, p.z))
            return len > 0 ? p / len : p
        }
    }

    public func contains(_ box: AABB) -> Bool {
        for p in planes {
            let v = Vec3(p.x >= 0 ? box.max.x : box.min.x,
                         p.y >= 0 ? box.max.y : box.min.y,
                         p.z >= 0 ? box.max.z : box.min.z)
            if p.x * v.x + p.y * v.y + p.z * v.z + p.w < 0 { return false }
        }
        return true
    }

    public func contains(sphereCenter c: Vec3, radius: Float) -> Bool {
        for p in planes where p.x * c.x + p.y * c.y + p.z * c.z + p.w < -radius { return false }
        return true
    }

    /// Flattened plane array (24 floats) for the native batch culler.
    public var flattened: [Float] { planes.flatMap { [$0.x, $0.y, $0.z, $0.w] } }
}

public struct Ray: Sendable {
    public var origin: Vec3
    public var direction: Vec3
    public init(origin: Vec3, direction: Vec3) { self.origin = origin; self.direction = simd_normalize(direction) }

    /// Slab test. Returns entry distance or nil.
    public func intersect(_ box: AABB) -> Float? {
        var tmin: Float = 0, tmax = Float.greatestFiniteMagnitude
        for i in 0..<3 {
            let o = origin[i], d = direction[i]
            if abs(d) < 1e-8 {
                if o < box.min[i] || o > box.max[i] { return nil }
            } else {
                var t1 = (box.min[i] - o) / d, t2 = (box.max[i] - o) / d
                if t1 > t2 { swap(&t1, &t2) }
                tmin = Swift.max(tmin, t1)
                tmax = Swift.min(tmax, t2)
                if tmin > tmax { return nil }
            }
        }
        return tmin
    }

    /// Intersection with the horizontal plane y = h.
    public func intersectGround(height h: Float = 0) -> Vec3? {
        guard abs(direction.y) > 1e-6 else { return nil }
        let t = (h - origin.y) / direction.y
        return t >= 0 ? origin + direction * t : nil
    }
}

/// Deterministic, seedable random generator (SplitMix64) for reproducible procedural content.
public struct SeededRandom: RandomNumberGenerator, Sendable {
    private var state: UInt64
    public init(seed: UInt64) { state = seed &+ 0x9E3779B97F4A7C15 }
    public mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
    public mutating func nextFloat() -> Float { Float(next() >> 40) / Float(1 << 24) }
    public mutating func range(_ lo: Float, _ hi: Float) -> Float { lo + (hi - lo) * nextFloat() }
}

/// Stable string hash (FNV-1a 64) — Swift's Hasher is randomized per launch.
public func stableHash(_ s: String) -> UInt64 {
    var h: UInt64 = 0xcbf29ce484222325
    for b in s.utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
    return h
}
