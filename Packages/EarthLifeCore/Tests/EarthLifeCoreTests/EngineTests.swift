import XCTest
import simd
@testable import EarthLifeCore

final class MathAndGeoTests: XCTestCase {
    func testPerspectiveMapsNearAndFarToMetalDepthRange() {
        let p = Mat4.perspective(fovyRadians: 1, aspect: 1, near: 0.1, far: 100)
        let near = p * Vec4(0, 0, -0.1, 1), far = p * Vec4(0, 0, -100, 1)
        XCTAssertEqual(near.z / near.w, 0, accuracy: 1e-4)
        XCTAssertEqual(far.z / far.w, 1, accuracy: 1e-4)
    }

    func testLookAtPlacesTargetOnNegativeZ() {
        let v = Mat4.lookAt(eye: Vec3(0, 2, 10), target: Vec3(0, 2, 0), up: Vec3(0, 1, 0))
        let t = v.transformPoint(Vec3(0, 2, 0))
        XCTAssertEqual(t.z, -10, accuracy: 1e-4)
    }

    func testFrustumCulling() {
        let vp = Mat4.perspective(fovyRadians: 1, aspect: 1, near: 0.1, far: 100) *
            Mat4.lookAt(eye: .zero, target: Vec3(0, 0, -1), up: Vec3(0, 1, 0))
        let f = Frustum(viewProjection: vp)
        XCTAssertTrue(f.contains(AABB(min: Vec3(-1, -1, -11), max: Vec3(1, 1, -9))))
        XCTAssertFalse(f.contains(AABB(min: Vec3(-1, -1, 9), max: Vec3(1, 1, 11))))     // behind
        XCTAssertFalse(f.contains(AABB(min: Vec3(-1, -1, -300), max: Vec3(1, 1, -200)))) // beyond far
    }

    func testECEFRoundTrip() {
        let g = GeoCoordinate(latitude: 40.758, longitude: -73.9855, altitude: 12)
        let back = WGS84.fromECEF(WGS84.toECEF(g))
        XCTAssertEqual(back.latitude, g.latitude, accuracy: 1e-9)
        XCTAssertEqual(back.longitude, g.longitude, accuracy: 1e-9)
        XCTAssertEqual(back.altitude, g.altitude, accuracy: 1e-3)
    }

    func testLocalFrameAxesAndScale() {
        let f = LocalTangentFrame(origin: GeoCoordinate(latitude: 40.755, longitude: -73.985))
        let north = f.toWorld(GeoCoordinate(latitude: 40.756, longitude: -73.985))
        XCTAssertEqual(north.z, -111.03, accuracy: 0.5)     // north = −Z, 1:1 metres
        XCTAssertEqual(north.x, 0, accuracy: 0.01)
        let east = f.toWorld(GeoCoordinate(latitude: 40.755, longitude: -73.984))
        XCTAssertEqual(east.x, 84.3, accuracy: 0.5)
        let back = f.toGeo(east)
        XCTAssertEqual(back.longitude, -73.984, accuracy: 1e-8)
    }

    func testHaversineTimesSquareToGrandCentral() {
        let d = WGS84.haversineDistance(GeoCoordinate(latitude: 40.7580, longitude: -73.9855),
                                        GeoCoordinate(latitude: 40.7527, longitude: -73.9772))
        XCTAssertEqual(d, 920, accuracy: 60)
    }

    func testFloatingOriginRecenters() {
        var fo = FloatingOrigin()
        XCTAssertNil(fo.update(focus: WorldPosition(x: 100, y: 0, z: 0)))
        let shift = fo.update(focus: WorldPosition(x: 5000, y: 0, z: -3000))
        XCTAssertNotNil(shift)
        let r = fo.toRender(WorldPosition(x: 5000, y: 0, z: -3000))
        XCTAssertLessThan(simd_length(r), 200)
    }

    func testSunIsUpAtNoonAndDownAtMidnightInNYC() {
        let clockNoon = GameClock.custom(year: 2026, month: 6, day: 21, hour: 13)
        let noon = Astronomy.sunDirection(date: clockNoon.date, latitude: 40.75, longitude: -73.98)
        XCTAssertGreaterThan(noon.elevationDegrees, 65)
        XCTAssertGreaterThan(noon.direction.z, 0)   // sun due south at solar noon => +Z (south)
        let midnight = Astronomy.sunDirection(date: GameClock.custom(year: 2026, month: 6, day: 21, hour: 1).date,
                                              latitude: 40.75, longitude: -73.98)
        XCTAssertLessThan(midnight.elevationDegrees, 0)
    }
}

final class ECSAndPhysicsTests: XCTestCase {
    func testEntityLifecycleAndGenerations() {
        let r = EntityRegistry()
        let a = r.create()
        r.add(NameComponent("a"), to: a)
        r.destroy(a)
        XCTAssertFalse(r.isAlive(a))
        let b = r.create()
        XCTAssertEqual(b.index, a.index)
        XCTAssertNotEqual(b.generation, a.generation)
        XCTAssertNil(r.get(NameComponent.self, a))
        XCTAssertNil(r.get(NameComponent.self, b))
    }

    func testQueryAndSwapRemove() {
        let r = EntityRegistry()
        let es = (0..<10).map { _ in r.create() }
        for (i, e) in es.enumerated() {
            r.add(TransformComponent(position: Vec3(Float(i), 0, 0)), to: e)
            if i % 2 == 0 { r.add(VelocityComponent(linear: Vec3(1, 0, 0)), to: e) }
        }
        r.remove(TransformComponent.self, from: es[0])
        XCTAssertEqual(r.query(TransformComponent.self, VelocityComponent.self).count, 4)
        XCTAssertEqual(r.get(TransformComponent.self, es[9])?.position.x, 9)
        r.addSystem(VelocityIntegrationSystem())
        r.update(dt: 1)
        XCTAssertEqual(r.get(TransformComponent.self, es[2])?.position.x, 3)
        XCTAssertEqual(r.get(TransformComponent.self, es[3])?.position.x, 3)
    }

    func testCharacterFallsAndLandsOnGround() {
        let w = CollisionWorld()
        var p = Vec3(0, 5, 0)
        var b = CharacterBody()
        b.grounded = false
        for _ in 0..<120 { CharacterMotor.step(position: &p, body: &b, dt: 1 / 60, world: w) }
        XCTAssertEqual(p.y, 0, accuracy: 1e-4)
        XCTAssertTrue(b.grounded)
    }

    func testCharacterBlockedByBuildingPrism() {
        let w = CollisionWorld()
        w.add(.prism(footprint: [Vec2(2, -5), Vec2(4, -5), Vec2(4, 5), Vec2(2, 5)], minY: 0, maxY: 30))
        var p = Vec3(0, 0, 0)
        var b = CharacterBody()
        b.desiredVelocity = Vec2(3, 0)
        for _ in 0..<180 { CharacterMotor.step(position: &p, body: &b, dt: 1 / 60, world: w) }
        XCTAssertLessThanOrEqual(p.x, 2 - b.radius + 0.02)
        XCTAssertGreaterThan(p.x, 1.5)
    }

    func testCharacterStepsUpKerbButNotWall() {
        let w = CollisionWorld()
        w.add(.box(AABB(min: Vec3(1, 0, -5), max: Vec3(10, 0.15, 5))))   // kerb 15 cm
        var p = Vec3(0, 0, 0)
        var b = CharacterBody()
        b.desiredVelocity = Vec2(2, 0)
        for _ in 0..<120 { CharacterMotor.step(position: &p, body: &b, dt: 1 / 60, world: w) }
        XCTAssertGreaterThan(p.x, 2)
        XCTAssertEqual(p.y, 0.15, accuracy: 0.01)
    }

    func testVehicleAcceleratesAndTurns() {
        var t = TransformComponent()
        var v = VehicleBody()
        v.throttle = 1
        v.steering = 0.5
        for _ in 0..<300 { VehicleDynamics.step(transform: &t, body: &v, dt: 1 / 60, world: nil) }
        XCTAssertGreaterThan(v.speed, 5)
        XCTAssertNotEqual(t.yaw, 0)
        v.throttle = 0; v.brake = 1
        for _ in 0..<600 { VehicleDynamics.step(transform: &t, body: &v, dt: 1 / 60, world: nil) }
        XCTAssertEqual(v.speed, 0, accuracy: 0.01)
    }

    func testNavGridPathAvoidsBuilding() {
        let g = NavGrid(originX: -20, originZ: -20, sizeX: 40, sizeZ: 40)
        g.rasterize(polygon: [Vec2(-2, -15), Vec2(2, -15), Vec2(2, 15), Vec2(-2, 15)], value: 0)
        let path = g.findPath(from: Vec3(-10, 0, 0), to: Vec3(10, 0, 0))
        XCTAssertNotNil(path)
        for wpt in path ?? [] {
            XCTAssertFalse(abs(wpt.x) < 2 && abs(wpt.z) < 15, "waypoint inside building: \(wpt)")
        }
        XCTAssertEqual(path?.last?.x ?? 0, 10, accuracy: 0.01)
    }

    func testPathFollowerProducesVelocityTowardWaypoint() {
        var f = PathFollower()
        f.setPath([Vec3(10, 0, 0)], speed: 1.4)
        let v = f.desiredVelocity(from: .zero)
        XCTAssertEqual(v.x, 1.4, accuracy: 1e-4)
        XCTAssertEqual(v.y, 0, accuracy: 1e-4)
    }

    func testTriangulationViaNative() {
        let tris = Triangulator.triangulate([Vec2(0, 0), Vec2(10, 0), Vec2(10, 10), Vec2(5, 4), Vec2(0, 10)])
        XCTAssertEqual(tris.count, 9)
    }
}

final class WorldDataTests: XCTestCase {
    func fixture() throws -> Data {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "synthetic", withExtension: "elrp", subdirectory: "Fixtures"))
        return try Data(contentsOf: url)
    }

    /// Cross-language check: the pack was written by tools/earthgenesis (Python).
    func testReadsPythonGeneratedPack() throws {
        let pack = try RegionPack(data: fixture())
        XCTAssertEqual(pack.header.regionID, "test-synthetic")
        XCTAssertEqual(pack.header.chunkSize, 256)
        let chunks = try pack.chunkCoords.map { try pack.chunk($0) }
        XCTAssertEqual(chunks.reduce(0) { $0 + $1.buildings.count }, 4)
        XCTAssertEqual(chunks.reduce(0) { $0 + $1.pois.count }, 4)
        let tower = try XCTUnwrap(chunks.flatMap(\.buildings).first { $0.name == "Synthetic Tower A" })
        XCTAssertEqual(tower.height, 45, accuracy: 1e-3)
        XCTAssertEqual(tower.source, .measured)
        XCTAssertEqual(abs(Geometry2D.signedArea(tower.footprint)), 300, accuracy: 8)
        XCTAssertTrue(chunks.flatMap(\.roads).contains { $0.roadClass == .subway && $0.flags.contains(.tunnel) })
    }

    func testSwiftWriterRoundTrip() throws {
        var c = ChunkData(coord: ChunkCoord(x: -1, z: 2))
        c.buildings = [BuildingFeature(id: 7, kind: .office, source: .measuredFootprintEstimatedHeight, height: 33, minHeight: 0,
                                       levels: 10, name: "Bürohaus ✓", footprint: [Vec2(0, 0), Vec2(5, 0), Vec2(5, 5)])]
        c.roads = [RoadFeature(id: 9, roadClass: .primary, lanes: 4, width: 14, flags: [.oneway, .bridge], name: "Ave",
                               points: [Vec2(0, 0), Vec2(100, 0)])]
        c.areas = [AreaFeature(id: 3, kind: .park, source: .procedural, name: "P", polygon: [Vec2(0, 0), Vec2(1, 0), Vec2(0, 1)])]
        c.pois = [POIFeature(id: 4, kind: .cafe, name: "Café", position: Vec2(3, 4))]
        let h = RegionPackHeader(origin: GeoCoordinate(latitude: 1, longitude: 2), chunkSize: 256, regionID: "r", name: "n", attribution: "a")
        let pack = try RegionPack(data: RegionPack.build(header: h, chunks: [c]))
        XCTAssertEqual(try pack.chunk(c.coord), c)
        XCTAssertThrowsError(try pack.chunk(ChunkCoord(x: 0, z: 0)))
        XCTAssertThrowsError(try RegionPack(data: Data("NOPE".utf8)))
    }

    func testProceduralRegionIsFlaggedAndPlayable() throws {
        let data = ProceduralRegion.generate(origin: WorldDatabase.nycPlayableNeighborhood.bounds.center,
                                             regionID: "proc", name: "Procedural")
        let pack = try RegionPack(data: data)
        let chunks = try pack.chunkCoords.map { try pack.chunk($0) }
        let buildings = chunks.flatMap(\.buildings)
        XCTAssertGreaterThan(buildings.count, 100)
        XCTAssertTrue(buildings.allSatisfy { $0.source == .procedural })
        XCTAssertTrue(chunks.flatMap(\.pois).contains { $0.kind == .clothingStore })
        XCTAssertTrue(pack.header.attribution.contains("Not real-world"))
    }

    func testChunkStreamerLoadsNearAndUnloadsFar() {
        var avail = Set<ChunkCoord>()
        for x in -10...10 { for z in -10...10 { avail.insert(ChunkCoord(x: Int32(x), z: Int32(z))) } }
        var s = ChunkStreamerSettings()
        s.maxLoadsPerUpdate = 1000
        let st = ChunkStreamer(chunkSize: 256, available: avail, settings: s)
        let p1 = st.update(focus: Vec2(10, 10))
        XCTAssertEqual(p1.load.count, 81)                         // 9x9 ring
        XCTAssertEqual(p1.load.filter { $0.1 == .full }.count, 9)  // 3x3 full detail
        XCTAssertEqual(p1.load.first?.0, ChunkCoord(x: 0, z: 0))   // nearest first
        let p2 = st.update(focus: Vec2(256 * 6, 10))
        XCTAssertFalse(p2.unload.isEmpty)
        XCTAssertTrue(p2.unload.allSatisfy { abs($0.x - 6) > 4 })
        XCTAssertLessThanOrEqual(st.resident.count, s.maxLoadedChunks)
    }

    func testWorldAssemblerBuildsCollidersAndNavGrid() throws {
        let pack = try RegionPack(data: fixture())
        let chunks = try pack.chunkCoords.map { try pack.chunk($0) }
        let cw = CollisionWorld()
        let handles = chunks.flatMap { WorldAssembler.addColliders($0, to: cw) }
        XCTAssertEqual(handles.count, 4)
        let g = WorldAssembler.buildNavGrid(chunks: chunks, minXZ: Vec2(-100, -100), maxXZ: Vec2(500, 500), cellSize: 2)
        XCTAssertEqual(g.cost(at: g.cell(for: Vec3(10, 0, 7))), 0)          // inside Tower A
        XCTAssertNotEqual(g.cost(at: g.cell(for: Vec3(-80, 0, 300))), 0)
    }

    func testRegionSearch() {
        XCTAssertTrue(WorldDatabase.search("brook").contains { $0.id == "us-ny-nyc-brooklyn" })
        XCTAssertEqual(WorldDatabase.regions.filter { $0.status == .playable }.count, 1)
        XCTAssertTrue(WorldDatabase.regions.contains { $0.id == "jp-tokyo" && $0.status == .planned })
    }
}
