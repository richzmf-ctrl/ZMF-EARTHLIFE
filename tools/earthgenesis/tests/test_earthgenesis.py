"""Tests for the EarthGenesis converter. Fixtures are SYNTHETIC (invented features)."""
import json
import math
import os
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(HERE))
import earthgenesis as eg  # noqa: E402

FIX = os.path.join(HERE, "fixtures")
BBOX = (40.750, -73.992, 40.760, -73.978)


def load(name):
    with open(os.path.join(FIX, name), encoding="utf-8") as f:
        return json.load(f)


class GeodesyTests(unittest.TestCase):
    def test_origin_maps_to_zero(self):
        fr = eg.LocalFrame(40.7550, -73.9850)
        x, z = fr.to_xz(40.7550, -73.9850)
        self.assertAlmostEqual(x, 0, places=6)
        self.assertAlmostEqual(z, 0, places=6)

    def test_north_is_negative_z_and_scale(self):
        fr = eg.LocalFrame(40.7550, -73.9850)
        x, z = fr.to_xz(40.7550 + 0.001, -73.9850)
        self.assertLess(z, 0)
        self.assertAlmostEqual(-z, 111.03, delta=0.5)   # ~111 m per 0.001 deg latitude
        x, z = fr.to_xz(40.7550, -73.9850 + 0.001)
        self.assertAlmostEqual(x, 84.3, delta=0.5)      # cos(40.755 deg) * 111.3 m


class TagTests(unittest.TestCase):
    def test_lengths(self):
        self.assertAlmostEqual(eg.parse_length_m("45 m"), 45)
        self.assertAlmostEqual(eg.parse_length_m("150'"), 45.72, places=2)
        self.assertAlmostEqual(eg.parse_length_m("12'6\""), 3.81, places=2)
        self.assertIsNone(eg.parse_length_m(None))

    def test_height_sources(self):
        self.assertEqual(eg.building_height({"height": "30"})[3], eg.SRC_MEASURED)
        h, _, lv, src = eg.building_height({"building:levels": "10"})
        self.assertEqual((lv, src), (10, eg.SRC_EST_HEIGHT))
        self.assertAlmostEqual(h, 34.0)
        self.assertEqual(eg.building_height({})[3], eg.SRC_EST_HEIGHT)


class ConvertTests(unittest.TestCase):
    def convert(self, footprints=False):
        c = eg.Converter(40.7550, -73.9850, 256.0, BBOX)
        n = c.load_footprints_geojson(load("synthetic_footprints.geojson")) if footprints else 0
        c.load_osm(load("synthetic_osm.json"), skip_buildings=n > 0)
        return c

    def test_counts(self):
        c = self.convert()
        self.assertEqual(c.stats["buildings"], 4)
        self.assertEqual(c.stats["buildings_measured_height"], 2)
        self.assertEqual(c.stats["areas"], 2)
        self.assertEqual(c.stats["roads"], 3)
        self.assertGreaterEqual(c.stats["road_pieces"], 5)   # long ways split across chunks
        self.assertEqual(c.stats["pois"], 4)

    def test_roundtrip_binary(self):
        c = self.convert()
        data = c.build_pack("test-synthetic", "Synthetic", eg.OSM_ATTRIBUTION)
        p = eg.read_pack(data)
        self.assertEqual(p["region_id"], "test-synthetic")
        self.assertEqual(p["chunk_size"], 256.0)
        total_b = sum(len(ch.buildings) for ch in p["chunks"])
        self.assertEqual(total_b, 4)
        tower = [b for ch in p["chunks"] for b in ch.buildings if b.name == "Synthetic Tower A"][0]
        self.assertAlmostEqual(tower.height, 45.0, places=4)
        self.assertEqual(tower.source, eg.SRC_MEASURED)
        # Footprint is ~20 m x 15 m.
        self.assertAlmostEqual(abs(eg.signed_area(tower.footprint)), 300, delta=8)
        # Every road piece lies in the chunk of its first segment midpoint.
        for ch in p["chunks"]:
            for r in ch.roads:
                a, b = r.points[0], r.points[1]
                self.assertEqual(eg.chunk_key((a[0] + b[0]) / 2, (a[1] + b[1]) / 2, 256.0), (ch.cx, ch.cz))

    def test_footprints_override(self):
        c = self.convert(footprints=True)
        self.assertEqual(c.stats["buildings"], 1)
        b = [b for ch in c.chunks.values() for b in ch.buildings][0]
        self.assertAlmostEqual(b.height, 98.5 * 0.3048, places=3)
        self.assertEqual(b.id, 999001)

    def test_cli(self):
        with tempfile.TemporaryDirectory() as d:
            out = os.path.join(d, "t.elrp")
            rc = eg.main(["convert", "--osm", os.path.join(FIX, "synthetic_osm.json"), "--bbox",
                          ",".join(map(str, BBOX)), "--region-id", "t", "--name", "T", "--out", out,
                          "--require-buildings"])
            self.assertEqual(rc, 0)
            with open(out + ".json") as f:
                m = json.load(f)
            self.assertEqual(m["chunkCount"], len(eg.read_pack(open(out, "rb").read())["chunks"]))
            self.assertIn("OpenStreetMap", m["attribution"])


if __name__ == "__main__":
    unittest.main()
