#!/usr/bin/env python3
"""EarthGenesis — region conversion pipeline for the ZMF EarthLife Engine.

Converts public geographic data into ELRP v1 chunked region packs (see
Packages/EarthLifeCore/Sources/EarthLifeCore/World/RegionPack.swift for the format).

Sources supported:
  * OpenStreetMap via the Overpass API JSON format (buildings, roads, parks, water, POIs).
    Data (c) OpenStreetMap contributors, ODbL 1.0 — attribution is embedded in every pack.
  * Optional GeoJSON building footprints (e.g. NYC Open Data "Building Footprints"),
    which replace OSM buildings inside the region and supply measured roof heights.

Commands:
  fetch     Download OSM data for a bounding box from Overpass (needs internet).
  convert   Convert OSM JSON (+ optional footprint GeoJSON) into a .elrp pack + manifest.
  inspect   Print statistics of an existing pack.

Only the Python standard library is used so the tool runs on any CI runner.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import math
import re
import struct
import sys
import time
import urllib.parse
import urllib.request
from dataclasses import dataclass, field
from typing import Dict, Iterable, List, Optional, Sequence, Tuple

VERSION = "0.1.0"
OSM_ATTRIBUTION = "Map data (c) OpenStreetMap contributors, ODbL 1.0 (openstreetmap.org/copyright)"
OVERPASS_ENDPOINTS = [
    "https://overpass-api.de/api/interpreter",
    "https://overpass.kumi.systems/api/interpreter",
]

# --- enums (must match RegionPack.swift) ------------------------------------------------

SRC_MEASURED, SRC_EST_HEIGHT, SRC_PROCEDURAL = 0, 1, 2

BUILDING_KIND = {"residential": 0, "commercial": 1, "office": 2, "retail": 3, "civic": 4, "transport": 5,
                 "religious": 6, "industrial": 7, "other": 8, "landmark": 9}
ROAD_CLASS = {"motorway": 0, "primary": 1, "secondary": 2, "tertiary": 3, "residential": 4, "service": 5,
              "footway": 6, "pedestrian": 7, "cycleway": 8, "rail": 9, "subway": 10, "steps": 11, "path": 12}
AREA_KIND = {"park": 0, "water": 1, "plaza": 2, "grass": 3, "forest": 4, "beach": 5, "parking": 6,
             "railyard": 7, "sidewalkArea": 8}
POI_KIND = {"clothingStore": 0, "groceryStore": 1, "cafe": 2, "restaurant": 3, "subwayEntrance": 4, "busStop": 5,
            "landmark": 6, "other": 7, "ferryTerminal": 8, "airport": 9}
ROAD_DEFAULT_WIDTH = {0: 14, 1: 12, 2: 10, 3: 9, 4: 8, 5: 5, 6: 2.5, 7: 6, 8: 2.5, 9: 4, 10: 4, 11: 2.5, 12: 2.5}
FLAG_BRIDGE, FLAG_TUNNEL, FLAG_ONEWAY = 1, 2, 4

# --- geodesy (must match Geodesy.swift) ---------------------------------------------------

WGS84_A = 6378137.0
WGS84_F = 1 / 298.257223563
WGS84_E2 = WGS84_F * (2 - WGS84_F)


def to_ecef(lat: float, lon: float, alt: float = 0.0) -> Tuple[float, float, float]:
    la, lo = math.radians(lat), math.radians(lon)
    n = WGS84_A / math.sqrt(1 - WGS84_E2 * math.sin(la) ** 2)
    return ((n + alt) * math.cos(la) * math.cos(lo),
            (n + alt) * math.cos(la) * math.sin(lo),
            (n * (1 - WGS84_E2) + alt) * math.sin(la))


class LocalFrame:
    """East-North-Up tangent frame; engine coords x = east, z = -north."""

    def __init__(self, lat: float, lon: float):
        self.lat, self.lon = lat, lon
        self.o = to_ecef(lat, lon)
        la, lo = math.radians(lat), math.radians(lon)
        self.e = (-math.sin(lo), math.cos(lo), 0.0)
        self.n = (-math.sin(la) * math.cos(lo), -math.sin(la) * math.sin(lo), math.cos(la))

    def to_xz(self, lat: float, lon: float) -> Tuple[float, float]:
        p = to_ecef(lat, lon)
        d = (p[0] - self.o[0], p[1] - self.o[1], p[2] - self.o[2])
        east = d[0] * self.e[0] + d[1] * self.e[1] + d[2] * self.e[2]
        north = d[0] * self.n[0] + d[1] * self.n[1] + d[2] * self.n[2]
        return (east, -north)


# --- features --------------------------------------------------------------------------

@dataclass
class Building:
    id: int
    kind: int
    source: int
    height: float
    min_height: float
    levels: int
    name: str
    footprint: List[Tuple[float, float]]


@dataclass
class Road:
    id: int
    cls: int
    lanes: int
    width: float
    flags: int
    name: str
    points: List[Tuple[float, float]]


@dataclass
class Area:
    id: int
    kind: int
    source: int
    name: str
    polygon: List[Tuple[float, float]]


@dataclass
class POI:
    id: int
    kind: int
    name: str
    pos: Tuple[float, float]


@dataclass
class Chunk:
    cx: int
    cz: int
    buildings: List[Building] = field(default_factory=list)
    roads: List[Road] = field(default_factory=list)
    areas: List[Area] = field(default_factory=list)
    pois: List[POI] = field(default_factory=list)


# --- tag interpretation ----------------------------------------------------------------

_num = re.compile(r"[-+]?\d*\.?\d+")


def parse_length_m(v: Optional[str]) -> Optional[float]:
    """Parses OSM length values: '45', '45 m', '150 ft', "12'6\"". Returns metres."""
    if not v:
        return None
    s = v.strip().lower().replace(",", ".")
    try:
        if "'" in s or "ft" in s or "feet" in s:
            parts = _num.findall(s)
            if not parts:
                return None
            feet = float(parts[0])
            inches = float(parts[1]) if len(parts) > 1 and '"' in s else 0.0
            return (feet + inches / 12) * 0.3048
        m = _num.search(s)
        return float(m.group()) if m else None
    except ValueError:
        return None


def building_kind(tags: Dict[str, str]) -> int:
    b = tags.get("building", "yes")
    if tags.get("tourism") == "attraction" or "wikidata" in tags and tags.get("height"):
        return BUILDING_KIND["landmark"]
    if b in ("apartments", "residential", "house", "dormitory", "terrace", "detached"):
        return BUILDING_KIND["residential"]
    if b in ("office",):
        return BUILDING_KIND["office"]
    if b in ("retail", "supermarket", "kiosk"):
        return BUILDING_KIND["retail"]
    if b in ("commercial", "hotel"):
        return BUILDING_KIND["commercial"]
    if b in ("church", "cathedral", "synagogue", "mosque", "temple", "chapel"):
        return BUILDING_KIND["religious"]
    if b in ("train_station", "transportation", "parking"):
        return BUILDING_KIND["transport"]
    if b in ("public", "civic", "government", "school", "university", "hospital", "library", "museum"):
        return BUILDING_KIND["civic"]
    if b in ("industrial", "warehouse"):
        return BUILDING_KIND["industrial"]
    return BUILDING_KIND["other"]


def building_height(tags: Dict[str, str]) -> Tuple[float, float, int, int]:
    """Returns (height, min_height, levels, source flag)."""
    h = parse_length_m(tags.get("height")) or parse_length_m(tags.get("building:height"))
    mh = parse_length_m(tags.get("min_height")) or 0.0
    lv_raw = tags.get("building:levels")
    try:
        levels = int(float(lv_raw)) if lv_raw else 0
    except ValueError:
        levels = 0
    if h and h > 0:
        return h, mh, levels or max(1, round(h / 3.3)), SRC_MEASURED
    if levels > 0:
        return levels * 3.3 + 1.0, mh, levels, SRC_EST_HEIGHT
    return 12.0, mh, 0, SRC_EST_HEIGHT  # default estimate, flagged


def road_info(tags: Dict[str, str]) -> Optional[Tuple[int, int, float, int]]:
    hw = tags.get("highway")
    rw = tags.get("railway")
    cls = None
    if hw:
        cls = {"motorway": "motorway", "trunk": "primary", "primary": "primary", "secondary": "secondary",
               "tertiary": "tertiary", "unclassified": "residential", "residential": "residential",
               "living_street": "residential", "service": "service", "footway": "footway", "sidewalk": "footway",
               "pedestrian": "pedestrian", "cycleway": "cycleway", "steps": "steps", "path": "path",
               "track": "path", "motorway_link": "motorway", "primary_link": "primary", "secondary_link": "secondary",
               "trunk_link": "primary", "tertiary_link": "tertiary"}.get(hw)
    elif rw in ("rail", "light_rail"):
        cls = "rail"
    elif rw == "subway":
        cls = "subway"
    if cls is None:
        return None
    c = ROAD_CLASS[cls]
    lanes_raw = tags.get("lanes", "")
    try:
        lanes = max(0, min(12, int(float(lanes_raw)))) if lanes_raw else (2 if c <= 5 else 0)
    except ValueError:
        lanes = 2
    width = parse_length_m(tags.get("width")) or (lanes * 3.2 + 1 if c <= 4 and lanes else ROAD_DEFAULT_WIDTH[c])
    flags = 0
    if tags.get("bridge") and tags.get("bridge") != "no":
        flags |= FLAG_BRIDGE
    if tags.get("tunnel") and tags.get("tunnel") != "no" or (cls == "subway" and tags.get("tunnel") != "no"):
        flags |= FLAG_TUNNEL
    if tags.get("oneway") in ("yes", "1", "true"):
        flags |= FLAG_ONEWAY
    return c, lanes, float(width), flags


def area_kind(tags: Dict[str, str]) -> Optional[int]:
    if tags.get("leisure") in ("park", "garden", "playground", "dog_park"):
        return AREA_KIND["park"]
    if tags.get("natural") == "water" or tags.get("waterway") == "riverbank" or tags.get("water"):
        return AREA_KIND["water"]
    if tags.get("place") == "square" or (tags.get("highway") == "pedestrian" and tags.get("area") == "yes"):
        return AREA_KIND["plaza"]
    if tags.get("landuse") in ("grass", "meadow", "village_green") or tags.get("leisure") == "pitch":
        return AREA_KIND["grass"]
    if tags.get("natural") == "wood" or tags.get("landuse") == "forest":
        return AREA_KIND["forest"]
    if tags.get("natural") == "beach":
        return AREA_KIND["beach"]
    if tags.get("amenity") == "parking":
        return AREA_KIND["parking"]
    if tags.get("landuse") == "railway":
        return AREA_KIND["railyard"]
    return None


def poi_kind(tags: Dict[str, str]) -> Optional[int]:
    shop = tags.get("shop")
    if shop in ("clothes", "boutique", "fashion", "shoes"):
        return POI_KIND["clothingStore"]
    if shop in ("supermarket", "convenience", "grocery", "greengrocer", "deli"):
        return POI_KIND["groceryStore"]
    a = tags.get("amenity")
    if a == "cafe":
        return POI_KIND["cafe"]
    if a in ("restaurant", "fast_food"):
        return POI_KIND["restaurant"]
    if a == "ferry_terminal":
        return POI_KIND["ferryTerminal"]
    if tags.get("railway") == "subway_entrance":
        return POI_KIND["subwayEntrance"]
    if tags.get("highway") == "bus_stop":
        return POI_KIND["busStop"]
    if tags.get("aeroway") == "aerodrome":
        return POI_KIND["airport"]
    if tags.get("tourism") in ("attraction", "museum", "viewpoint"):
        return POI_KIND["landmark"]
    return None


# --- geometry helpers ------------------------------------------------------------------

def signed_area(poly: Sequence[Tuple[float, float]]) -> float:
    a = 0.0
    for i in range(len(poly)):
        x1, y1 = poly[i - 1]
        x2, y2 = poly[i]
        a += x1 * y2 - x2 * y1
    return a / 2


def centroid(poly: Sequence[Tuple[float, float]]) -> Tuple[float, float]:
    n = len(poly)
    return (sum(p[0] for p in poly) / n, sum(p[1] for p in poly) / n)


def clean_ring(pts: List[Tuple[float, float]]) -> List[Tuple[float, float]]:
    out: List[Tuple[float, float]] = []
    for p in pts:
        if not out or abs(out[-1][0] - p[0]) > 1e-3 or abs(out[-1][1] - p[1]) > 1e-3:
            out.append(p)
    if len(out) > 1 and abs(out[0][0] - out[-1][0]) < 1e-3 and abs(out[0][1] - out[-1][1]) < 1e-3:
        out.pop()
    return out


def densify(pts: List[Tuple[float, float]], max_len: float) -> List[Tuple[float, float]]:
    """Subdivides long segments so per-chunk splitting stays accurate."""
    out = [pts[0]]
    for a, b in zip(pts, pts[1:]):
        d = math.hypot(b[0] - a[0], b[1] - a[1])
        n = max(1, int(math.ceil(d / max_len)))
        for k in range(1, n + 1):
            t = k / n
            out.append((a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t))
    return out


def chunk_key(x: float, z: float, size: float) -> Tuple[int, int]:
    return (math.floor(x / size), math.floor(z / size))


# --- conversion ------------------------------------------------------------------------

class Converter:
    def __init__(self, origin_lat: float, origin_lon: float, chunk_size: float = 256.0,
                 bbox: Optional[Tuple[float, float, float, float]] = None):
        self.frame = LocalFrame(origin_lat, origin_lon)
        self.chunk_size = chunk_size
        self.bbox = bbox  # south, west, north, east
        self.chunks: Dict[Tuple[int, int], Chunk] = {}
        self.stats = {"buildings": 0, "buildings_measured_height": 0, "buildings_estimated_height": 0,
                      "roads": 0, "road_pieces": 0, "areas": 0, "pois": 0, "skipped": 0}

    def chunk(self, key: Tuple[int, int]) -> Chunk:
        if key not in self.chunks:
            self.chunks[key] = Chunk(*key)
        return self.chunks[key]

    def in_bbox(self, lat: float, lon: float) -> bool:
        if not self.bbox:
            return True
        s, w, n, e = self.bbox
        return s <= lat <= n and w <= lon <= e

    def add_building(self, b: Building) -> None:
        b.footprint = clean_ring(b.footprint)
        if len(b.footprint) < 3 or abs(signed_area(b.footprint)) < 4.0 or len(b.footprint) > 65535:
            self.stats["skipped"] += 1
            return
        cx, cz = centroid(b.footprint)
        self.chunk(chunk_key(cx, cz, self.chunk_size)).buildings.append(b)
        self.stats["buildings"] += 1
        self.stats["buildings_measured_height" if b.source == SRC_MEASURED else "buildings_estimated_height"] += 1

    def add_road(self, r: Road) -> None:
        if len(r.points) < 2:
            return
        self.stats["roads"] += 1
        r.points = densify(r.points, self.chunk_size / 4)
        # Split into per-chunk pieces by segment midpoint so streaming never loads giant lines.
        piece: List[Tuple[float, float]] = [r.points[0]]
        cur_key = None
        for i in range(1, len(r.points)):
            a, b = r.points[i - 1], r.points[i]
            k = chunk_key((a[0] + b[0]) / 2, (a[1] + b[1]) / 2, self.chunk_size)
            if cur_key is None:
                cur_key = k
            if k != cur_key:
                self._emit_road_piece(r, piece, cur_key)
                piece = [a]
                cur_key = k
            piece.append(b)
        if cur_key is not None:
            self._emit_road_piece(r, piece, cur_key)

    def _emit_road_piece(self, r: Road, pts: List[Tuple[float, float]], key: Tuple[int, int]) -> None:
        if len(pts) >= 2:
            self.chunk(key).roads.append(Road(r.id, r.cls, r.lanes, r.width, r.flags, r.name, list(pts)))
            self.stats["road_pieces"] += 1

    def add_area(self, a: Area) -> None:
        a.polygon = clean_ring(a.polygon)
        if len(a.polygon) < 3:
            return
        cx, cz = centroid(a.polygon)
        self.chunk(chunk_key(cx, cz, self.chunk_size)).areas.append(a)
        self.stats["areas"] += 1

    def add_poi(self, p: POI) -> None:
        self.chunk(chunk_key(p.pos[0], p.pos[1], self.chunk_size)).pois.append(p)
        self.stats["pois"] += 1

    # OSM ---------------------------------------------------------------------------

    def load_osm(self, osm: dict, skip_buildings: bool = False) -> None:
        nodes: Dict[int, Tuple[float, float]] = {}
        ways: Dict[int, dict] = {}
        for el in osm.get("elements", []):
            if el["type"] == "node":
                nodes[el["id"]] = (el["lat"], el["lon"])
            elif el["type"] == "way":
                ways[el["id"]] = el

        def way_xz(w: dict) -> List[Tuple[float, float]]:
            return [self.frame.to_xz(*nodes[n]) for n in w.get("nodes", []) if n in nodes]

        def way_in_bbox(w: dict) -> bool:
            pts = [nodes[n] for n in w.get("nodes", []) if n in nodes]
            return any(self.in_bbox(la, lo) for la, lo in pts)

        for el in osm.get("elements", []):
            tags = el.get("tags") or {}
            if not tags:
                continue
            t = el["type"]
            name = tags.get("name", "")[:200]
            if t == "node":
                k = poi_kind(tags)
                if k is not None and self.in_bbox(el["lat"], el["lon"]):
                    self.add_poi(POI(el["id"], k, name, self.frame.to_xz(el["lat"], el["lon"])))
                continue
            if t == "way":
                if not way_in_bbox(el):
                    continue
                pts = way_xz(el)
                closed = len(el.get("nodes", [])) > 3 and el["nodes"][0] == el["nodes"][-1]
                if "building" in tags and closed and not skip_buildings:
                    h, mh, lv, src = building_height(tags)
                    self.add_building(Building(el["id"], building_kind(tags), src, h, mh, lv, name, pts))
                    k = poi_kind(tags)
                    if k is not None:
                        self.add_poi(POI(el["id"], k, name, centroid(clean_ring(pts) or pts)))
                    continue
                ak = area_kind(tags)
                if ak is not None and closed:
                    self.add_area(Area(el["id"], ak, SRC_MEASURED, name, pts))
                    continue
                ri = road_info(tags)
                if ri is not None:
                    c, lanes, width, flags = ri
                    self.add_road(Road(el["id"], c, lanes, width, flags, name, pts))
                    continue
                k = poi_kind(tags)
                if k is not None and closed:
                    self.add_poi(POI(el["id"], k, name, centroid(clean_ring(pts) or pts)))
            elif t == "relation" and tags.get("type") == "multipolygon":
                # Outer rings only (inner courtyards are documented as a known limitation).
                outers = [m for m in el.get("members", []) if m.get("type") == "way" and m.get("role") == "outer"]
                for m in outers:
                    w = ways.get(m["ref"])
                    if not w or not way_in_bbox(w):
                        continue
                    pts = way_xz(w)
                    if "building" in tags and not skip_buildings:
                        h, mh, lv, src = building_height(tags)
                        self.add_building(Building(el["id"] * 16 + len(pts) % 16, building_kind(tags), src, h, mh, lv, name, pts))
                    else:
                        ak = area_kind(tags)
                        if ak is not None:
                            self.add_area(Area(el["id"], ak, SRC_MEASURED, name, pts))

    # GeoJSON footprints (NYC Open Data and similar) ----------------------------------

    def load_footprints_geojson(self, gj: dict) -> int:
        n = 0
        for i, f in enumerate(gj.get("features", [])):
            geom = f.get("geometry") or {}
            props = f.get("properties") or {}
            polys: List[List[List[float]]] = []
            if geom.get("type") == "Polygon":
                polys = [geom["coordinates"][0]]
            elif geom.get("type") == "MultiPolygon":
                polys = [p[0] for p in geom["coordinates"]]
            # NYC dataset heights are in feet: heightroof / height_roof; groundelev in feet.
            hft = props.get("heightroof") or props.get("height_roof")
            h_m = float(hft) * 0.3048 if hft not in (None, "") else None
            src = SRC_MEASURED if h_m and h_m > 0 else SRC_EST_HEIGHT
            bid = int(props.get("bin") or props.get("BIN") or props.get("doitt_id") or (1 << 41) + i)
            for ring in polys:
                if not ring or not any(self.in_bbox(lat, lon) for lon, lat in ring):
                    continue
                pts = [self.frame.to_xz(lat, lon) for lon, lat in ring]
                self.add_building(Building(bid, BUILDING_KIND["other"], src, h_m if h_m and h_m > 0 else 12.0, 0.0,
                                           max(0, round((h_m or 0) / 3.3)), str(props.get("name", ""))[:200], pts))
                n += 1
        return n

    # Output --------------------------------------------------------------------------

    def build_pack(self, region_id: str, name: str, attribution: str) -> bytes:
        return write_pack(self.frame.lat, self.frame.lon, self.chunk_size, region_id, name, attribution,
                          sorted(self.chunks.values(), key=lambda c: (c.cx, c.cz)))


# --- binary writer / reader (ELRP v1) ----------------------------------------------------

def _str(s: str) -> bytes:
    b = s.encode("utf-8")[:65535]
    return struct.pack("<H", len(b)) + b


def _pts(pts: Sequence[Tuple[float, float]]) -> bytes:
    pts = list(pts)[:65535]
    return struct.pack("<H", len(pts)) + b"".join(struct.pack("<ff", x, z) for x, z in pts)


def encode_chunk(c: Chunk) -> bytes:
    out = [struct.pack("<I", len(c.buildings))]
    for b in c.buildings:
        out.append(struct.pack("<QBBffH", b.id & 0xFFFFFFFFFFFFFFFF, b.kind, b.source, b.height, b.min_height,
                               max(0, min(65535, b.levels))))
        out.append(_str(b.name))
        out.append(_pts(b.footprint))
    out.append(struct.pack("<I", len(c.roads)))
    for r in c.roads:
        out.append(struct.pack("<QBBfB", r.id, r.cls, r.lanes, r.width, r.flags))
        out.append(_str(r.name))
        out.append(_pts(r.points))
    out.append(struct.pack("<I", len(c.areas)))
    for a in c.areas:
        out.append(struct.pack("<QBB", a.id, a.kind, a.source))
        out.append(_str(a.name))
        out.append(_pts(a.polygon))
    out.append(struct.pack("<I", len(c.pois)))
    for p in c.pois:
        out.append(struct.pack("<QB", p.id, p.kind))
        out.append(_str(p.name))
        out.append(struct.pack("<ff", p.pos[0], p.pos[1]))
    return b"".join(out)


def write_pack(lat: float, lon: float, chunk_size: float, region_id: str, name: str, attribution: str,
               chunks: List[Chunk]) -> bytes:
    head = b"ELRP" + struct.pack("<HHddf", 1, 0, lat, lon, chunk_size) + _str(region_id) + _str(name) + _str(attribution)
    head += struct.pack("<I", len(chunks))
    payloads = [encode_chunk(c) for c in chunks]
    offset = len(head) + len(chunks) * 20
    index = b""
    for c, p in zip(chunks, payloads):
        index += struct.pack("<iiQI", c.cx, c.cz, offset, len(p))
        offset += len(p)
    return head + index + b"".join(payloads)


class Reader:
    def __init__(self, data: bytes, off: int = 0):
        self.d, self.o = data, off

    def take(self, fmt: str):
        v = struct.unpack_from(fmt, self.d, self.o)
        self.o += struct.calcsize(fmt)
        return v

    def s(self) -> str:
        (n,) = self.take("<H")
        v = self.d[self.o:self.o + n].decode("utf-8")
        self.o += n
        return v

    def pts(self) -> List[Tuple[float, float]]:
        (n,) = self.take("<H")
        return [self.take("<ff") for _ in range(n)]


def read_pack(data: bytes) -> dict:
    if data[:4] != b"ELRP":
        raise ValueError("bad magic")
    r = Reader(data, 4)
    version, flags, lat, lon, size = r.take("<HHddf")
    if version != 1:
        raise ValueError(f"unsupported version {version}")
    region_id, name, attribution = r.s(), r.s(), r.s()
    (count,) = r.take("<I")
    index = [r.take("<iiQI") for _ in range(count)]
    chunks = []
    for cx, cz, off, ln in index:
        cr = Reader(data, off)
        c = Chunk(cx, cz)
        (nb,) = cr.take("<I")
        for _ in range(nb):
            bid, kind, src, h, mh, lv = cr.take("<QBBffH")
            c.buildings.append(Building(bid, kind, src, h, mh, lv, cr.s(), cr.pts()))
        (nr,) = cr.take("<I")
        for _ in range(nr):
            rid, cls, lanes, width, fl = cr.take("<QBBfB")
            c.roads.append(Road(rid, cls, lanes, width, fl, cr.s(), cr.pts()))
        (na,) = cr.take("<I")
        for _ in range(na):
            aid, kind, src = cr.take("<QBB")
            c.areas.append(Area(aid, kind, src, cr.s(), cr.pts()))
        (np_,) = cr.take("<I")
        for _ in range(np_):
            pid, kind = cr.take("<QB")
            nm = cr.s()
            c.pois.append(POI(pid, kind, nm, cr.take("<ff")))
        if cr.o != off + ln:
            raise ValueError(f"chunk ({cx},{cz}) length mismatch")
        chunks.append(c)
    return {"version": version, "flags": flags, "origin": (lat, lon), "chunk_size": size, "region_id": region_id,
            "name": name, "attribution": attribution, "chunks": chunks}


# --- Overpass ---------------------------------------------------------------------------

def overpass_query(bbox: Tuple[float, float, float, float]) -> str:
    s, w, n, e = bbox
    b = f"({s},{w},{n},{e})"
    return f"""[out:json][timeout:180];
(
  way["building"]{b};
  relation["building"]["type"="multipolygon"]{b};
  way["highway"]{b};
  way["railway"~"^(rail|subway|light_rail)$"]{b};
  way["leisure"~"^(park|garden|playground|pitch|dog_park)$"]{b};
  relation["leisure"="park"]{b};
  way["natural"~"^(water|wood|beach)$"]{b};
  way["landuse"~"^(grass|forest|railway|meadow|village_green)$"]{b};
  way["place"="square"]{b};
  way["amenity"="parking"]{b};
  node["shop"]{b};
  node["amenity"~"^(cafe|restaurant|fast_food|ferry_terminal)$"]{b};
  node["railway"="subway_entrance"]{b};
  node["highway"="bus_stop"]{b};
  node["tourism"~"^(attraction|museum|viewpoint)$"]{b};
);
out body;
>;
out skel qt;"""


def fetch(bbox: Tuple[float, float, float, float], retries: int = 3) -> dict:
    q = overpass_query(bbox)
    last: Optional[Exception] = None
    for attempt in range(retries):
        for ep in OVERPASS_ENDPOINTS:
            try:
                req = urllib.request.Request(ep, data=urllib.parse.urlencode({"data": q}).encode(),
                                             headers={"User-Agent": "EarthGenesis/0.1 (open-source map converter)"})
                with urllib.request.urlopen(req, timeout=240) as resp:
                    return json.loads(resp.read().decode("utf-8"))
            except Exception as ex:  # noqa: BLE001 — report and try the next mirror
                last = ex
                print(f"overpass {ep} failed: {ex}", file=sys.stderr)
        time.sleep(5 * (attempt + 1))
    raise RuntimeError(f"Overpass download failed: {last}")


# --- CLI --------------------------------------------------------------------------------

def parse_bbox(s: str) -> Tuple[float, float, float, float]:
    v = [float(x) for x in s.split(",")]
    if len(v) != 4 or v[0] >= v[2] or v[1] >= v[3]:
        raise argparse.ArgumentTypeError("bbox must be south,west,north,east")
    return v[0], v[1], v[2], v[3]


def cmd_fetch(a: argparse.Namespace) -> int:
    data = fetch(a.bbox)
    with open(a.out, "w", encoding="utf-8") as f:
        json.dump(data, f)
    print(f"fetched {len(data.get('elements', []))} OSM elements -> {a.out}")
    return 0


def cmd_convert(a: argparse.Namespace) -> int:
    s, w, n, e = a.bbox
    olat, olon = (a.origin if a.origin else ((s + n) / 2, (w + e) / 2))
    conv = Converter(olat, olon, a.chunk_size, a.bbox)
    sources = []
    footprints = 0
    if a.footprints:
        with open(a.footprints, encoding="utf-8") as f:
            footprints = conv.load_footprints_geojson(json.load(f))
        sources.append("Building footprints GeoJSON: " + (a.footprints_attribution or "see manifest"))
    with open(a.osm, encoding="utf-8") as f:
        conv.load_osm(json.load(f), skip_buildings=footprints > 0)
    sources.insert(0, OSM_ATTRIBUTION)
    attribution = " | ".join(sources)
    pack = conv.build_pack(a.region_id, a.name, attribution)
    with open(a.out, "wb") as f:
        f.write(pack)
    manifest = {
        "format": "ELRP", "formatVersion": 1, "tool": f"EarthGenesis {VERSION}",
        "regionID": a.region_id, "name": a.name, "bbox": {"south": s, "west": w, "north": n, "east": e},
        "origin": {"lat": olat, "lon": olon}, "chunkSize": a.chunk_size, "chunkCount": len(conv.chunks),
        "sizeBytes": len(pack), "sha256": hashlib.sha256(pack).hexdigest(), "attribution": attribution,
        "license": "ODbL-1.0 (OpenStreetMap-derived data)", "isProcedural": False,
        "generatedAt": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()), "stats": conv.stats,
        "notes": ["Building heights without OSM height tags are estimated from building:levels or a 12 m default "
                  "and flagged source=1 (measured footprint, estimated height).",
                  "Multipolygon inner rings (courtyards) are not yet represented."],
    }
    with open(a.manifest or (a.out + ".json"), "w", encoding="utf-8") as f:
        json.dump(manifest, f, indent=2)
    print(json.dumps({"out": a.out, **conv.stats, "chunks": len(conv.chunks), "bytes": len(pack)}))
    if conv.stats["buildings"] == 0 and a.require_buildings:
        print("error: no buildings converted", file=sys.stderr)
        return 2
    return 0


def cmd_inspect(a: argparse.Namespace) -> int:
    with open(a.pack, "rb") as f:
        p = read_pack(f.read())
    nb = sum(len(c.buildings) for c in p["chunks"])
    nr = sum(len(c.roads) for c in p["chunks"])
    na = sum(len(c.areas) for c in p["chunks"])
    npo = sum(len(c.pois) for c in p["chunks"])
    print(json.dumps({"region": p["region_id"], "name": p["name"], "chunks": len(p["chunks"]), "buildings": nb,
                      "roads": nr, "areas": na, "pois": npo, "attribution": p["attribution"]}, indent=2))
    return 0


def main(argv: Optional[Sequence[str]] = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)
    f = sub.add_parser("fetch")
    f.add_argument("--bbox", type=parse_bbox, required=True)
    f.add_argument("--out", required=True)
    f.set_defaults(fn=cmd_fetch)
    c = sub.add_parser("convert")
    c.add_argument("--osm", required=True)
    c.add_argument("--bbox", type=parse_bbox, required=True)
    c.add_argument("--origin", type=lambda s: tuple(float(x) for x in s.split(",")))
    c.add_argument("--chunk-size", type=float, default=256.0)
    c.add_argument("--region-id", required=True)
    c.add_argument("--name", required=True)
    c.add_argument("--footprints")
    c.add_argument("--footprints-attribution")
    c.add_argument("--out", required=True)
    c.add_argument("--manifest")
    c.add_argument("--require-buildings", action="store_true")
    c.set_defaults(fn=cmd_convert)
    i = sub.add_parser("inspect")
    i.add_argument("pack")
    i.set_defaults(fn=cmd_inspect)
    a = ap.parse_args(argv)
    return a.fn(a)


if __name__ == "__main__":
    sys.exit(main())
