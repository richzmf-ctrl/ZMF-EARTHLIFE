// Earth master template and parallel saves.
//
// * The base geography (region packs) is an immutable master template shared by all saves.
// * Each Earth save stores only its delta: citizens, households, modified lots, clock,
//   events, family tree. Cloning a save copies only this small delta (copy-on-write
//   with respect to geography), so saves are fully independent.
// * Writes are atomic with a rolling backup; loading falls back to the backup if the
//   primary file is corrupt (save-file recovery).
import Foundation
import simd

public struct EarthMasterTemplate: Codable, Equatable, Sendable {
    public struct PackRef: Codable, Equatable, Hashable, Sendable {
        public var regionID: String
        public var fileName: String
        public var contentHash: UInt64
        public var isProcedural: Bool
    }
    public var templateVersion: String = "0.1.0"
    public var packs: [PackRef]
    public init(packs: [PackRef]) { self.packs = packs }

    public static func hash(of data: Data) -> UInt64 {
        var h: UInt64 = 0xcbf29ce484222325
        data.withUnsafeBytes { buf in for b in buf { h = (h ^ UInt64(b)) &* 0x100000001b3 } }
        return h
    }
}

public struct WorldDelta: Codable, Equatable, Sendable {
    public var citizens: [Citizen] = []
    public var households: [Household] = []
    public var modifiedLots: [String: InteriorLot] = [:]
    public var clock: GameClock
    public var events: EventCalendar = EventCalendar()
    public var familyTree = FamilyTree()
    public var activeHouseholdID: UUID?
    public var selectedCitizenID: UUID?
    public var playerPosition: Vec3?
    public var ownedFurnitureIDs: [String] = []
    public init(clock: GameClock) { self.clock = clock }
}

public struct EarthSave: Codable, Identifiable, Equatable, Sendable {
    public static let formatVersion = 1
    public var formatVersion = EarthSave.formatVersion
    public var id: UUID
    public var name: String
    public var createdAt: Date
    public var modifiedAt: Date
    public var clonedFrom: UUID?
    public var isExperimental: Bool
    public var template: EarthMasterTemplate
    public var delta: WorldDelta

    public init(id: UUID = UUID(), name: String, template: EarthMasterTemplate, clock: GameClock, experimental: Bool = false) {
        self.id = id; self.name = name; createdAt = Date(); modifiedAt = createdAt
        clonedFrom = nil; isExperimental = experimental
        self.template = template
        delta = WorldDelta(clock: clock)
    }
}

public struct SaveSummary: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var modifiedAt: Date
    public var gameDate: Date
    public var householdName: String?
    public var clonedFrom: UUID?
    public var isExperimental: Bool
    public var recoveredFromBackup: Bool
}

public enum SaveError: Error, Equatable {
    case notFound, corrupt, incompatibleVersion(Int), householdNotFound
}

/// Exported household file (.elhousehold, JSON).
public struct HouseholdExport: Codable, Sendable {
    public var format = "zmf.earthlife.household"
    public var version = 1
    public var household: Household
    public var members: [Citizen]
    public var exportedAt: Date
}

public final class SaveStore {
    public let root: URL
    private let fm = FileManager.default
    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys]
        return e
    }()
    private let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    public init(root: URL) throws {
        self.root = root
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    public static func defaultRoot() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return base.appendingPathComponent("EarthSaves", isDirectory: true)
    }

    private func dir(_ id: UUID) -> URL { root.appendingPathComponent(id.uuidString, isDirectory: true) }
    private func primary(_ id: UUID) -> URL { dir(id).appendingPathComponent("save.json") }
    private func backup(_ id: UUID) -> URL { dir(id).appendingPathComponent("save.backup.json") }

    // MARK: Write

    public func write(_ save: EarthSave) throws {
        var s = save
        s.modifiedAt = Date()
        try fm.createDirectory(at: dir(s.id), withIntermediateDirectories: true)
        let data = try encoder.encode(s)
        // Rotate the previous good save into the backup slot before replacing it.
        if fm.fileExists(atPath: primary(s.id).path) {
            if let old = try? Data(contentsOf: primary(s.id)), (try? decoder.decode(EarthSave.self, from: old)) != nil {
                try? old.write(to: backup(s.id), options: .atomic)
            }
        }
        try data.write(to: primary(s.id), options: .atomic)
    }

    // MARK: Read

    public func load(_ id: UUID) throws -> (save: EarthSave, recovered: Bool) {
        if let d = try? Data(contentsOf: primary(id)), let s = try? decoder.decode(EarthSave.self, from: d) {
            guard s.formatVersion <= EarthSave.formatVersion else { throw SaveError.incompatibleVersion(s.formatVersion) }
            return (s, false)
        }
        if let d = try? Data(contentsOf: backup(id)), let s = try? decoder.decode(EarthSave.self, from: d) {
            return (s, true)
        }
        if fm.fileExists(atPath: primary(id).path) { throw SaveError.corrupt }
        throw SaveError.notFound
    }

    public func list() -> [SaveSummary] {
        guard let items = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return [] }
        var out: [SaveSummary] = []
        for url in items {
            guard let id = UUID(uuidString: url.lastPathComponent), let loaded = try? load(id) else { continue }
            let s = loaded.save, rec = loaded.recovered
            let hh = s.delta.activeHouseholdID.flatMap { hid in s.delta.households.first { $0.id == hid }?.name }
            out.append(SaveSummary(id: s.id, name: s.name, modifiedAt: s.modifiedAt, gameDate: s.delta.clock.date,
                                   householdName: hh, clonedFrom: s.clonedFrom, isExperimental: s.isExperimental,
                                   recoveredFromBackup: rec))
        }
        return out.sorted { $0.modifiedAt > $1.modifiedAt }
    }

    public func delete(_ id: UUID) throws {
        guard fm.fileExists(atPath: dir(id).path) else { throw SaveError.notFound }
        try fm.removeItem(at: dir(id))
    }

    // MARK: Parallel Earths

    /// Clones a save into an independent alternate timeline. Geography is shared (immutable
    /// template), the delta is deep-copied, so later changes never affect the source.
    @discardableResult
    public func clone(_ id: UUID, name: String, experimental: Bool = false) throws -> EarthSave {
        var s = try load(id).save
        s.clonedFrom = s.id
        s.id = UUID()
        s.name = name
        s.createdAt = Date()
        s.isExperimental = experimental
        try write(s)
        return s
    }

    /// Resets a world to its template with a fresh clock, keeping its identity and name.
    @discardableResult
    public func reset(_ id: UUID, clock: GameClock) throws -> EarthSave {
        var s = try load(id).save
        s.delta = WorldDelta(clock: clock)
        try write(s)
        return s
    }

    // MARK: Household exchange

    public func exportHousehold(_ householdID: UUID, from save: EarthSave) throws -> Data {
        guard let h = save.delta.households.first(where: { $0.id == householdID }) else { throw SaveError.householdNotFound }
        let members = save.delta.citizens.filter { h.memberIDs.contains($0.id) }
        return try encoder.encode(HouseholdExport(household: h, members: members, exportedAt: Date()))
    }

    /// Imports a household into a save, assigning fresh IDs so it never collides with
    /// existing citizens (relationships between imported members are preserved).
    public func importHousehold(_ data: Data, into save: inout EarthSave) throws -> Household {
        let ex = try decoder.decode(HouseholdExport.self, from: data)
        var remap: [UUID: UUID] = [:]
        for m in ex.members { remap[m.id] = UUID() }
        var h = ex.household
        h.id = UUID()
        h.memberIDs = h.memberIDs.compactMap { remap[$0] }
        h.tenure = .none
        h.homeLotID = nil
        for var m in ex.members {
            m.id = remap[m.id]!
            m.householdID = h.id
            var rels: [UUID: Relationship] = [:]
            for (k, v) in m.relationships { if let nk = remap[k] { rels[nk] = v } }
            m.relationships = rels
            m.isPlayerControlled = false
            save.delta.citizens.append(m)
        }
        save.delta.households.append(h)
        return h
    }
}
