#!/usr/bin/env python3
"""Generate the bundled piste-area / lift overlay for a resort.

Usage:
    python3 tool/fetch_pistes.py                      # fetch from Overpass
    python3 tool/fetch_pistes.py --from-legacy FILE   # offline fallback

Writes assets/madarao_pistes.geojson. Never hand-edit that file; change
this script and regenerate.

Source filter (OpenStreetMap, bbox below):
  * pistes: ways with piste:type=downhill or piste:type=snow_park
    (ski_jump and other piste types are dropped)
  * lifts:  ways with aerialway=chair_lift that have a name
    (stations and other aerialway types are dropped)

Geometry pipeline (all in metres, UTM 54N / EPSG:32654):
  1. Real piste polygons: closed piste ways (first == last vertex) are
     used as areas as they are.
  2. Ribbons: every other piste centerline is buffered with round caps
     and joins to RIBBON_WIDTH_M[difficulty] (full width). A centerline
     is skipped when more than SKIP_INSIDE_FRACTION of its length lies
     inside a real polygon with the same name.
  3. All shapes of one difficulty are merged into a single geometry
     (translucent fills must not overlap, or junctions darken and
     flutter_map's batched paths can show fill-rule artefacts), then
     simplified by SIMPLIFY_TOLERANCE_M and rounded to 5 decimals.

Output features:
  * piste areas: Polygon / MultiPolygon,
    {kind: "piste", difficulty, source}
    source is "osm_area" (only real polygons), "buffered" (only ribbons)
    or "mixed" (both merged into one difficulty geometry).
    Names are dropped: a merged shape has no single name.
  * lifts: LineString, {kind: "lift", name, aerialway}

--from-legacy reads the pre-2026-12 LineString-only asset format
(e.g. `git show 5df7a46:assets/madarao_pistes.geojson > /tmp/legacy.json`),
which was produced with the same OSM filter, and treats its closed piste
rings as real polygons. Use it only when Overpass is unreachable.

Developer-machine dependencies: shapely, pyproj (not needed by the app
or CI).
"""
import argparse
import json
import sys
import urllib.parse
import urllib.request
from collections import defaultdict
from pathlib import Path

import numpy as np
import shapely
from pyproj import Transformer
from shapely.geometry import LineString, MultiPolygon, Polygon, mapping
from shapely.geometry.polygon import orient
from shapely.ops import unary_union

# Madarao Mountain Resort incl. the Tangram side (same bbox as
# tool/fetch_terrain_tiles.py).
LAT_SOUTH, LAT_NORTH = 36.80, 36.92
LON_WEST, LON_EAST = 138.21, 138.36

OVERPASS_URL = "https://overpass-api.de/api/interpreter"
UTM_EPSG = 32654  # UTM zone 54N, metres

# Full ribbon width per difficulty, metres. Guesses; tune on a device.
RIBBON_WIDTH_M = {
    "easy": 40.0,
    "intermediate": 35.0,
    "advanced": 30.0,
    "expert": 30.0,
    "freeride": 30.0,
    None: 30.0,  # untagged
}
QUAD_SEGS = 4  # segments per quarter circle for round caps/joins
SKIP_INSIDE_FRACTION = 0.7
SIMPLIFY_TOLERANCE_M = 2.0
DECIMALS = 5

# Draw order (easy first, so harder runs are tinted on top).
DIFFICULTY_ORDER = ["easy", "intermediate", "advanced", "expert", "freeride", None]

OUT_PATH = Path(__file__).resolve().parent.parent / "assets" / "madarao_pistes.geojson"

_to_utm = Transformer.from_crs(4326, UTM_EPSG, always_xy=True)
_to_wgs = Transformer.from_crs(UTM_EPSG, 4326, always_xy=True)


def transform(transformer, geom):
    """Reprojects a shapely geometry with a pyproj transformer."""
    return shapely.transform(
        geom, lambda xy: np.column_stack(transformer.transform(xy[:, 0], xy[:, 1]))
    )


# ----------------------------------------------------------------------
# Input
# ----------------------------------------------------------------------

def fetch_overpass():
    """Returns (pistes, lifts) from Overpass.

    piste: {"name", "difficulty", "coords": [(lon, lat), ...]}
    lift:  {"name", "aerialway", "coords": [(lon, lat), ...]}
    """
    bbox = f"{LAT_SOUTH},{LON_WEST},{LAT_NORTH},{LON_EAST}"
    query = (
        "[out:json][timeout:60];("
        f'way["piste:type"~"^(downhill|snow_park)$"]({bbox});'
        f'way["aerialway"="chair_lift"]["name"]({bbox});'
        ");out geom;"
    )
    data = urllib.parse.urlencode({"data": query}).encode()
    req = urllib.request.Request(
        OVERPASS_URL, data=data, headers={"User-Agent": "yukiai-piste-fetch"}
    )
    with urllib.request.urlopen(req, timeout=120) as resp:
        payload = json.load(resp)
    if "elements" not in payload:
        raise RuntimeError(f"unexpected Overpass response: {str(payload)[:200]}")
    pistes, lifts = [], []
    for el in payload["elements"]:
        tags = el.get("tags", {})
        coords = [(p["lon"], p["lat"]) for p in el.get("geometry", [])]
        if len(coords) < 2:
            continue
        if tags.get("piste:type") in ("downhill", "snow_park"):
            pistes.append({
                "name": tags.get("piste:name") or tags.get("name"),
                "difficulty": tags.get("piste:difficulty"),
                "coords": coords,
            })
        elif tags.get("aerialway") == "chair_lift" and tags.get("name"):
            lifts.append({
                "name": tags["name"],
                "aerialway": "chair_lift",
                "coords": coords,
            })
    return pistes, lifts


def read_legacy(path):
    """Reads the old LineString-only asset (same OSM filter)."""
    geojson = json.loads(Path(path).read_text(encoding="utf-8"))
    pistes, lifts = [], []
    for f in geojson["features"]:
        g, p = f["geometry"], f["properties"]
        if g["type"] != "LineString":
            raise ValueError(f"{path} is not in the legacy LineString format")
        coords = [tuple(c[:2]) for c in g["coordinates"]]
        if p.get("kind") == "lift":
            lifts.append({
                "name": p.get("name"),
                "aerialway": p.get("aerialway", "chair_lift"),
                "coords": coords,
            })
        else:
            pistes.append({
                "name": p.get("name"),
                "difficulty": p.get("difficulty"),
                "coords": coords,
            })
    return pistes, lifts


# ----------------------------------------------------------------------
# Geometry
# ----------------------------------------------------------------------

def _is_closed(coords):
    return len(coords) >= 4 and coords[0] == coords[-1]


def build_areas(pistes):
    """Returns [(difficulty, geometry_wgs84, source)] in draw order."""
    real = defaultdict(list)     # difficulty -> [Polygon (UTM)]
    real_by_name = defaultdict(list)  # (name, difficulty) -> [Polygon]
    lines = []
    for p in pistes:
        if _is_closed(p["coords"]):
            poly = transform(_to_utm, Polygon(p["coords"])).buffer(0)
            if poly.is_empty:
                continue
            real[p["difficulty"]].append(poly)
            if p["name"]:
                real_by_name[(p["name"], p["difficulty"])].append(poly)
        else:
            lines.append(p)

    ribbons = defaultdict(list)
    skipped = 0
    for p in lines:
        line = transform(_to_utm, LineString(p["coords"]))
        same_name = real_by_name.get((p["name"], p["difficulty"])) if p["name"] else None
        if same_name and line.length > 0:
            inside = line.intersection(unary_union(same_name)).length / line.length
            if inside > SKIP_INSIDE_FRACTION:
                skipped += 1
                continue
        width = RIBBON_WIDTH_M.get(p["difficulty"], RIBBON_WIDTH_M[None])
        ribbons[p["difficulty"]].append(
            line.buffer(width / 2, quad_segs=QUAD_SEGS, cap_style="round", join_style="round")
        )

    print(f"input: {sum(map(len, real.values()))} real polygons, "
          f"{len(lines)} centerlines ({skipped} skipped as covered by a same-name polygon)")

    out = []
    known = set(DIFFICULTY_ORDER)
    extra = sorted({d for d in list(real) + list(ribbons) if d not in known}, key=str)
    for diff in DIFFICULTY_ORDER + extra:
        shapes = real.get(diff, []) + ribbons.get(diff, [])
        if not shapes:
            continue
        if real.get(diff) and ribbons.get(diff):
            source = "mixed"
        elif real.get(diff):
            source = "osm_area"
        else:
            source = "buffered"
        merged = unary_union(shapes).simplify(SIMPLIFY_TOLERANCE_M, preserve_topology=True)
        out.append((diff, transform(_to_wgs, merged), source))
    return out


def _round_ring(ring):
    pts = [[round(x, DECIMALS), round(y, DECIMALS)] for x, y in ring]
    # Drop consecutive duplicates created by rounding; keep the ring closed.
    dedup = [pts[0]]
    for pt in pts[1:]:
        if pt != dedup[-1]:
            dedup.append(pt)
    if dedup[0] != dedup[-1]:
        dedup.append(dedup[0])
    return dedup


def _polygon_coords(poly):
    poly = orient(poly, sign=1.0)  # RFC 7946: exterior CCW, holes CW
    rings = [_round_ring(poly.exterior.coords)]
    rings += [_round_ring(r.coords) for r in poly.interiors]
    return [r for r in rings if len(r) >= 4]


def area_geometry(geom):
    polys = list(geom.geoms) if isinstance(geom, MultiPolygon) else [geom]
    parts = [c for c in (_polygon_coords(p) for p in polys if not p.is_empty) if c]
    if len(parts) == 1:
        return {"type": "Polygon", "coordinates": parts[0]}
    return {"type": "MultiPolygon", "coordinates": parts}


def lift_geometry(coords):
    pts = [[round(x, DECIMALS), round(y, DECIMALS)] for x, y in coords]
    return {"type": "LineString", "coordinates": pts}


# ----------------------------------------------------------------------
# Main
# ----------------------------------------------------------------------

def _count_vertices(geometry):
    t, c = geometry["type"], geometry["coordinates"]
    if t == "LineString":
        return len(c)
    if t == "Polygon":
        return sum(len(r) for r in c)
    return sum(len(r) for poly in c for r in poly)


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--from-legacy", metavar="FILE",
                    help="read the old LineString-only asset instead of Overpass")
    ap.add_argument("--out", default=str(OUT_PATH))
    args = ap.parse_args()

    if args.from_legacy:
        pistes, lifts = read_legacy(args.from_legacy)
        print(f"source: legacy asset {args.from_legacy}")
    else:
        pistes, lifts = fetch_overpass()
        print(f"source: Overpass {OVERPASS_URL}")

    features = []
    for diff, geom, source in build_areas(pistes):
        features.append({
            "type": "Feature",
            "properties": {"kind": "piste", "difficulty": diff, "source": source},
            "geometry": area_geometry(geom),
        })
    for lift in lifts:
        features.append({
            "type": "Feature",
            "properties": {"kind": "lift", "name": lift["name"], "aerialway": lift["aerialway"]},
            "geometry": lift_geometry(lift["coords"]),
        })

    # One feature per line keeps regeneration diffs reviewable.
    body = ",\n".join(json.dumps(f, ensure_ascii=False, separators=(",", ":")) for f in features)
    text = '{"type":"FeatureCollection","features":[\n' + body + "\n]}\n"
    out = Path(args.out)
    out.write_text(text, encoding="utf-8")

    for f in features:
        p, g = f["properties"], f["geometry"]
        parts = len(g["coordinates"]) if g["type"] == "MultiPolygon" else 1
        label = p.get("difficulty") if p["kind"] == "piste" else p["name"]
        print(f"  {p['kind']:5} {str(label):14} {g['type']:12} parts={parts:3} "
              f"vertices={_count_vertices(g)}")
    area_v = sum(_count_vertices(f["geometry"]) for f in features if f["properties"]["kind"] == "piste")
    lift_v = sum(_count_vertices(f["geometry"]) for f in features if f["properties"]["kind"] == "lift")
    print(f"wrote {out}: {out.stat().st_size / 1024:.1f} KB, "
          f"area vertices {area_v}, lift vertices {lift_v}, "
          f"{len(features)} features")
    return 0


if __name__ == "__main__":
    sys.exit(main())
