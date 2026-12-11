// EarthGenesis — procedural fallback region.
//
// Used ONLY when no converted source-data pack is installed (e.g. the build could not
// reach OpenStreetMap). Every feature is flagged `.procedural` and the UI labels the
// world as "Procedural placeholder — not real-world geometry". It mimics a Manhattan-style
// grid (rotated ~29° like the 1811 Commissioners' Plan) so gameplay remains testable.
import Foundation
import simd

public enum ProceduralRegion {
    public struct Parameters: Sendable {
        public var seed: UInt64 = 1811
        public var blocksX = 4            // avenues blocks
        public var blocksZ = 10           // street blocks
        public var avenueSpacing: Float = 274
        public var streetSpacing: Float = 80
        public var avenueWidth: Float = 30   // kerb-to-kerb incl. sidewalks
        public var streetWidth: Float = 18
        public var gridRotation: Float = ELEMath.radians(29)
        public init() {}
    }

    public static func generate(origin: GeoCoordinate, regionID: String, name: String, chunkSize: Float = 256,
                                parameters p: Parameters = .init()) -> Data {
        var rng = SeededRandom(seed: p.seed)
        var chunks: [ChunkCoord: ChunkData] = [:]
        func chunk(for v: Vec2) -> ChunkCoord { ChunkCoord(position: v, chunkSize: chunkSize) }
        func put(_ v: Vec2, _ body: (inout ChunkData) -> Void) {
            let k = chunk(for: v)
            var c = chunks[k] ?? ChunkData(coord: k)
            body(&c)
            chunks[k] = c
        }
        let rot = simd_float2x2(Vec2(cos(p.gridRotation), sin(p.gridRotation)), Vec2(-sin(p.gridRotation), cos(p.gridRotation)))
        let totalX = Float(p.blocksX) * p.avenueSpacing, totalZ = Float(p.blocksZ) * p.streetSpacing
        let offset = Vec2(-totalX / 2, -totalZ / 2)
        func w(_ v: Vec2) -> Vec2 { rot * (v + offset) }
        var nextID: UInt64 = 1 << 40   // procedural IDs never collide with OSM IDs

        // Roads: avenues (run along local Z) and streets (along local X), split per block.
        for i in 0...p.blocksX {
            let x = Float(i) * p.avenueSpacing
            for j in 0..<p.blocksZ {
                let a = w(Vec2(x, Float(j) * p.streetSpacing)), b = w(Vec2(x, Float(j + 1) * p.streetSpacing))
                nextID += 1
                let road = RoadFeature(id: nextID, roadClass: .primary, lanes: 4, width: p.avenueWidth - 8, flags: [.oneway],
                                       name: "Procedural Avenue \(i + 1)", points: [a, b])
                put((a + b) / 2) { $0.roads.append(road) }
            }
        }
        for j in 0...p.blocksZ {
            let z = Float(j) * p.streetSpacing
            for i in 0..<p.blocksX {
                let a = w(Vec2(Float(i) * p.avenueSpacing, z)), b = w(Vec2(Float(i + 1) * p.avenueSpacing, z))
                nextID += 1
                let road = RoadFeature(id: nextID, roadClass: .residential, lanes: 2, width: p.streetWidth - 6, flags: [.oneway],
                                       name: "Procedural Street \(j + 1)", points: [a, b])
                put((a + b) / 2) { $0.roads.append(road) }
            }
        }

        // Blocks: one park block, otherwise lots subdivided into buildings.
        let parkBlock = (1, p.blocksZ / 2)
        for i in 0..<p.blocksX {
            for j in 0..<p.blocksZ {
                let x0 = Float(i) * p.avenueSpacing + p.avenueWidth / 2
                let x1 = Float(i + 1) * p.avenueSpacing - p.avenueWidth / 2
                let z0 = Float(j) * p.streetSpacing + p.streetWidth / 2
                let z1 = Float(j + 1) * p.streetSpacing - p.streetWidth / 2
                if (i, j) == parkBlock {
                    nextID += 1
                    let poly = [Vec2(x0, z0), Vec2(x1, z0), Vec2(x1, z1), Vec2(x0, z1)].map(w)
                    let area = AreaFeature(id: nextID, kind: .park, source: .procedural, name: "Procedural Park", polygon: poly)
                    put(Geometry2D.centroid(poly)) { $0.areas.append(area) }
                    continue
                }
                // Two rows of lots back to back along the street faces.
                var x = x0
                while x < x1 - 6 {
                    let lotW = min(rng.range(8, 30), x1 - x)
                    for (za, zb) in [(z0, (z0 + z1) / 2), ((z0 + z1) / 2, z1)] {
                        let tall = rng.nextFloat() < 0.25
                        let levels = UInt16(tall ? rng.range(20, 60) : rng.range(4, 14))
                        let height = Float(levels) * 3.3 + rng.range(0, 3)
                        let kind: BuildingKind = levels > 18 ? .office : (rng.nextFloat() < 0.5 ? .residential : .commercial)
                        let poly = [Vec2(x, za), Vec2(x + lotW, za), Vec2(x + lotW, zb), Vec2(x, zb)].map(w)
                        nextID += 1
                        let b = BuildingFeature(id: nextID, kind: kind, source: .procedural, height: height, minHeight: 0,
                                                levels: levels, name: "", footprint: poly)
                        put(Geometry2D.centroid(poly)) { $0.buildings.append(b) }
                    }
                    x += lotW
                }
            }
        }

        // Points of interest needed for V0.1 gameplay.
        let poiSpecs: [(POIKind, String, Vec2)] = [
            (.clothingStore, "Clothing Store (procedural)", Vec2(p.avenueSpacing * 1 + 40, p.streetSpacing * 3 + 9)),
            (.groceryStore, "Grocery Store (procedural)", Vec2(p.avenueSpacing * 2 + 60, p.streetSpacing * 4 + 9)),
            (.cafe, "Café (procedural)", Vec2(p.avenueSpacing * 1 + 120, p.streetSpacing * 6 + 9)),
            (.subwayEntrance, "Subway Entrance (procedural)", Vec2(p.avenueSpacing * 2 + 16, p.streetSpacing * 5 + 9)),
        ]
        for (k, n, v) in poiSpecs {
            nextID += 1
            let poi = POIFeature(id: nextID, kind: k, name: n, position: w(v))
            put(poi.position) { $0.pois.append(poi) }
        }

        let header = RegionPackHeader(origin: origin, chunkSize: chunkSize, regionID: regionID, name: name,
                                      attribution: "Procedurally generated placeholder. Not real-world geometry.")
        let sorted = chunks.values.sorted { a, b in a.coord.x != b.coord.x ? a.coord.x < b.coord.x : a.coord.z < b.coord.z }
        return RegionPack.build(header: header, chunks: sorted)
    }
}
