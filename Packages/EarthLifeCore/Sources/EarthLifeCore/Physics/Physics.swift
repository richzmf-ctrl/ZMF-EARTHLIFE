// ZMF EarthLife Engine — collision detection, character physics, gravity, vehicles.
import Foundation
import simd

public enum StaticCollider: Sendable {
    /// Axis-aligned box (furniture, walls, kerbs, interior props).
    case box(AABB)
    /// Vertical prism from a 2D footprint in the XZ plane (buildings).
    case prism(footprint: [Vec2], minY: Float, maxY: Float)

    public var bounds: AABB {
        switch self {
        case .box(let b): return b
        case .prism(let fp, let minY, let maxY):
            var b = AABB.empty
            for p in fp { b.expand(Vec3(p.x, minY, p.y)); b.expand(Vec3(p.x, maxY, p.y)) }
            return b
        }
    }
}

public struct ColliderHandle: Hashable, Sendable { public let id: Int }

/// Static collision world with a uniform spatial hash in the XZ plane.
public final class CollisionWorld {
    public let cellSize: Float
    private var colliders: [Int: StaticCollider] = [:]
    private var cells: [SIMD2<Int32>: [Int]] = [:]
    private var nextID = 0
    /// Terrain height callback (metres). Defaults to flat ground at y = 0.
    public var terrainHeight: (Float, Float) -> Float = { _, _ in 0 }

    public init(cellSize: Float = 16) { self.cellSize = cellSize }

    public var count: Int { colliders.count }

    private func cellRange(_ b: AABB) -> (SIMD2<Int32>, SIMD2<Int32>) {
        (SIMD2(Int32(floor(b.min.x / cellSize)), Int32(floor(b.min.z / cellSize))),
         SIMD2(Int32(floor(b.max.x / cellSize)), Int32(floor(b.max.z / cellSize))))
    }

    @discardableResult
    public func add(_ c: StaticCollider) -> ColliderHandle {
        let id = nextID; nextID += 1
        colliders[id] = c
        let (lo, hi) = cellRange(c.bounds)
        for x in lo.x...hi.x { for z in lo.y...hi.y { cells[SIMD2(x, z), default: []].append(id) } }
        return ColliderHandle(id: id)
    }

    public func remove(_ h: ColliderHandle) {
        guard let c = colliders.removeValue(forKey: h.id) else { return }
        let (lo, hi) = cellRange(c.bounds)
        for x in lo.x...hi.x { for z in lo.y...hi.y { cells[SIMD2(x, z)]?.removeAll { $0 == h.id } } }
    }

    public func query(_ region: AABB) -> [StaticCollider] {
        let (lo, hi) = cellRange(region)
        var seen = Set<Int>()
        var out: [StaticCollider] = []
        for x in lo.x...hi.x {
            for z in lo.y...hi.y {
                guard let ids = cells[SIMD2(x, z)] else { continue }
                for id in ids where !seen.contains(id) {
                    seen.insert(id)
                    if let c = colliders[id], c.bounds.intersects(region) { out.append(c) }
                }
            }
        }
        return out
    }

    /// Highest walkable surface at (x,z) not above `maxY`.
    public func groundHeight(x: Float, z: Float, maxY: Float) -> Float {
        var h = terrainHeight(x, z)
        let probe = AABB(min: Vec3(x - 0.01, -10_000, z - 0.01), max: Vec3(x + 0.01, maxY, z + 0.01))
        for c in query(probe) {
            switch c {
            case .box(let b):
                if x >= b.min.x && x <= b.max.x && z >= b.min.z && z <= b.max.z && b.max.y <= maxY { h = max(h, b.max.y) }
            case .prism(let fp, _, let maxY2):
                if maxY2 <= maxY && Geometry2D.pointInPolygon(Vec2(x, z), fp) { h = max(h, maxY2) }
            }
        }
        return h
    }

    /// Ray cast against all colliders (boxes exact, prisms by bounds). Returns distance.
    public func raycast(_ ray: Ray, maxDistance: Float) -> Float? {
        let end = ray.origin + ray.direction * maxDistance
        var region = AABB.empty
        region.expand(ray.origin); region.expand(end)
        var best: Float?
        for c in query(region) {
            if let t = ray.intersect(c.bounds), t <= maxDistance, t < (best ?? .greatestFiniteMagnitude) { best = t }
        }
        return best
    }

    /// Pushes a vertical cylinder (circle in XZ spanning [feetY, feetY+height]) out of all colliders.
    public func resolveCylinder(center: inout Vec2, radius: Float, feetY: Float, height: Float, stepHeight: Float) -> Bool {
        let region = AABB(min: Vec3(center.x - radius - 0.1, feetY, center.y - radius - 0.1),
                          max: Vec3(center.x + radius + 0.1, feetY + height, center.y + radius + 0.1))
        var collided = false
        for c in query(region) {
            switch c {
            case .box(let b):
                // Ignore boxes we can step onto or that are entirely above/below us.
                if b.max.y <= feetY + stepHeight || b.min.y >= feetY + height { continue }
                let closest = Vec2(ELEMath.clamp(center.x, b.min.x, b.max.x), ELEMath.clamp(center.y, b.min.z, b.max.z))
                var d = center - closest
                let dist = simd_length(d)
                if dist < radius {
                    collided = true
                    if dist > 1e-5 {
                        center = closest + d / dist * radius
                    } else {
                        // Centre inside the box: push out along the smallest penetration axis.
                        let pushes: [(Float, Vec2)] = [
                            (center.x - b.min.x, Vec2(-1, 0)), (b.max.x - center.x, Vec2(1, 0)),
                            (center.y - b.min.z, Vec2(0, -1)), (b.max.z - center.y, Vec2(0, 1))]
                        let m = pushes.min { $0.0 < $1.0 }!
                        d = m.1
                        center += d * (m.0 + radius)
                    }
                }
            case .prism(let fp, let minY, let maxY):
                if maxY <= feetY + stepHeight || minY >= feetY + height { continue }
                if let push = Geometry2D.circlePolygonPush(center: center, radius: radius, polygon: fp) {
                    center += push
                    collided = true
                }
            }
        }
        return collided
    }
}

public enum Geometry2D {
    public static func pointInPolygon(_ p: Vec2, _ poly: [Vec2]) -> Bool {
        var inside = false
        var j = poly.count - 1
        for i in 0..<poly.count {
            let a = poly[i], b = poly[j]
            if (a.y > p.y) != (b.y > p.y), p.x < (b.x - a.x) * (p.y - a.y) / (b.y - a.y + 1e-20) + a.x {
                inside.toggle()
            }
            j = i
        }
        return inside
    }

    public static func closestPointOnSegment(_ p: Vec2, _ a: Vec2, _ b: Vec2) -> Vec2 {
        let ab = b - a
        let len2 = simd_length_squared(ab)
        guard len2 > 1e-12 else { return a }
        let t = ELEMath.clamp(simd_dot(p - a, ab) / len2, 0, 1)
        return a + ab * t
    }

    /// Minimal translation pushing a circle out of a polygon, or nil if not overlapping.
    public static func circlePolygonPush(center: Vec2, radius: Float, polygon: [Vec2]) -> Vec2? {
        guard polygon.count >= 3 else { return nil }
        var bestDist = Float.greatestFiniteMagnitude
        var bestPoint = center
        var j = polygon.count - 1
        for i in 0..<polygon.count {
            let q = closestPointOnSegment(center, polygon[j], polygon[i])
            let d = simd_distance(center, q)
            if d < bestDist { bestDist = d; bestPoint = q }
            j = i
        }
        let inside = pointInPolygon(center, polygon)
        if inside {
            let dir = bestDist > 1e-6 ? (bestPoint - center) / bestDist : Vec2(1, 0)
            return dir * (bestDist + radius)
        }
        if bestDist < radius {
            let dir = (center - bestPoint) / max(bestDist, 1e-6)
            return dir * (radius - bestDist)
        }
        return nil
    }

    public static func signedArea(_ poly: [Vec2]) -> Float {
        var a: Float = 0
        var j = poly.count - 1
        for i in 0..<poly.count { a += poly[j].x * poly[i].y - poly[i].x * poly[j].y; j = i }
        return a * 0.5
    }

    public static func centroid(_ poly: [Vec2]) -> Vec2 {
        guard !poly.isEmpty else { return .zero }
        return poly.reduce(Vec2.zero, +) / Float(poly.count)
    }
}

// MARK: - Character controller

public struct CharacterBody: Component, Codable, Sendable {
    public var radius: Float = 0.3
    public var height: Float = 1.8
    public var stepHeight: Float = 0.4
    public var walkSpeed: Float = 1.4      // m/s, typical adult walking pace
    public var runSpeed: Float = 4.2
    public var jumpSpeed: Float = 4.0
    public var verticalVelocity: Float = 0
    public var horizontalVelocity: Vec2 = .zero
    public var grounded = true
    /// Desired planar velocity set by input or AI each frame.
    public var desiredVelocity: Vec2 = .zero
    public var wantsJump = false
    public init() {}
}

public enum Gravity { public static let g: Float = -9.80665 }

public enum CharacterMotor {
    public static let acceleration: Float = 12
    public static let airControl: Float = 0.3

    /// Advances one character. Position is feet position in world metres.
    public static func step(position: inout Vec3, body: inout CharacterBody, dt: Float, world: CollisionWorld) {
        let accel = body.grounded ? acceleration : acceleration * airControl
        body.horizontalVelocity += (body.desiredVelocity - body.horizontalVelocity) * ELEMath.damp(accel, dt)

        if body.grounded && body.wantsJump {
            body.verticalVelocity = body.jumpSpeed
            body.grounded = false
        }
        body.wantsJump = false

        // Horizontal move with sub-stepping to avoid tunnelling through thin walls.
        let travel = body.horizontalVelocity * dt
        let steps = max(1, Int(ceil(simd_length(travel) / (body.radius * 0.5))))
        var c = Vec2(position.x, position.z)
        for _ in 0..<steps {
            c += travel / Float(steps)
            _ = world.resolveCylinder(center: &c, radius: body.radius, feetY: position.y, height: body.height, stepHeight: body.stepHeight)
        }
        position.x = c.x
        position.z = c.y

        // Vertical: gravity, ground snap, step-up.
        body.verticalVelocity += Gravity.g * dt
        var newY = position.y + body.verticalVelocity * dt
        let ground = world.groundHeight(x: position.x, z: position.z, maxY: position.y + body.stepHeight)
        if newY <= ground {
            newY = ground
            body.verticalVelocity = 0
            body.grounded = true
        } else if body.grounded && body.verticalVelocity <= 0 && position.y - ground <= body.stepHeight {
            // Stick to stairs/kerbs when walking down.
            newY = ground
            body.verticalVelocity = 0
        } else {
            body.grounded = false
        }
        position.y = newY
    }
}

public final class CharacterPhysicsSystem: GameSystem {
    public let name = "CharacterPhysics"
    public let collision: CollisionWorld
    public init(collision: CollisionWorld) { self.collision = collision }
    public func update(world: EntityRegistry, dt: Float) {
        for e in world.query(TransformComponent.self, CharacterBody.self) {
            guard var t = world.get(TransformComponent.self, e), var b = world.get(CharacterBody.self, e) else { continue }
            CharacterMotor.step(position: &t.position, body: &b, dt: dt, world: collision)
            if simd_length(b.desiredVelocity) > 0.05 {
                let targetYaw = atan2(-b.desiredVelocity.x, -b.desiredVelocity.y)
                t.yaw += ELEMath.wrapAngle(targetYaw - t.yaw) * ELEMath.damp(10, dt)
            }
            world.add(t, to: e)
            world.add(b, to: e)
        }
    }
}

// MARK: - Vehicles

/// Kinematic bicycle-model car: adequate for city traffic speeds.
public struct VehicleBody: Component, Codable, Sendable {
    public var wheelBase: Float = 2.7
    public var maxSteer: Float = 0.6
    public var maxSpeed: Float = 13.9          // 50 km/h urban limit
    public var engineAccel: Float = 3.0
    public var brakeDecel: Float = 7.0
    public var drag: Float = 0.25
    public var speed: Float = 0
    public var steer: Float = 0
    // Inputs
    public var throttle: Float = 0   // -1..1 (negative = reverse)
    public var brake: Float = 0      // 0..1
    public var steering: Float = 0   // -1..1
    public init() {}
}

public enum VehicleDynamics {
    public static func step(transform: inout TransformComponent, body: inout VehicleBody, dt: Float, world: CollisionWorld?) {
        body.steer += (body.steering * body.maxSteer - body.steer) * ELEMath.damp(6, dt)
        var a = body.throttle * body.engineAccel - body.drag * body.speed
        if body.brake > 0 && body.speed != 0 { a -= body.brake * body.brakeDecel * (body.speed > 0 ? 1 : -1) }
        let newSpeed = body.speed + a * dt
        // Brakes stop the car; they never reverse its direction.
        if body.brake > 0 && (newSpeed * body.speed <= 0 || abs(newSpeed) < 0.05) && body.throttle <= 0 {
            body.speed = 0
        } else {
            body.speed = newSpeed
        }
        body.speed = ELEMath.clamp(body.speed, -body.maxSpeed * 0.3, body.maxSpeed)
        let yawRate = body.speed / body.wheelBase * tan(body.steer)
        transform.yaw += yawRate * dt
        let prev = transform.position
        transform.position += transform.forward * body.speed * dt
        if let w = world {
            var c = Vec2(transform.position.x, transform.position.z)
            if w.resolveCylinder(center: &c, radius: 1.0, feetY: transform.position.y, height: 1.5, stepHeight: 0.2) {
                transform.position = prev
                body.speed = 0
            }
        }
    }
}
