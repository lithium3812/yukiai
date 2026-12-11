#!/usr/bin/env python3
"""Generate the bundled piste-area / lift overlay for a resort.

Usage (from the repo root, inside the tool venv; see tool/requirements.txt):
    python tool/fetch_pistes.py --resort madarao                  # live Overpass
    python tool/fetch_pistes.py --resort madarao --save-raw DIR   # ...and keep the raw response
    python tool/fetch_pistes.py --resort madarao --from-raw DIR   # offline, from DIR/<id>.overpass.json
    python tool/fetch_pistes.py --resort madarao --from-legacy FILE

Per-resort settings (selection bbox, output path) come from
tool/resorts.json. Writes the resort's pistes.out (e.g.
assets/madarao_pistes.geojson). Never hand-edit that file; change this
script or resorts.json and regenerate.

Source filter (OpenStreetMap, the resort's select.bbox):
  * pistes: ways with piste:type=downhill or piste:type=snow_park
    (ski_jump and other piste types are dropped)
  * lifts:  ways with aerialway=chair_lift that have a name
    (stations and other aerialway types are dropped)

Overpass endpoints: tried in order until one returns elements;
--overpass-url (repeatable) replaces the default list. overpass-api.de
bans some hosts (including the development VM); the maps.mail.ru mirror
is the fallback. --save-raw DIR stores the verbatim response as
DIR/<id>.overpass.json; --from-raw DIR regenerates from it offline, with
byte-identical output for the same input.

Geometry pipeline (all in metres, WGS84 / UTM north, zone from the centre
longitude of select.bbox: EPSG 32600 + zone; Madarao is 54N, EPSG:32654):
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
rings as real polygons. Prefer --from-raw; legacy input exists only for
Madarao.

Dependencies: tool/requirements.txt (shapely, pyproj, numpy; not needed
by the app or its CI). Runs on any OS with Python 3.10+.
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

import resort_config

# Tried in order; the first endpoint that returns elements wins.
DEFAULT_OVERPASS_URLS = [
    "https://overpass-api.de/api/interpreter",
    "https://maps.mail.ru/osm/tools/overpass/api/interpreter",
]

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


def utm_transformers(lon):
    """(to_utm, to_wgs) for the UTM north zone containing lon."""
    epsg = resort_config.utm_epsg_north(lon)
    return (Transformer.from_crs(4326, epsg, always_xy=True),
            Transformer.from_crs(epsg, 4326, always_xy=True))


def transform(transformer, geom):
    """Reprojects a shapely geometry with a pyproj transformer."""
    return shapely.transform(
        geom, lambda xy: np.column_stack(transformer.transform(xy[:, 0], xy[:, 1]))
    )


# ----------------------------------------------------------------------
# Input
# ----------------------------------------------------------------------

def overpass_query(bbox):
    b = bbox.overpass()
    return (
        "[out:json][timeout:60];("
        f'way["piste:type"~"^(downhill|snow_park)$"]({b});'
        f'way["aerialway"="chair_lift"]["name"]({b});'
        ");out geom;"
    )


def fetch_overpass_raw(bbox, urls):
    """Returns (raw_bytes, url) from the first endpoint that answers with
    elements. Raises RuntimeError if every endpoint fails."""
    data = urllib.parse.urlencode({"data": overpass_query(bbox)}).encode()
    errors = []
    for url in urls:
        req = urllib.request.Request(
            url, data=data, headers={"User-Agent": "yukiai-piste-fetch"}
        )
        try:
            with urllib.request.urlopen(req, timeout=120) as resp:
                raw = resp.read()
            payload = json.loads(raw)
            if "elements" not in payload:
                raise RuntimeError(f"unexpected Overpass response: {str(payload)[:200]}")
        except Exception as e:  # noqa: BLE001 - try the next endpoint
            msg = f"{type(e).__name__}: {str(e)[:200]}"
            print(f"overpass {url} failed: {msg}", file=sys.stderr)
            errors.append(f"{url}: {msg}")
            continue
        return raw, url
    raise RuntimeError("all Overpass endpoints failed:\n  " + "\n  ".join(errors))


def parse_overpass(payload):
    """Returns (pistes, lifts) from an Overpass JSON payload.

    piste: {"name", "difficulty", "coords": [(lon, lat), ...]}
    lift:  {"name", "aerialway", "coords": [(lon, lat), ...]}
    """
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


def raw_path(raw_dir, resort_id):
    return Path(raw_dir) / f"{resort_id}.overpass.json"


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


def build_areas(pistes, to_utm, to_wgs):
    """Returns [(difficulty, geometry_wgs84, source)] in draw order.

    to_utm / to_wgs: pyproj transformers for the resort's UTM zone.
    """
    real = defaultdict(list)     # difficulty -> [Polygon (UTM)]
    real_by_name = defaultdict(list)  # (name, difficulty) -> [Polygon]
    lines = []
    for p in pistes:
        if _is_closed(p["coords"]):
            poly = transform(to_utm, Polygon(p["coords"])).buffer(0)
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
        line = transform(to_utm, LineString(p["coords"]))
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
        out.append((diff, transform(to_wgs, merged), source))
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
    ap.add_argument("--resort", required=True, metavar="ID",
                    help="resort id in tool/resorts.json")
    src = ap.add_mutually_exclusive_group()
    src.add_argument("--from-raw", metavar="DIR",
                     help="read DIR/<id>.overpass.json instead of Overpass")
    src.add_argument("--from-legacy", metavar="FILE",
                     help="read the old LineString-only asset instead of Overpass")
    ap.add_argument("--save-raw", metavar="DIR",
                    help="also write the verbatim Overpass response to DIR/<id>.overpass.json")
    ap.add_argument("--overpass-url", action="append", metavar="URL",
                    help="Overpass endpoint; repeat for a fallback list "
                         "(default: " + ", ".join(DEFAULT_OVERPASS_URLS) + ")")
    ap.add_argument("--out", help="output path (default: the resort's pistes.out)")
    args = ap.parse_args()
    if args.save_raw and (args.from_raw or args.from_legacy):
        ap.error("--save-raw needs a live Overpass fetch")

    resort = resort_config.load_resort(args.resort)
    bbox = resort_config.select_bbox(resort)
    to_utm, to_wgs = utm_transformers(bbox.center_lon)
    print(f"resort: {resort['id']}, bbox {bbox.overpass()}, "
          f"UTM EPSG:{resort_config.utm_epsg_north(bbox.center_lon)}")

    if args.from_legacy:
        pistes, lifts = read_legacy(args.from_legacy)
        print(f"source: legacy asset {args.from_legacy}")
    elif args.from_raw:
        path = raw_path(args.from_raw, resort["id"])
        if not path.is_file():
            print(f"no raw Overpass response at {path} (create one with --save-raw)",
                  file=sys.stderr)
            return 1
        pistes, lifts = parse_overpass(json.loads(path.read_bytes()))
        print(f"source: raw {path}")
    else:
        try:
            raw, url = fetch_overpass_raw(bbox, args.overpass_url or DEFAULT_OVERPASS_URLS)
        except RuntimeError as e:
            print(e, file=sys.stderr)
            return 1
        print(f"source: Overpass {url}")
        if args.save_raw:
            path = raw_path(args.save_raw, resort["id"])
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(raw)
            print(f"saved raw response to {path}")
        pistes, lifts = parse_overpass(json.loads(raw))

    features = []
    for diff, geom, source in build_areas(pistes, to_utm, to_wgs):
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
    out = Path(args.out) if args.out else resort_config.repo_path(resort["pistes"]["out"])
    out.parent.mkdir(parents=True, exist_ok=True)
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
