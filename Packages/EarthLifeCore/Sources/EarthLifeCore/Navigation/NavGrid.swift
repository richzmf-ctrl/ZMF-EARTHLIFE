// ZMF EarthLife Engine — pathfinding on walkable navigation grids.
// The heavy search runs in the C++ native core (ELENative).
import Foundation
import simd
import ELENative

public enum NavCost: UInt8 {
    case blocked = 0
    case sidewalk = 1
    case plaza = 2        // parks and plazas
    case crossing = 3
    case road = 12        // walkable but strongly discouraged (jaywalking)
}

/// A 2D walkable grid covering an XZ rectangle of the world.
public final class NavGrid {
    public let width: Int32
    public let height: Int32
    public let cellSize: Float
    public let originX: Float
    public let originZ: Float
    public private(set) var cells: [UInt8]

    public init(originX: Float, originZ: Float, sizeX: Float, sizeZ: Float, cellSize: Float = 1, fill: UInt8 = 1) {
        self.cellSize = cellSize
        self.originX = originX
        self.originZ = originZ
        width = Int32(ceil(sizeX / cellSize))
        height = Int32(ceil(sizeZ / cellSize))
        cells = [UInt8](repeating: fill, count: Int(width * height))
    }

    public func cell(for p: Vec3) -> SIMD2<Int32> {
        SIMD2(Int32(floor((p.x - originX) / cellSize)), Int32(floor((p.z - originZ) / cellSize)))
    }

    public func center(of c: SIMD2<Int32>) -> Vec3 {
        Vec3(originX + (Float(c.x) + 0.5) * cellSize, 0, originZ + (Float(c.y) + 0.5) * cellSize)
    }

    public func inBounds(_ c: SIMD2<Int32>) -> Bool { c.x >= 0 && c.y >= 0 && c.x < width && c.y < height }

    public func cost(at c: SIMD2<Int32>) -> UInt8 { inBounds(c) ? cells[Int(c.y * width + c.x)] : 0 }

    public func set(_ c: SIMD2<Int32>, _ v: UInt8) { if inBounds(c) { cells[Int(c.y * width + c.x)] = v } }

    public func rasterize(polygon: [Vec2], value: UInt8) {
        let flat = polygon.flatMap { [$0.x, $0.y] }
        cells.withUnsafeMutableBufferPointer { g in
            flat.withUnsafeBufferPointer { p in
                ele_grid_rasterize_polygon(g.baseAddress, width, height, p.baseAddress, Int32(polygon.count),
                                           originX, originZ, cellSize, value)
            }
        }
    }

    public func rasterize(polyline: [Vec2], radius: Float, value: UInt8) {
        let flat = polyline.flatMap { [$0.x, $0.y] }
        cells.withUnsafeMutableBufferPointer { g in
            flat.withUnsafeBufferPointer { p in
                ele_grid_rasterize_polyline(g.baseAddress, width, height, p.baseAddress, Int32(polyline.count),
                                            radius, originX, originZ, cellSize, value)
            }
        }
    }

    /// Nearest walkable cell to `c` within `maxRadius` cells (spiral search).
    public func nearestWalkable(_ c: SIMD2<Int32>, maxRadius: Int32 = 12) -> SIMD2<Int32>? {
        if cost(at: c) != 0 { return c }
        for r in 1...maxRadius {
            for dx in -r...r {
                for dz in -r...r where abs(dx) == r || abs(dz) == r {
                    let n = SIMD2(c.x + dx, c.y + dz)
                    if cost(at: n) != 0 { return n }
                }
            }
        }
        return nil
    }

    /// Finds a smoothed path of world-space waypoints (y = 0) or nil.
    public func findPath(from a: Vec3, to b: Vec3) -> [Vec3]? {
        guard let s = nearestWalkable(cell(for: a)), let g = nearestWalkable(cell(for: b)) else { return nil }
        let maxCells = Int32(min(Int(width * height), 200_000))
        var raw = [Int32](repeating: 0, count: Int(maxCells) * 2)
        let n: Int32 = cells.withUnsafeBufferPointer { gp in
            raw.withUnsafeMutableBufferPointer { rp in
                ele_grid_astar(gp.baseAddress, width, height, s.x, s.y, g.x, g.y, rp.baseAddress, maxCells)
            }
        }
        guard n > 0 else { return nil }
        var smooth = [Int32](repeating: 0, count: Int(n) * 2)
        let m: Int32 = cells.withUnsafeBufferPointer { gp in
            raw.withUnsafeBufferPointer { rp in
                smooth.withUnsafeMutableBufferPointer { sp in
                    ele_grid_smooth_path(gp.baseAddress, width, height, rp.baseAddress, n, sp.baseAddress, n)
                }
            }
        }
        var out: [Vec3] = []
        out.reserveCapacity(Int(m))
        for i in 0..<Int(m) { out.append(center(of: SIMD2(smooth[i * 2], smooth[i * 2 + 1]))) }
        if let last = out.indices.last { out[last] = Vec3(b.x, 0, b.z) }
        return out
    }
}

/// Follows a waypoint list, producing a desired planar velocity.
public struct PathFollower: Component, Sendable {
    public var waypoints: [Vec3] = []
    public var index = 0
    public var speed: Float = 1.4
    public var arriveRadius: Float = 0.35
    public init() {}

    public var finished: Bool { index >= waypoints.count }

    public mutating func setPath(_ p: [Vec3], speed: Float) {
        waypoints = p; index = 0; self.speed = speed
    }

    public mutating func desiredVelocity(from position: Vec3) -> Vec2 {
        while index < waypoints.count {
            let w = waypoints[index]
            let d = Vec2(w.x - position.x, w.z - position.z)
            let dist = simd_length(d)
            if dist < arriveRadius { index += 1; continue }
            // Slow down on final approach.
            let isLast = index == waypoints.count - 1
            let s = isLast ? min(speed, dist * 1.5) : speed
            return d / dist * s
        }
        return .zero
    }
}

public final class PathFollowSystem: GameSystem {
    public let name = "PathFollow"
    public init() {}
    public func update(world: EntityRegistry, dt: Float) {
        for e in world.query(PathFollower.self, CharacterBody.self) {
            guard let t = world.get(TransformComponent.self, e) else { continue }
            var v = Vec2.zero
            world.modify(PathFollower.self, e) { v = $0.desiredVelocity(from: t.position) }
            world.modify(CharacterBody.self, e) { $0.desiredVelocity = v }
        }
    }
}
