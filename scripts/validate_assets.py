#!/usr/bin/env python3
"""Validates asset/license manifests, wardrobe packs and region manifests. Exit 1 on error."""
import glob
import json
import os
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
errors = []


def err(msg):
    errors.append(msg)
    print("ERROR:", msg)


def load(path):
    try:
        with open(path, encoding="utf-8") as f:
            return json.load(f)
    except Exception as ex:  # noqa: BLE001
        err(f"{path}: invalid JSON ({ex})")
        return None


lic = load(os.path.join(ROOT, "Assets", "LICENSES.json"))
if lic:
    ids = set()
    for a in lic.get("assets", []):
        for k in ("id", "description", "author", "license", "source", "redistributable"):
            if k not in a or a[k] in ("", None):
                err(f"LICENSES.json: asset {a.get('id', '?')} missing '{k}'")
        if a.get("id") in ids:
            err(f"LICENSES.json: duplicate id {a['id']}")
        ids.add(a.get("id"))
        if a.get("redistributable") is not True:
            err(f"LICENSES.json: {a.get('id')} is not redistributable and must not ship")

SLOTS = {"top", "bottom", "fullBody", "outerwear", "footwear", "accessory", "hair"}
SHAPE_KEYS = {"torsoLength", "neckline", "sleeveLength", "legLength", "thickness", "flare", "splitLegs",
              "shaftHeight", "heelHeight", "hairLength", "hairVolume", "hairCurl", "bangs", "ponytail", "bun"}
for path in glob.glob(os.path.join(ROOT, "Assets", "WardrobePacks", "*.json")):
    pack = load(path)
    if not pack:
        continue
    for k in ("packID", "name", "license", "items"):
        if k not in pack:
            err(f"{path}: missing {k}")
    for it in pack.get("items", []):
        if it.get("slot") not in SLOTS:
            err(f"{path}: item {it.get('id')} has invalid slot")
        missing = SHAPE_KEYS - set((it.get("shape") or {}).keys())
        if missing:
            err(f"{path}: item {it.get('id')} shape missing {sorted(missing)}")
        for k in ("id", "name", "categories", "material", "pattern", "defaultColor", "secondaryColor", "priceCents",
                  "colorCustomizable", "sourcePack"):
            if k not in it:
                err(f"{path}: item {it.get('id')} missing {k}")

for path in glob.glob(os.path.join(ROOT, "App", "Resources", "Regions", "*.elrp.json")):
    m = load(path)
    if not m:
        continue
    for k in ("regionID", "attribution", "license", "sha256", "chunkCount", "isProcedural"):
        if k not in m:
            err(f"{path}: missing {k}")
    pack = path[:-5]
    if not os.path.exists(pack):
        err(f"{path}: pack file {os.path.basename(pack)} missing")
    elif "OpenStreetMap" not in m.get("attribution", "") and not m.get("isProcedural"):
        err(f"{path}: OSM-derived pack lacks attribution")

print("asset validation:", "FAILED" if errors else "OK", f"({len(errors)} error(s))")
sys.exit(1 if errors else 0)
