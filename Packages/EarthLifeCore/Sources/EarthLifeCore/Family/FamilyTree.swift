// WorldFamilyTree — family relationship database and GEDCOM import.
import Foundation
import simd

public enum ParentLinkKind: String, Codable, Sendable { case biological, adoptive }

public struct ParentLink: Codable, Hashable, Sendable {
    public var parent: UUID
    public var child: UUID
    public var kind: ParentLinkKind
}

public struct Partnership: Codable, Hashable, Sendable {
    public var a: UUID
    public var b: UUID
    public var married: Bool
    public var ended: Bool
}

public struct FamilyPerson: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var birthYear: Int?
    public var deathYear: Int?
    /// Link to an in-game citizen when the person exists in the simulation.
    public var citizenID: UUID?
    public init(id: UUID = UUID(), name: String, birthYear: Int? = nil, deathYear: Int? = nil, citizenID: UUID? = nil) {
        self.id = id; self.name = name; self.birthYear = birthYear; self.deathYear = deathYear; self.citizenID = citizenID
    }
}

public struct FamilyTree: Codable, Equatable, Sendable {
    public private(set) var people: [UUID: FamilyPerson] = [:]
    public private(set) var parentLinks: Set<ParentLink> = []
    public private(set) var partnerships: Set<Partnership> = []

    public init() {}

    public mutating func add(_ p: FamilyPerson) { people[p.id] = p }

    public mutating func addParent(_ parent: UUID, of child: UUID, kind: ParentLinkKind = .biological) {
        guard parent != child, !isAncestor(child, of: parent) else { return } // no cycles
        parentLinks.insert(ParentLink(parent: parent, child: child, kind: kind))
    }

    public mutating func addPartnership(_ a: UUID, _ b: UUID, married: Bool) {
        let (lo, hi) = uuidLess(a, b) ? (a, b) : (b, a)
        partnerships.insert(Partnership(a: lo, b: hi, married: married, ended: false))
    }

    public func parents(of id: UUID, kind: ParentLinkKind? = nil) -> [UUID] {
        parentLinks.filter { $0.child == id && (kind == nil || $0.kind == kind) }.map(\.parent).sorted(by: uuidLess)
    }

    public func children(of id: UUID) -> [UUID] {
        parentLinks.filter { $0.parent == id }.map(\.child).sorted(by: uuidLess)
    }

    public func siblings(of id: UUID, includeHalf: Bool = true) -> [UUID] {
        let ps = Set(parents(of: id))
        guard !ps.isEmpty else { return [] }
        var out = Set<UUID>()
        for p in ps { for c in children(of: p) where c != id { out.insert(c) } }
        if !includeHalf { out = out.filter { Set(parents(of: $0)) == ps } }
        return out.sorted(by: uuidLess)
    }

    public func grandparents(of id: UUID) -> [UUID] { parents(of: id).flatMap { parents(of: $0) }.uniqueSorted() }

    public func grandchildren(of id: UUID) -> [UUID] { children(of: id).flatMap { children(of: $0) }.uniqueSorted() }

    public func auntsAndUncles(of id: UUID) -> [UUID] { parents(of: id).flatMap { siblings(of: $0) }.uniqueSorted() }

    public func cousins(of id: UUID) -> [UUID] { auntsAndUncles(of: id).flatMap { children(of: $0) }.uniqueSorted() }

    public func partners(of id: UUID) -> [UUID] {
        partnerships.filter { !$0.ended && ($0.a == id || $0.b == id) }.map { $0.a == id ? $0.b : $0.a }.sorted(by: uuidLess)
    }

    public func isAncestor(_ a: UUID, of b: UUID) -> Bool {
        var stack = parents(of: b)
        var seen = Set<UUID>()
        while let x = stack.popLast() {
            if x == a { return true }
            if seen.insert(x).inserted { stack.append(contentsOf: parents(of: x)) }
        }
        return false
    }

    /// Human-readable relationship of `other` to `id` (nil when unrelated within 2 degrees).
    public func relationshipLabel(of other: UUID, to id: UUID) -> String? {
        if parents(of: id).contains(other) {
            return parentLinks.contains { $0.parent == other && $0.child == id && $0.kind == .adoptive } ? "Adoptive parent" : "Parent"
        }
        if children(of: id).contains(other) { return "Child" }
        if siblings(of: id).contains(other) { return "Sibling" }
        if grandparents(of: id).contains(other) { return "Grandparent" }
        if grandchildren(of: id).contains(other) { return "Grandchild" }
        if auntsAndUncles(of: id).contains(other) { return "Aunt/Uncle" }
        if cousins(of: id).contains(other) { return "Cousin" }
        if partners(of: id).contains(other) {
            return partnerships.contains { ($0.a == other || $0.b == other) && ($0.a == id || $0.b == id) && $0.married } ? "Spouse" : "Partner"
        }
        return nil
    }

    /// People in the given generation relative to `id` (0 = same, 1 = parents, −1 = children).
    public func generation(_ offset: Int, from id: UUID) -> [UUID] {
        var current = [id]
        if offset > 0 { for _ in 0..<offset { current = current.flatMap { parents(of: $0) }.uniqueSorted() } }
        if offset < 0 { for _ in 0..<(-offset) { current = current.flatMap { children(of: $0) }.uniqueSorted() } }
        return current
    }
}

extension Array where Element == UUID {
    func uniqueSorted() -> [UUID] { Array(Set(self)).sorted(by: uuidLess) }
}

/// Deterministic UUID ordering (independent of platform Comparable availability).
func uuidLess(_ a: UUID, _ b: UUID) -> Bool { a.uuidString < b.uuidString }

// MARK: - GEDCOM 5.5.1 import (INDI / FAM / NAME / BIRT / DEAT / HUSB / WIFE / CHIL / ADOP subset)

public enum GEDCOMImporter {
    public struct Result: Sendable {
        public var tree: FamilyTree
        public var idMap: [String: UUID]
        public var warnings: [String]
    }

    public static func parse(_ text: String) -> Result {
        struct Line { var level: Int; var xref: String?; var tag: String; var value: String }
        var lines: [Line] = []
        for raw in text.split(whereSeparator: \.isNewline) {
            let parts = raw.trimmingCharacters(in: .whitespaces).split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true).map(String.init)
            guard parts.count >= 2, let level = Int(parts[0]) else { continue }
            if parts[1].hasPrefix("@") {
                lines.append(Line(level: level, xref: parts[1], tag: parts.count > 2 ? parts[2] : "", value: ""))
            } else {
                lines.append(Line(level: level, xref: nil, tag: parts[1], value: parts.count > 2 ? parts[2] : ""))
            }
        }

        var tree = FamilyTree()
        var idMap: [String: UUID] = [:]
        var warnings: [String] = []
        func uuid(_ x: String) -> UUID { if let u = idMap[x] { return u }; let u = UUID(); idMap[x] = u; return u }

        var i = 0
        // Pass 1: individuals.
        var families: [(xref: String, husband: String?, wife: String?, children: [(String, ParentLinkKind)], married: Bool)] = []
        while i < lines.count {
            let l = lines[i]
            if l.level == 0, let x = l.xref, l.tag == "INDI" {
                var name = "Unknown"; var birth: Int?; var death: Int?
                var ctx = ""
                i += 1
                while i < lines.count && lines[i].level > 0 {
                    let s = lines[i]
                    if s.level == 1 { ctx = s.tag }
                    if s.level == 1 && s.tag == "NAME" { name = s.value.replacingOccurrences(of: "/", with: "").trimmingCharacters(in: .whitespaces) }
                    if s.level == 2 && s.tag == "DATE" {
                        let year = s.value.split(separator: " ").compactMap { Int($0) }.last
                        if ctx == "BIRT" { birth = year } else if ctx == "DEAT" { death = year }
                    }
                    i += 1
                }
                tree.add(FamilyPerson(id: uuid(x), name: name.isEmpty ? "Unknown" : name, birthYear: birth, deathYear: death))
                continue
            }
            if l.level == 0, let x = l.xref, l.tag == "FAM" {
                var h: String?, w: String?, kids: [(String, ParentLinkKind)] = [], married = false
                i += 1
                while i < lines.count && lines[i].level > 0 {
                    let s = lines[i]
                    if s.level == 1 {
                        switch s.tag {
                        case "HUSB": h = s.value
                        case "WIFE": w = s.value
                        case "MARR": married = true
                        case "CHIL":
                            var kind = ParentLinkKind.biological
                            var j = i + 1
                            while j < lines.count && lines[j].level > 1 {
                                if lines[j].tag == "_FREL" || lines[j].tag == "_MREL" || lines[j].tag == "PEDI",
                                   lines[j].value.lowercased().contains("adopt") { kind = .adoptive }
                                j += 1
                            }
                            kids.append((s.value, kind))
                        default: break
                        }
                    }
                    i += 1
                }
                families.append((x, h, w, kids, married))
                continue
            }
            i += 1
        }
        // Pass 2: links.
        for f in families {
            let parents = [f.husband, f.wife].compactMap { $0 }
            for p in parents where tree.people[uuid(p)] == nil { warnings.append("Family \(f.xref) references unknown person \(p)") }
            if parents.count == 2 { tree.addPartnership(uuid(parents[0]), uuid(parents[1]), married: f.married) }
            for (c, kind) in f.children {
                if tree.people[uuid(c)] == nil { warnings.append("Family \(f.xref) references unknown child \(c)") }
                for p in parents { tree.addParent(uuid(p), of: uuid(c), kind: kind) }
            }
        }
        return Result(tree: tree, idMap: idMap, warnings: warnings)
    }
}
