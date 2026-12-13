#!/usr/bin/env python3
"""Generate the bundled piste-area / lift overlay for a resort.

Usage (from the repo root, inside the tool venv; see tool/requirements.txt):
    python tool/fetch_pistes.py --resort madarao                  # live Overpass
    python tool/fetch_pistes.py --resort madarao --save-raw DIR   # ...and keep the raw response
    python tool/fetch_pistes.py --resort madarao --from-raw DIR   # offline, from DIR/<id>.overpass.json + <id>.dem.json
    python tool/fetch_pistes.py --resort madarao --from-raw DIR --refresh-dem  # re-sample the DEM live
    python tool/fetch_pistes.py --resort madarao --from-legacy FILE
    python tool/fetch_pistes.py --propose SEED --raw-file FILE      # cluster proposal
    python tool/fetch_pistes.py --propose SEED --bbox S,W,N,E       # ...from live Overpass

Per-resort settings (selection, output path) come from tool/resorts.json
(--config FILE for another file). Writes the resort's pistes.out (e.g.
assets/madarao_pistes.geojson). Never hand-edit that file; change this
script or resorts.json and regenerate.

Selection (tool/resort_select.py):
  * bbox mode, select {"bbox"}: every included feature in the bbox.
  * areas mode, select {"bbox", "areas": [OSM ids]}: the bbox is only the
    fetch window. Each feature goes to the landuse=winter_sports area its
    midpoint is in (or within 30 m of; nearest wins), so features spanning
    two areas appear once. Features of member areas are kept; features in
    no area (orphans) are kept only if the ski network joins them to a
    member's feature. Difficulty merging runs over the whole cluster.
    Scope (e.g. Shiga 13 vs 15 areas) is just the areas list.
  * --propose SEED prints the seed area's ski-connected cluster: network
    components (pistes/connections within 25 m, lift ends within 37.5 m),
    components joined across gaps <= --join-gap (300 m) with the gap
    features and coordinates, nearby networks not joined, member areas,
    links between them, orphans, and proposed cameraBounds / center /
    zooms / hillshade bbox / select snippet. It writes nothing.

QA (tool/resort_qa.py): after generating, checks L1-L8, P1-P5 and O1-O5
(plan §7) and writes build/qa/<id>.json and .md (--qa-dir; --no-qa to
skip). The asset is always written; the exit code is 1 if any check
FAILs. Closed or degenerate lift ways (L1) are never drawn.

Source filter (OpenStreetMap). The Overpass query fetches every
piste:type and aerialway way, aerialway=station and landuse=winter_sports
areas in select.bbox; parse_overpass then applies the policy, which is
"defaults" in tool/resorts.json, overridable per resort (ADR-013
addendum, 2026-12-11):
  * pistes: ways with piste:type in pistes.types (downhill, snow_park),
    drawn by piste:difficulty; ski_jump, skitour, hike, etc. are dropped
  * connections: ways with piste:type in pistes.connection_types
    (connection), drawn as pistes.connection_width_m (15 m) ribbons in
    the untagged style (difficulty null), whatever their difficulty tag
  * lifts: ways with aerialway in lifts.aerialway (chair_lift, gondola,
    cable_car, mixed_lift), named or not unless lifts.require_name;
    surface lifts (drag_lift, t-bar, platter, rope_tow, magic_carpet,
    ...), zip_line, goods and yes are dropped. The aerialway value is
    kept in the output; the app draws every type the same for now.
  * stations: nodes/ways with aerialway=station, used only to orient
    lifts (never written to the output)

Overpass endpoints: tried in order until one returns elements;
--overpass-url (repeatable) replaces the default list. overpass-api.de
bans some hosts (including the development VM); the maps.mail.ru mirror
is the fallback. --save-raw DIR stores the verbatim response as
DIR/<id>.overpass.json and the query as DIR/<id>.overpass.ql (QA L6 uses
it to know whether dropped lift types were fetched at all); --from-raw
DIR regenerates from them offline, with byte-identical output for the
same input. Raws captured with the older policy-only query (Madarao's
until its next live refresh) still work; only L6 is skipped.

Lift direction (ADR-014; the app treats a lift's first vertex as its
bottom station, so the output geometry is always bottom -> top):
  1. DEM: sample both endpoints in GSI elevation tiles (dem5a z15, 5 m
     laser, then dem z14, DEM10B; nearest cell). If |rise| >= MIN_RISE_M
     the higher end is the top; a way digitised top -> bottom has its
     coordinates reversed. direction_source "dem".
  2. Station tags: otherwise, the nearest aerialway=station within
     STATION_MATCH_M of each endpoint votes with aerialway:station=
     top|bottom. Consistent votes orient the lift: "osm_station".
  3. Otherwise the OSM way order is kept (uphill convention):
     "osm_order", printed as a warning for a human to check.
  If DEM and station tags disagree, the DEM wins and a warning is printed.
  Sampled endpoint elevations are cached as DIR/<id>.dem.json next to
  the raw Overpass response (written by --save-raw, or by --from-raw
  --refresh-dem), so --from-raw needs no network. DEM tiles themselves
  are never stored.

Geometry pipeline (all in metres, WGS84 / UTM north, zone from the centre
longitude of select.bbox: EPSG 32600 + zone; Madarao is 54N, EPSG:32654):
  1. Real piste polygons: closed piste ways (first == last vertex) are
     used as areas as they are.
  2. Ribbons: every other piste centerline is buffered with round caps
     and joins to RIBBON_WIDTH_M[difficulty] (full width; connections use
     connection_width_m and join the untagged shape). A centerline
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
    A merged shape has no single name; course names survive only as the
    separate course_label points below.
  * lifts: LineString, bottom -> top,
    {kind: "lift", name, aerialway, ele_bottom, ele_top, direction_source}
    name is null for an unnamed lift; a "lift_labels" entry in
    tool/resorts.json (keyed by OSM way id, plan M5) replaces the OSM
    name, e.g. to prefix a generic name with its ski area. ele_bottom / ele_top are whole
    metres from the DEM (null where the DEM has no data at that end).
  * course labels: Point, {kind: "course_label", name, difficulty, length_m}
    (course_labels()). One per course name: drawn (non-connection) piste
    ways are grouped by name, compared ignoring case, width and spaces
    (NFKC, so "SAWA2" and "SAWA 2" are one course). The longest member
    supplies name, difficulty and anchor: a centerline's length is its
    length and its anchor the point at half its length; a polygon's
    length is the long side of its minimum rotated rectangle and its
    anchor shapely's representative_point() (always inside); if that
    rectangle degenerates to a line its length is used, to a point the
    way is skipped. Unnamed and
    connection ways get no label, nor do courses whose longest member is
    shorter than MIN_COURSE_LABEL_M. length_m is whole metres; the app
    lets longer courses win label collisions. Sorted by length desc,
    then name.

--from-legacy reads the pre-2026-12 LineString-only asset format
(e.g. `git show 5df7a46:assets/madarao_pistes.geojson > /tmp/legacy.json`),
which was produced with the same OSM filter, and treats its closed piste
rings as real polygons. Prefer --from-raw; legacy input exists only for
Madarao.

Dependencies: tool/requirements.txt (shapely, pyproj, numpy, Pillow for
QA O2; not needed by the app or its CI). Runs on any OS with Python
3.10+. Tests: python -m unittest discover -s tool/tests (from the repo
root, in the tool venv).
"""
import argparse
import contextlib
import copy
import io
import json
import math
import sys
import unicodedata
import urllib.error
import urllib.parse
import urllib.request
from collections import defaultdict
from pathlib import Path

import numpy as np
import shapely
from pyproj import Transformer
from shapely.geometry import LineString, MultiPolygon, Point, Polygon, mapping
from shapely.geometry.polygon import orient
from shapely.ops import unary_union

import resort_config
import resort_qa
import resort_select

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

# Course labels (see the docstring). At z15, the zoom the app first shows
# course names, 1 px is ~3.8 m at 36.8 N, so 150 m is ~39 px: shorter
# than even a 4-character name at 10 px, i.e. the label would cover the
# whole run and spill onto its neighbours.
MIN_COURSE_LABEL_M = 150.0

# Lift direction (see the docstring).
MIN_RISE_M = 10.0      # ~2x DEM10B vertical error
STATION_MATCH_M = 30.0
GSI_DEM_URL = "https://cyberjapandata.gsi.go.jp/xyz/{kind}/{z}/{x}/{y}.txt"
DEM_SOURCES = [("dem5a", 15), ("dem", 14)]  # tried in order per point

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
    """Overpass QL for the fetch window. Deliberately broader than the
    inclusion policy: every piste:type and aerialway way plus the
    landuse=winter_sports areas, so one raw file serves area selection,
    the proposer and QA (L6 lists lifts dropped by type). parse_overpass
    applies the policy."""
    b = bbox.overpass()
    return (
        "[out:json][timeout:90];("
        f'way["piste:type"]({b});'
        f'way["aerialway"]({b});'
        f'nwr["aerialway"="station"]({b});'
        f'wr["landuse"="winter_sports"]({b});'
        ");out geom;"
    )


def is_broad_query(query):
    """Whether a saved query fetched every aerialway way (QA L6)."""
    return query is not None and 'way["aerialway"](' in query.replace(" ", "")


def fetch_overpass_raw(query, urls):
    """Returns (raw_bytes, url) from the first endpoint that answers with
    elements. Raises RuntimeError if every endpoint fails."""
    data = urllib.parse.urlencode({"data": query}).encode()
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


def parse_overpass(payload, policy):
    """Returns (pistes, lifts, stations) from an Overpass JSON payload,
    keeping only what the inclusion policy (resort_config.policy) allows,
    so a raw file captured with a broader query gives the same result.

    piste:   {"name", "difficulty", "connection": bool,
              "coords": [(lon, lat), ...]}
             (a connection's difficulty is None: drawn untagged)
    lift:    {"id", "name" (None if unnamed), "aerialway",
              "coords": [(lon, lat), ...]}
    station: {"role": "top" | "bottom" | None, "coords": [(lon, lat), ...]}
    """
    if "elements" not in payload:
        raise RuntimeError(f"unexpected Overpass response: {str(payload)[:200]}")
    piste_types = set(policy["piste_types"])
    connection_types = set(policy["connection_types"])
    lift_types = set(policy["lift_types"])
    pistes, lifts, stations = [], [], []
    for el in payload["elements"]:
        tags = el.get("tags", {})
        if el.get("type") == "node":
            coords = [(el["lon"], el["lat"])] if "lon" in el else []
        else:
            coords = [(p["lon"], p["lat"]) for p in el.get("geometry", [])]
        if tags.get("aerialway") == "station":
            if coords:
                role = tags.get("aerialway:station")
                stations.append({
                    "role": role if role in ("top", "bottom") else None,
                    "coords": coords,
                })
            continue
        if len(coords) < 2:
            continue
        piste_type = tags.get("piste:type")
        aerialway = tags.get("aerialway")
        if piste_type in piste_types or piste_type in connection_types:
            connection = piste_type in connection_types
            pistes.append({
                "id": el.get("id"),
                "name": tags.get("piste:name") or tags.get("name"),
                "difficulty": None if connection else tags.get("piste:difficulty"),
                "connection": connection,
                "coords": coords,
            })
        elif aerialway in lift_types and (tags.get("name") or not policy["require_name"]):
            lifts.append({
                "id": el.get("id"),
                "name": tags.get("name") or None,
                "aerialway": aerialway,
                "coords": coords,
            })
    return pistes, lifts, stations


def apply_lift_labels(lifts, overrides):
    """Replaces the name of every lift whose OSM way id has a label
    override (resort_config.lift_labels), in place. Returns the applied
    overrides as [{"id", "osm_name", "label"}] in lift order."""
    applied = []
    for lift in lifts:
        label = overrides.get(lift.get("id"))
        if label is not None:
            applied.append({"id": lift["id"], "osm_name": lift["name"], "label": label})
            lift["name"] = label
    return applied


def lift_label(lift):
    """Human-readable lift name for logs and warnings."""
    if lift["name"]:
        return lift["name"]
    return f"(unnamed {lift['aerialway']} way {lift.get('id')})"


def raw_path(raw_dir, resort_id):
    return Path(raw_dir) / f"{resort_id}.overpass.json"


def query_path(raw_dir, resort_id):
    return Path(raw_dir) / f"{resort_id}.overpass.ql"


def dem_cache_path(raw_dir, resort_id):
    return Path(raw_dir) / f"{resort_id}.dem.json"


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
                "connection": False,
                "coords": coords,
            })
    return pistes, lifts, []


# ----------------------------------------------------------------------
# Geometry
# ----------------------------------------------------------------------

def _is_closed(coords):
    return len(coords) >= 4 and coords[0] == coords[-1]


def build_areas(pistes, to_utm, to_wgs, connection_width_m):
    """Returns [(difficulty, geometry_wgs84, source)] in draw order.

    to_utm / to_wgs: pyproj transformers for the resort's UTM zone.
    Connection centerlines are buffered to connection_width_m; their
    difficulty is already None, so they merge into the untagged shape.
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
        if p["connection"]:
            width = connection_width_m
        else:
            width = RIBBON_WIDTH_M.get(p["difficulty"], RIBBON_WIDTH_M[None])
        ribbons[p["difficulty"]].append(
            line.buffer(width / 2, quad_segs=QUAD_SEGS, cap_style="round", join_style="round")
        )

    connections = sum(1 for p in pistes if p["connection"])
    print(f"input: {sum(map(len, real.values()))} real polygons, "
          f"{len(lines)} centerlines ({skipped} skipped as covered by a same-name polygon), "
          f"{connections} connection ways")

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


def course_name_key(name):
    """Dedup key of a course name: NFKC, no whitespace, case-folded."""
    return "".join(unicodedata.normalize("NFKC", name).split()).casefold()


def _course_member(p, to_utm):
    """(length_m, anchor_utm, is_polygon) of one named piste way."""
    if _is_closed(p["coords"]):
        poly = transform(to_utm, Polygon(p["coords"])).buffer(0)
        if poly.is_empty:
            return None
        rect = poly.minimum_rotated_rectangle
        # A sliver that survives buffer(0) can still have a degenerate
        # rectangle: a LineString (collinear) or Point, with no exterior.
        if rect.geom_type == "Polygon":
            ring = list(rect.exterior.coords)
            length = max(math.dist(ring[i], ring[i + 1]) for i in range(len(ring) - 1))
        elif rect.geom_type == "LineString":
            length = rect.length
        else:
            return None
        return length, poly.representative_point(), True
    line = transform(to_utm, LineString(p["coords"]))
    return line.length, line.interpolate(0.5, normalized=True), False


def course_labels(pistes, to_utm, to_wgs):
    """Course-name label points (see the docstring). Returns (labels,
    stats): labels as [{"name", "difficulty", "length_m", "lon", "lat"}],
    stats as {"unnamed": ways, "connection": ways, "short": [(name, m)],
    "variants": {chosen name: [other spellings]}}."""
    groups = defaultdict(list)
    stats = {"unnamed": 0, "connection": 0, "short": [], "variants": {}}
    for p in pistes:
        if p["connection"]:
            stats["connection"] += 1
            continue
        name = (p["name"] or "").strip()
        if not name:
            stats["unnamed"] += 1
            continue
        member = _course_member(p, to_utm)
        if member is None:
            continue
        length, anchor, is_poly = member
        groups[course_name_key(name)].append(
            (-length, is_poly, name, str(p["difficulty"]), anchor.x, anchor.y, p))
    labels = []
    for members in groups.values():
        members.sort(key=lambda m: m[:6])  # longest; centerline before polygon on a tie
        neg_len, _, name, _, x, y, p = members[0]
        if -neg_len < MIN_COURSE_LABEL_M:
            # Floored, so the log never shows a skipped course at >= the
            # threshold (149.7 m would round to 150).
            stats["short"].append((name, math.floor(-neg_len)))
            continue
        others = sorted({m[2] for m in members} - {name})
        if others:
            stats["variants"][name] = others
        pt = transform(to_wgs, Point(x, y))
        labels.append({"name": name, "difficulty": p["difficulty"],
                       "length_m": int(round(-neg_len)),
                       "lon": round(pt.x, DECIMALS), "lat": round(pt.y, DECIMALS)})
    labels.sort(key=lambda l: (-l["length_m"], l["name"]))
    stats["short"].sort()
    return labels, stats

# ----------------------------------------------------------------------
# Lift direction
# ----------------------------------------------------------------------

def point_key(lon, lat):
    """Cache key of a lift endpoint: "lat,lon" at OSM precision."""
    return f"{lat:.7f},{lon:.7f}"


def _tile_pixel(lon, lat, z):
    n = 2 ** z
    x = (lon + 180.0) / 360.0 * n
    r = math.radians(lat)
    y = (1.0 - math.log(math.tan(r) + 1.0 / math.cos(r)) / math.pi) / 2.0 * n
    return int(x), int(y), int((x % 1) * 256), int((y % 1) * 256)


class GsiDem:
    """Live GSI DEM sampler (nearest cell). Tiles are kept in memory for
    one run only. A tile that does not exist (404) counts as no data;
    any other network failure raises, so a flaky connection cannot turn
    into a silent osm_order fallback."""

    def __init__(self):
        self._tiles = {}
        self.fetched = 0

    def _grid(self, kind, z, x, y):
        key = (kind, z, x, y)
        if key not in self._tiles:
            url = GSI_DEM_URL.format(kind=kind, z=z, x=x, y=y)
            req = urllib.request.Request(url, headers={"User-Agent": "yukiai-piste-fetch"})
            try:
                with urllib.request.urlopen(req, timeout=30) as resp:
                    text = resp.read().decode("ascii")
                self.fetched += 1
            except urllib.error.HTTPError as e:
                if e.code != 404:
                    raise RuntimeError(f"DEM tile {url}: HTTP {e.code}") from e
                text = ""
            rows = [r.split(",") for r in text.strip().splitlines()] if text.strip() else None
            self._tiles[key] = rows
        return self._tiles[key]

    def sample(self, lon, lat):
        """{"ele": metres, "dem": kind} or None if no source has data."""
        for kind, z in DEM_SOURCES:
            x, y, px, py = _tile_pixel(lon, lat, z)
            grid = self._grid(kind, z, x, y)
            if grid and grid[py][px] != "e":
                return {"ele": float(grid[py][px]), "dem": kind}
        return None


def lift_endpoints(lifts):
    return [c for lift in lifts for c in (lift["coords"][0], lift["coords"][-1])]


def sample_dem(lifts):
    """Samples every lift endpoint live. Returns {point_key: sample|None}."""
    dem = GsiDem()
    samples = {}
    for lon, lat in lift_endpoints(lifts):
        key = point_key(lon, lat)
        if key not in samples:
            samples[key] = dem.sample(lon, lat)
    print(f"DEM: sampled {len(samples)} endpoints live ({dem.fetched} tiles fetched)")
    return samples


def write_dem_cache(path, samples):
    doc = {
        "_comment": "Lift endpoint elevations sampled from GSI DEM tiles "
                    "(nearest cell; dem5a z15, then dem z14) by "
                    "tool/fetch_pistes.py. Key: \"lat,lon\" of the OSM "
                    "vertex. null: no DEM data. Regenerate with --save-raw "
                    "or --from-raw --refresh-dem; do not hand-edit.",
        "source": GSI_DEM_URL,
        "samples": {k: samples[k] for k in sorted(samples)},
    }
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(doc, ensure_ascii=False, indent=1) + "\n", encoding="utf-8")
    print(f"saved DEM samples to {path}")


def read_dem_cache(path, lifts):
    """Reads cached samples; raises RuntimeError if an endpoint is missing."""
    if not path.is_file():
        raise RuntimeError(f"no DEM cache at {path} (create one with --refresh-dem)")
    samples = json.loads(path.read_text(encoding="utf-8"))["samples"]
    missing = sorted({point_key(lon, lat) for lon, lat in lift_endpoints(lifts)} - set(samples))
    if missing:
        raise RuntimeError(f"DEM cache {path} lacks {len(missing)} endpoint(s), e.g. "
                           f"{missing[0]} (re-sample with --refresh-dem)")
    return samples


def _station_vote(point, stations):
    """Role of the nearest station within STATION_MATCH_M of point
    (UTM metres), or None (no station, or the nearest is untagged)."""
    best = None
    for st in stations:
        d = st["geom"].distance(point)
        if d <= STATION_MATCH_M and (best is None or d < best[0]):
            best = (d, st["role"])
    return best[1] if best else None


def orient_lifts(lifts, stations, samples, to_utm):
    """Adds "ele_bottom", "ele_top", "direction_source" to each lift and
    reverses "coords" where needed, so every lift runs bottom -> top.
    Returns the warning lines."""
    utm_stations = []
    for st in stations:
        pts = st["coords"]
        geom = Point(pts[0]) if len(pts) == 1 else (
            Polygon(pts) if _is_closed(pts) else LineString(pts))
        utm_stations.append({"role": st["role"], "geom": transform(to_utm, geom)})

    warnings = []
    for lift in lifts:
        coords = lift["coords"]
        first, last = coords[0], coords[-1]
        s0 = samples.get(point_key(*first))
        s1 = samples.get(point_key(*last))
        e0 = s0["ele"] if s0 else None
        e1 = s1["ele"] if s1 else None
        rise = e1 - e0 if e0 is not None and e1 is not None else None

        p0 = transform(to_utm, Point(first))
        p1 = transform(to_utm, Point(last))
        votes = []  # True: first vertex is the bottom
        v0, v1 = _station_vote(p0, utm_stations), _station_vote(p1, utm_stations)
        if v0:
            votes.append(v0 == "bottom")
        if v1:
            votes.append(v1 == "top")
        station_says = votes[0] if votes and len(set(votes)) == 1 else None

        name = lift_label(lift)
        conflict = False
        if rise is not None and abs(rise) >= MIN_RISE_M:
            reverse = rise < 0
            source = "dem"
            if station_says is not None and station_says == reverse:
                conflict = True
                warnings.append(f"{name}: station tags contradict the DEM "
                                f"(rise {rise:+.0f} m); DEM wins")
        elif station_says is not None:
            reverse = not station_says
            source = "osm_station"
        else:
            reverse = False
            source = "osm_order"
            why = "no DEM data" if rise is None else f"DEM rise {rise:+.0f} m < {MIN_RISE_M:.0f} m"
            if len(set(votes)) > 1:
                why += ", station tags inconsistent"
            warnings.append(f"{name}: direction from OSM way order only ({why}); check by hand")

        if reverse:
            lift["coords"] = list(reversed(coords))
            e0, e1 = e1, e0
        lift["ele_bottom"] = None if e0 is None else int(round(e0))
        lift["ele_top"] = None if e1 is None else int(round(e1))
        lift["direction_source"] = source
        lift["reversed"] = reverse
        lift["station_conflict"] = conflict
    return warnings


# ----------------------------------------------------------------------
# Main
# ----------------------------------------------------------------------

def _count_vertices(geometry):
    t, c = geometry["type"], geometry["coordinates"]
    if t == "Point":
        return 1
    if t == "LineString":
        return len(c)
    if t == "Polygon":
        return sum(len(r) for r in c)
    return sum(len(r) for poly in c for r in poly)


def dropped_lifts(payload, policy):
    """Aerialway ways the policy excludes (QA L6), as parse_overpass-style
    lift dicts. Stations and pylons are not lifts."""
    kept = set(policy["lift_types"])
    out = []
    for el in payload.get("elements", []):
        if el.get("type") != "way":
            continue
        tags = el.get("tags", {})
        a = tags.get("aerialway")
        if not a or a in ("station", "pylon"):
            continue
        if a in kept and (tags.get("name") or not policy["require_name"]):
            continue
        coords = [(p["lon"], p["lat"]) for p in el.get("geometry", []) if p]
        if len(coords) >= 2:
            out.append({"id": el.get("id"), "name": tags.get("name") or None,
                        "aerialway": a, "coords": coords})
    return out


def generate(pistes, lifts, stations, samples, policy, to_utm, to_wgs):
    """The deterministic part of the pipeline, on copies of its inputs.
    Returns (geojson_text, features, oriented_lifts, warnings)."""
    pistes = copy.deepcopy(pistes)
    lifts = copy.deepcopy(lifts)
    warnings = orient_lifts(lifts, stations, samples, to_utm)
    features = []
    for diff, geom, source in build_areas(pistes, to_utm, to_wgs,
                                          policy["connection_width_m"]):
        features.append({
            "type": "Feature",
            "properties": {"kind": "piste", "difficulty": diff, "source": source},
            "geometry": area_geometry(geom),
        })
    for lift in lifts:
        features.append({
            "type": "Feature",
            "properties": {
                "kind": "lift", "name": lift["name"], "aerialway": lift["aerialway"],
                "ele_bottom": lift["ele_bottom"], "ele_top": lift["ele_top"],
                "direction_source": lift["direction_source"],
            },
            "geometry": lift_geometry(lift["coords"]),
        })
    for label in course_labels(pistes, to_utm, to_wgs)[0]:
        features.append({
            "type": "Feature",
            "properties": {
                "kind": "course_label", "name": label["name"],
                "difficulty": label["difficulty"], "length_m": label["length_m"],
            },
            "geometry": {"type": "Point", "coordinates": [label["lon"], label["lat"]]},
        })
    # One feature per line keeps regeneration diffs reviewable.
    body = ",\n".join(json.dumps(f, ensure_ascii=False, separators=(",", ":")) for f in features)
    text = '{"type":"FeatureCollection","features":[\n' + body + "\n]}\n"
    return text, features, lifts, warnings


def _payload_center_lon(payload):
    lons = [p["lon"] for el in payload.get("elements", [])
            for p in ([el] if "lon" in el else el.get("geometry", [])) if p and "lon" in p]
    if not lons:
        raise SystemExit("raw payload has no coordinates")
    return (min(lons) + max(lons)) / 2


def _parse_bbox_arg(text):
    try:
        s, w, n, e = (float(v) for v in text.split(","))
    except ValueError:
        raise SystemExit(f"--bbox wants S,W,N,E degrees, got {text!r}") from None
    return resort_config.Bbox({"south": s, "west": w, "north": n, "east": e})


def _fmt_b(b, nd=3):
    return f"{b[0]:.{nd}f}, {b[1]:.{nd}f} -> {b[2]:.{nd}f}, {b[3]:.{nd}f}"


def _ll(to_wgs, pt):
    p = transform(to_wgs, pt)
    return f"({p.y:.5f},{p.x:.5f})"


def run_propose(args):
    """--propose SEED: print a cluster proposal (plan §2, §7)."""
    config = Path(args.config)
    resort = resort_config.load_resort(args.resort, config) if args.resort else None
    policy = resort_config.policy(resort or {"id": "propose"}, config)
    if args.raw_file:
        payload = json.loads(Path(args.raw_file).read_bytes())
        source = args.raw_file
    elif args.from_raw:
        if not resort:
            raise SystemExit("--from-raw needs --resort (or use --raw-file FILE)")
        path = raw_path(args.from_raw, resort["id"])
        payload = json.loads(path.read_bytes())
        source = str(path)
    else:
        if args.bbox:
            bbox = _parse_bbox_arg(args.bbox)
        elif resort:
            bbox = resort_config.select_bbox(resort)
        else:
            raise SystemExit("--propose needs --raw-file, --bbox or --resort")
        raw, source = fetch_overpass_raw(overpass_query(bbox),
                                         args.overpass_url or DEFAULT_OVERPASS_URLS)
        if args.save_raw:
            Path(args.save_raw).parent.mkdir(parents=True, exist_ok=True)
            Path(args.save_raw).write_bytes(raw)
            print(f"saved raw response to {args.save_raw}")
        payload = json.loads(raw)
    lon0 = _payload_center_lon(payload)
    to_utm, to_wgs = utm_transformers(lon0)
    T = lambda g: transform(to_utm, g)  # noqa: E731
    pistes, lifts, _ = parse_overpass(payload, policy)
    lifts = [l for l in lifts if not resort_select.is_degenerate(l["coords"])]
    areas = resort_select.parse_areas(payload)
    if not areas:
        raise SystemExit("no landuse=winter_sports areas in the input (old raw? refetch)")
    areas_utm = resort_select.utm_areas(areas, T)
    names = {a["key"]: a["name"] for a in areas}
    short = {k: resort_select.short_area_name(v) for k, v in names.items()}
    feats = resort_select.assign_areas(resort_select.build_features(pistes, lifts, T), areas_utm)
    try:
        seed = resort_select.find_seed(areas, args.propose)
        res = resort_select.propose(feats, areas_utm, seed, join_gap=args.join_gap)
    except ValueError as e:
        raise SystemExit(str(e)) from None
    comps = res["comps"]

    def comp_desc(cs):
        idx = [i for c in cs for i in comps[c]]
        nl = sum(1 for i in idx if feats[i]["kind"] == "lift")
        parts = ", ".join(f"{short.get(k, '-') if k else '(no area)'}({n})"
                          for k, n in res["comp_areas"](cs))
        pieces = f" in {len(cs)} pieces" if len(cs) > 1 else ""
        return f"{len(idx)} features{pieces}, {nl} lifts: {parts}"

    def gap_desc(gap):
        d, i, pa, j, pb = gap
        fi, fj = feats[i], feats[j]
        return (f"{fi['kind']} '{fi['name'] or '-'}' ({fi['key']}) {_ll(to_wgs, pa)} <-> "
                f"{fj['kind']} '{fj['name'] or '-'}' ({fj['key']}) {_ll(to_wgs, pb)}")

    print(f"Cluster proposal from seed {names[seed]} ({seed})")
    print(f"input: {source}; OSM base {payload.get('osm3s', {}).get('timestamp_osm_base', '?')}")
    print(f"network: pistes/connections within {resort_select.TOL_M:g} m, lift ends within "
          f"{resort_select.LIFT_END_TOL_M:g} m of pistes; components joined across gaps "
          f"<= {args.join_gap:g} m; {len(feats)} features, {len(comps)} components\n")
    print("Components:")
    label = {}
    for n, (c, d, jc, gap) in enumerate(res["joined"], 1):
        label[c] = f"N{n}"
        if jc is None:
            print(f"  N{n} (seed): {comp_desc([c])}")
        else:
            print(f"  N{n} joined to {label[jc]} across a {d:.0f} m gap (QA P3 WARN): "
                  f"{comp_desc([c])}")
            print(f"      nearest: {gap_desc(gap)}")
    n = len(res["joined"])
    for net in res["nearby"]:
        n += 1
        print(f"  N{n} not joined, {net['distance']:.0f} m away: {comp_desc(net['comps'])}")
        print(f"      nearest: {gap_desc(net['gap'])}")
    if res["fragments"]:
        print(f"  ({len(res['fragments'])} orphan-only fragment(s) in no area; see Orphans)")

    members = res["members"]
    print(f"\nMember areas ({len(members)}; majority of features in the cluster):")
    for k in members:
        a, t = res["per_area"][k]
        print(f"  {k:16} {names[k]}  ({a}/{t} features)")
    n1 = set(comps[res["seed_comp"]])
    n1_members = sorted((k for k in members
                         if sum(1 for i in n1 if feats[i]["area"] == k) * 2 >
                         res["per_area"][k][1]), key=resort_select._key_sort)
    if len(n1_members) != len(members):
        print(f"  of which in N1 alone ({len(n1_members)}): "
              + ", ".join(short[k] for k in n1_members))
    others = [k for k in res["per_area"] if k not in members]
    if others:
        print("  not members: " + ", ".join(
            f"{short[k]} ({res['per_area'][k][0]}/{res['per_area'][k][1]})"
            for k in sorted(others, key=resort_select._key_sort)))

    print("\nLinks between member areas:")
    for (a, b), ev in sorted(res["links"].items()):
        print(f"  {short[a]} <-> {short[b]}: {len(ev)} link(s); e.g. {ev[:2]}")
    sel = resort_select.select_by_areas(feats, areas_utm, members)
    if sel["orphans_in"] or sel["orphans_out"]:
        print("\nOrphans (in no area; QA P5):")
        for f in sel["orphans_in"]:
            print(f"  included (connected): {f['kind']} '{f['name'] or '-'}' ({f['key']}) "
                  f"{_ll(to_wgs, f['mid'])}")
        for f in sel["orphans_out"]:
            print(f"  excluded: {f['kind']} '{f['name'] or '-'}' ({f['key']}) {_ll(to_wgs, f['mid'])}")

    extent = resort_select.wgs_bounds(
        [a["wgs"] for a in areas if a["key"] in set(members)]
        + [transform(to_wgs, f["geom"]) for f in sel["selected"]])
    view = resort_select.propose_view(extent)
    w_km, h_km = view["extent_km"]
    print("\nProposed view (curated values; confirm on device):")
    print(f"  extent        {_fmt_b(extent)} ({w_km:.1f} x {h_km:.1f} km)")
    print(f"  cameraBounds  {_fmt_b(view['camera_bounds'])} (extent + "
          f"{resort_select.CAMERA_MARGIN_M:g} m)")
    print(f"  center        {view['center'][0]}, {view['center'][1]}")
    print(f"  initialZoom   {view['initial_zoom']:g}, minZoom {view['min_zoom']:g}"
          + ("" if view["fits_z13"] else "  (extent exceeds the z13 viewport: review ADR-009)"))
    print(f"  hillshade     bbox {_fmt_b(view['pack_bbox'], 2)} (cameraBounds + "
          f"{resort_select.PACK_MARGIN_M / 1000:g} km)")
    print(f"  UTM           EPSG:{resort_config.utm_epsg_north((extent[1] + extent[3]) / 2)}")
    fb = view["fetch_bbox"]
    ids = [int(k.split("/")[1]) if k.startswith("way/") else k for k in members]
    snippet = {"bbox": {"south": fb[0], "west": fb[1], "north": fb[2], "east": fb[3]},
               "areas": ids}
    print('\ntool/resorts.json "select":')
    print("  " + json.dumps(snippet, ensure_ascii=False))
    return 0


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--resort", metavar="ID",
                    help="resort id in tool/resorts.json (required unless --propose)")
    ap.add_argument("--config", default=str(resort_config.CONFIG_PATH), metavar="FILE",
                    help="resort config (default: tool/resorts.json)")
    src = ap.add_mutually_exclusive_group()
    src.add_argument("--from-raw", metavar="DIR",
                     help="read DIR/<id>.overpass.json instead of Overpass")
    src.add_argument("--from-legacy", metavar="FILE",
                     help="read the old LineString-only asset instead of Overpass")
    src.add_argument("--raw-file", metavar="FILE",
                     help="with --propose: read this verbatim Overpass JSON")
    ap.add_argument("--save-raw", metavar="DIR",
                    help="also write the verbatim Overpass response to DIR/<id>.overpass.json, "
                         "its query to DIR/<id>.overpass.ql and the DEM samples to "
                         "DIR/<id>.dem.json (with --propose: a FILE path for the response)")
    ap.add_argument("--refresh-dem", action="store_true",
                    help="with --from-raw: sample the DEM live and rewrite DIR/<id>.dem.json")
    ap.add_argument("--overpass-url", action="append", metavar="URL",
                    help="Overpass endpoint; repeat for a fallback list "
                         "(default: " + ", ".join(DEFAULT_OVERPASS_URLS) + ")")
    ap.add_argument("--out", help="output path (default: the resort's pistes.out)")
    ap.add_argument("--qa-dir", default="build/qa", metavar="DIR",
                    help="QA report directory, repo-relative (default: build/qa)")
    ap.add_argument("--no-qa", action="store_true", help="skip the QA report")
    ap.add_argument("--propose", metavar="SEED",
                    help="print a cluster proposal from a seed ski area (OSM id or a unique "
                         "part of its name) instead of generating")
    ap.add_argument("--bbox", metavar="S,W,N,E",
                    help="with --propose: live fetch window")
    ap.add_argument("--join-gap", type=float, default=resort_select.JOIN_GAP_M, metavar="M",
                    help="with --propose: join network components this close "
                         f"(default {resort_select.JOIN_GAP_M:g} m)")
    args = ap.parse_args()
    if args.propose:
        if args.from_legacy:
            ap.error("--propose cannot read a legacy asset")
        return run_propose(args)
    if not args.resort:
        ap.error("--resort is required")
    if args.raw_file or args.bbox:
        ap.error("--raw-file and --bbox only apply to --propose")
    if args.save_raw and (args.from_raw or args.from_legacy):
        ap.error("--save-raw needs a live Overpass fetch")
    if args.refresh_dem and not args.from_raw:
        ap.error("--refresh-dem needs --from-raw")

    config = Path(args.config)
    resort = resort_config.load_resort(args.resort, config)
    bbox = resort_config.select_bbox(resort)
    member_keys = resort_config.select_areas(resort)
    policy = resort_config.policy(resort, config)
    to_utm, to_wgs = utm_transformers(bbox.center_lon)
    T = lambda g: transform(to_utm, g)  # noqa: E731
    mode = "areas" if member_keys else "bbox"
    print(f"resort: {resort['id']}, {mode} mode, bbox {bbox.overpass()}, "
          f"UTM EPSG:{resort_config.utm_epsg_north(bbox.center_lon)}")
    print(f"policy: lifts {'|'.join(policy['lift_types'])}"
          f"{' (named only)' if policy['require_name'] else ''}; "
          f"pistes {'|'.join(policy['piste_types'])}; connections "
          f"{'|'.join(policy['connection_types']) or 'none'} "
          f"at {policy['connection_width_m']:g} m")

    payload, query = None, None
    if args.from_legacy:
        if member_keys:
            print("--from-legacy has no ski areas; it only works in bbox mode", file=sys.stderr)
            return 1
        pistes, lifts, stations = read_legacy(args.from_legacy)
        source = f"legacy asset {args.from_legacy}"
    elif args.from_raw:
        path = raw_path(args.from_raw, resort["id"])
        if not path.is_file():
            print(f"no raw Overpass response at {path} (create one with --save-raw)",
                  file=sys.stderr)
            return 1
        payload = json.loads(path.read_bytes())
        qp = query_path(args.from_raw, resort["id"])
        query = qp.read_text(encoding="utf-8") if qp.is_file() else None
        source = f"raw {path}"
    else:
        query = overpass_query(bbox)
        try:
            raw, url = fetch_overpass_raw(query, args.overpass_url or DEFAULT_OVERPASS_URLS)
        except RuntimeError as e:
            print(e, file=sys.stderr)
            return 1
        source = f"Overpass {url}"
        if args.save_raw:
            path = raw_path(args.save_raw, resort["id"])
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(raw)
            query_path(args.save_raw, resort["id"]).write_text(query + "\n", encoding="utf-8")
            print(f"saved raw response to {path}")
        payload = json.loads(raw)
    if payload is not None:
        pistes, lifts, stations = parse_overpass(payload, policy)
    print(f"source: {source}")

    # QA L1: closed or degenerate lifts are never drawn.
    degenerate = [l for l in lifts if resort_select.is_degenerate(l["coords"])]
    lifts = [l for l in lifts if not resort_select.is_degenerate(l["coords"])]

    areas = resort_select.parse_areas(payload) if payload is not None else []
    areas_utm = resort_select.utm_areas(areas, T)
    area_names = {a["key"]: a["name"] for a in areas}
    feats = resort_select.assign_areas(resort_select.build_features(pistes, lifts, T), areas_utm)
    selection = None
    if member_keys:
        selection = resort_select.select_by_areas(feats, areas_utm, member_keys)
        if selection["missing_areas"]:
            print(f"select.areas not in the raw data: {', '.join(selection['missing_areas'])} "
                  "(wrong id, or the fetch bbox misses it)", file=sys.stderr)
            return 1
        feats = selection["selected"]
        pistes = [f["src"] for f in feats if f["kind"] == "piste"]
        lifts = [f["src"] for f in feats if f["kind"] == "lift"]
        print(f"areas: {len(member_keys)} members; kept {len(pistes)} pistes, {len(lifts)} lifts "
              f"({len(selection['orphans_in'])} orphans included, "
              f"{len(selection['orphans_out'])} excluded, "
              f"{len(selection['leaked'])} non-member features in the hull)")

    # Label overrides (plan M5): replace the OSM name of the drawn lift.
    overrides = resort_config.lift_labels(resort)
    applied = apply_lift_labels(lifts, overrides)
    stale = sorted(set(overrides) - {a["id"] for a in applied})
    if overrides:
        print(f"labels: {len(applied)} overrides applied"
              + (f", {len(stale)} match no drawn lift: {stale}" if stale else ""))

    # DEM samples: cached with --from-raw (offline), live otherwise.
    try:
        if args.from_raw and not args.refresh_dem:
            path = dem_cache_path(args.from_raw, resort["id"])
            samples = read_dem_cache(path, lifts)
            print(f"DEM: cached samples {path}")
        else:
            samples = sample_dem(lifts)
            save_dir = args.from_raw if args.refresh_dem else args.save_raw
            if save_dir:
                write_dem_cache(dem_cache_path(save_dir, resort["id"]), samples)
    except (RuntimeError, OSError) as e:
        print(e, file=sys.stderr)
        return 1
    print(f"stations: {len(stations)} ({sum(1 for s in stations if s['role'])} tagged top/bottom)")

    text, features, oriented, warnings = generate(pistes, lifts, stations, samples, policy,
                                                  to_utm, to_wgs)
    out = Path(args.out) if args.out else resort_config.repo_path(resort["pistes"]["out"])
    previous = out.read_text(encoding="utf-8") if out.is_file() else None
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(text, encoding="utf-8")

    for f in features:
        p, g = f["properties"], f["geometry"]
        if p["kind"] == "course_label":
            continue  # summarised below
        parts = len(g["coordinates"]) if g["type"] == "MultiPolygon" else 1
        label = p.get("difficulty") if p["kind"] == "piste" else p["name"]
        print(f"  {p['kind']:5} {str(label):14} {g['type']:12} parts={parts:3} "
              f"vertices={_count_vertices(g)}")
    print("lift direction:")
    for lift in oriented:
        rise = (lift["ele_top"] - lift["ele_bottom"]
                if lift["ele_top"] is not None and lift["ele_bottom"] is not None else None)
        print(f"  {lift_label(lift):14} {lift['aerialway']:10} {lift['direction_source']:11} "
              f"bottom={lift['ele_bottom']} top={lift['ele_top']} "
              f"rise={'n/a' if rise is None else f'{rise:+d}'} m"
              f"{'  REVERSED' if lift['reversed'] else ''}")
    labels, label_stats = course_labels(pistes, to_utm, to_wgs)
    print(f"course labels: {len(labels)} emitted; skipped {label_stats['unnamed']} unnamed and "
          f"{label_stats['connection']} connection ways, {len(label_stats['short'])} courses "
          f"< {MIN_COURSE_LABEL_M:g} m"
          + (": " + ", ".join(f"{n} ({m} m)" for n, m in label_stats["short"])
             if label_stats["short"] else ""))
    for name, others in sorted(label_stats["variants"].items()):
        print(f"  one label for {name!r}, also spelt {others}")
    for lift in oriented:
        if not lift["name"]:
            warnings.append(f"{lift_label(lift)}: unnamed lift, drawn without a label")
    for lift in degenerate:
        warnings.append(f"{lift_label(lift)}: closed or degenerate lift way, excluded")
    for w in warnings:
        print(f"WARNING: {w}", file=sys.stderr)
    area_v = sum(_count_vertices(f["geometry"]) for f in features if f["properties"]["kind"] == "piste")
    lift_v = sum(_count_vertices(f["geometry"]) for f in features if f["properties"]["kind"] == "lift")
    print(f"wrote {out}: {out.stat().st_size / 1024:.1f} KB, "
          f"area vertices {area_v}, lift vertices {lift_v}, "
          f"{len(features)} features")

    if args.no_qa:
        return 0

    # O4: a second run over the same inputs must give the same bytes.
    with contextlib.redirect_stdout(io.StringIO()):
        text2 = generate(pistes, lifts, stations, samples, policy, to_utm, to_wgs)[0]
    lift_feats = resort_select.assign_areas(
        resort_select.build_features([], oriented, T), areas_utm)
    dropped = None
    if payload is not None and is_broad_query(query):
        dropped = resort_select.assign_areas(
            resort_select.build_features([], dropped_lifts(payload, policy), T), areas_utm)
        if member_keys:
            dropped = [f for f in dropped if f["area"] in set(member_keys)]
    dart = resort_config.repo_path("lib/resorts.dart")
    registry = resort_qa.registry_view(dart.read_text(encoding="utf-8"), resort["id"]) \
        if dart.is_file() else None
    hs = resort.get("hillshade")
    q = resort_qa.QaInput(
        resort_id=resort["id"], mode=mode, source=source,
        osm_base=(payload or {}).get("osm3s", {}).get("timestamp_osm_base"),
        broad_query=is_broad_query(query) if payload is not None else None,
        to_wgs=lambda g: transform(to_wgs, g), to_utm=T,
        pistes=[f for f in feats if f["kind"] == "piste"], lifts=lift_feats,
        degenerate=degenerate, dropped=dropped, selection=selection,
        areas={k: resort_select.short_area_name(v) for k, v in area_names.items()},
        member_areas=member_keys, text=text, features=features, previous=previous,
        deterministic=text == text2, hillshade=hs,
        hillshade_dir=resort_config.repo_path(hs["out_dir"]) if hs else None,
        registry=registry, qa_config=resort.get("qa", {}),
        labels_applied=applied, labels_stale=stale)
    report = resort_qa.run(q)
    qa_dir = Path(args.qa_dir)
    if not qa_dir.is_absolute():
        qa_dir = resort_config.REPO_ROOT / qa_dir
    jp, mp = resort_qa.write(report, qa_dir, resort["id"])
    counts = {s: sum(1 for c in report["checks"] if c["status"] == s)
              for s in resort_qa.STATUS_ORDER}
    print(f"QA {report['status']}: " + ", ".join(f"{n} {s}" for s, n in counts.items() if n)
          + f" -> {mp}")
    return 1 if report["status"] == "FAIL" else 0


if __name__ == "__main__":
    sys.exit(main())
