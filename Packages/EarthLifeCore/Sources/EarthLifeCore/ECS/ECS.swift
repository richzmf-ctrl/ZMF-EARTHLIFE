// ZMF EarthLife Engine — Entity Component System.
// Sparse-set component storage: O(1) add/remove/lookup with densely packed
// iteration. Systems run in a fixed, explicit order each tick.
import Foundation
import simd

public struct Entity: Hashable, Codable, Sendable, CustomStringConvertible {
    public let index: UInt32
    public let generation: UInt32
    public var description: String { "Entity(\(index):\(generation))" }
}

public protocol Component {}

/// Type-erased storage so the registry can remove all components of an entity.
protocol AnyComponentStorage: AnyObject {
    func remove(_ e: Entity)
    var count: Int { get }
}

public final class ComponentStorage<C: Component>: AnyComponentStorage {
    fileprivate(set) var dense: [C] = []
    fileprivate(set) var entities: [Entity] = []
    private var sparse: [UInt32: Int] = [:]

    public var count: Int { dense.count }

    func set(_ c: C, for e: Entity) {
        if let i = sparse[e.index], entities[i] == e {
            dense[i] = c
        } else {
            sparse[e.index] = dense.count
            dense.append(c)
            entities.append(e)
        }
    }

    func get(_ e: Entity) -> C? {
        guard let i = sparse[e.index], entities[i] == e else { return nil }
        return dense[i]
    }

    func modify(_ e: Entity, _ body: (inout C) -> Void) -> Bool {
        guard let i = sparse[e.index], entities[i] == e else { return false }
        body(&dense[i])
        return true
    }

    func remove(_ e: Entity) {
        guard let i = sparse[e.index], entities[i] == e else { return }
        let last = dense.count - 1
        if i != last {
            dense[i] = dense[last]
            entities[i] = entities[last]
            sparse[entities[i].index] = i
        }
        dense.removeLast()
        entities.removeLast()
        sparse[e.index] = nil
    }
}

public protocol GameSystem: AnyObject {
    var name: String { get }
    func update(world: EntityRegistry, dt: Float)
}

public final class EntityRegistry {
    private var generations: [UInt32] = []
    private var freeList: [UInt32] = []
    private var storages: [ObjectIdentifier: AnyComponentStorage] = [:]
    public private(set) var aliveCount = 0
    private var systems: [GameSystem] = []
    public private(set) var systemTimings: [String: Double] = [:]

    public init() {}

    @discardableResult
    public func create() -> Entity {
        aliveCount += 1
        if let idx = freeList.popLast() {
            return Entity(index: idx, generation: generations[Int(idx)])
        }
        generations.append(0)
        return Entity(index: UInt32(generations.count - 1), generation: 0)
    }

    public func isAlive(_ e: Entity) -> Bool {
        Int(e.index) < generations.count && generations[Int(e.index)] == e.generation
    }

    public func destroy(_ e: Entity) {
        guard isAlive(e) else { return }
        for s in storages.values { s.remove(e) }
        generations[Int(e.index)] &+= 1
        freeList.append(e.index)
        aliveCount -= 1
    }

    private func storage<C: Component>(_ type: C.Type) -> ComponentStorage<C> {
        let key = ObjectIdentifier(type)
        if let s = storages[key] as? ComponentStorage<C> { return s }
        let s = ComponentStorage<C>()
        storages[key] = s
        return s
    }

    public func add<C: Component>(_ c: C, to e: Entity) {
        precondition(isAlive(e), "add component to dead entity")
        storage(C.self).set(c, for: e)
    }

    public func get<C: Component>(_ type: C.Type, _ e: Entity) -> C? { storage(type).get(e) }

    public func has<C: Component>(_ type: C.Type, _ e: Entity) -> Bool { storage(type).get(e) != nil }

    @discardableResult
    public func modify<C: Component>(_ type: C.Type, _ e: Entity, _ body: (inout C) -> Void) -> Bool {
        storage(type).modify(e, body)
    }

    public func remove<C: Component>(_ type: C.Type, from e: Entity) { storage(type).remove(e) }

    public func count<C: Component>(_ type: C.Type) -> Int { storage(type).count }

    /// Iterates all entities with component C, allowing in-place mutation.
    public func each<C: Component>(_ type: C.Type, _ body: (Entity, inout C) -> Void) {
        let s = storage(type)
        var i = 0
        while i < s.dense.count {
            let e = s.entities[i]
            var c = s.dense[i]
            body(e, &c)
            if i < s.dense.count, s.entities[i] == e { s.set(c, for: e) }
            i += 1
        }
    }

    /// Entities having both components (iterates the smaller set).
    public func query<A: Component, B: Component>(_ a: A.Type, _ b: B.Type) -> [Entity] {
        let sa = storage(a), sb = storage(b)
        if sa.count <= sb.count {
            return sa.entities.filter { sb.get($0) != nil }
        }
        return sb.entities.filter { sa.get($0) != nil }
    }

    public func entities<C: Component>(with type: C.Type) -> [Entity] { storage(type).entities }

    // MARK: Systems

    public func addSystem(_ s: GameSystem) { systems.append(s) }

    public func update(dt: Float) {
        for s in systems {
            let t0 = CFAbsoluteTimeGetCurrent()
            s.update(world: self, dt: dt)
            systemTimings[s.name] = (CFAbsoluteTimeGetCurrent() - t0) * 1000
        }
    }
}

// MARK: - Core components

public struct TransformComponent: Component, Codable, Sendable {
    public var position: Vec3
    public var yaw: Float
    public var scale: Vec3
    public init(position: Vec3 = .zero, yaw: Float = 0, scale: Vec3 = Vec3(repeating: 1)) {
        self.position = position; self.yaw = yaw; self.scale = scale
    }
    public var matrix: Mat4 { Mat4(translation: position) * Mat4(rotationY: yaw) * Mat4(scale: scale) }
    public var forward: Vec3 { Vec3(-sin(yaw), 0, -cos(yaw)) }
}

public struct VelocityComponent: Component, Sendable {
    public var linear: Vec3 = .zero
    public init(linear: Vec3 = .zero) { self.linear = linear }
}

public struct NameComponent: Component, Sendable {
    public var name: String
    public init(_ name: String) { self.name = name }
}

/// Links an entity to a persistent citizen record in the life simulation.
public struct CitizenLink: Component, Sendable {
    public var citizenID: UUID
    public init(_ id: UUID) { citizenID = id }
}

/// Render handle resolved by the platform renderer.
public struct RenderableComponent: Component, Sendable {
    public var meshKey: String
    public var materialKey: String
    public var localBounds: AABB
    public var castsShadow: Bool
    public var visible: Bool = true
    public init(meshKey: String, materialKey: String, localBounds: AABB, castsShadow: Bool = true) {
        self.meshKey = meshKey; self.materialKey = materialKey; self.localBounds = localBounds; self.castsShadow = castsShadow
    }
}

/// Simple movement system integrating velocity into transform (non-character bodies).
public final class VelocityIntegrationSystem: GameSystem {
    public let name = "VelocityIntegration"
    public init() {}
    public func update(world: EntityRegistry, dt: Float) {
        for e in world.query(TransformComponent.self, VelocityComponent.self) {
            guard let v = world.get(VelocityComponent.self, e) else { continue }
            world.modify(TransformComponent.self, e) { $0.position += v.linear * dt }
        }
    }
}
