"""Automatic QA for a generated resort overlay (plan:
.cc-runs/shiga-central-plan.md §7, step G4).

tool/fetch_pistes.py builds a QaInput after generating and calls run();
write() then stores

    build/qa/<id>.json   machine-readable: summary, checks, items
    build/qa/<id>.md     summary, check table, Exceptions (WARN/FAIL items
                         with OSM id, coordinates, action and an owner tag
                         [muse] or [user]), then the INFO listings

Statuses: PASS, INFO (listed, nothing to do), WARN (a human looks),
FAIL (fetch_pistes.py exits 1; the asset is still written so it can be
inspected), SKIP (the input needed for the check is missing).
Only [user] items (scope, size budget) need the user; Muse resolves the
rest.

Checks (thresholds from the plan; constants below):
  L1 degenerate lift geometry  L2 lift length      L3 DEM direction
  L4 lift ends near pistes     L5 unnamed lift     L6 dropped by type
  L7 label hygiene (generic names only in multi-area clusters)
  L8 lifts per area vs official count
  P1 untagged share            P2 difficulty mix vs official
  P3 connectivity / gaps       P4 leakage          P5 orphans
  O1 size / vertices           O2 hillshade pack   O3 camera bounds
  O4 determinism               O5 diff vs the committed asset

L6 needs a raw response fetched with the broad query (every aerialway
way, recorded in DIR/<id>.overpass.ql by --save-raw); raws captured with
the older policy-only query have no dropped lifts in them, so L6 is SKIP.
O3 reads cameraBounds/center from lib/resorts.dart (registry resorts
only); otherwise it reports the proposer's values as INFO.
"""
import json
import math
import re
import unicodedata
from collections import defaultdict
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, Optional

import resort_select as rs

LIFT_MIN_M, LIFT_MAX_M = 150.0, 4000.0
MIN_RISE_M = 10.0
SLOPE_MAX, SLOPE_MIN = 0.7, 0.03
SLOPE_TYPES = ("chair_lift", "gondola")
LIFT_END_PISTE_M = 50.0
LABEL_MAX_CHARS = 12
UNTAGGED_WARN, UNTAGGED_FAIL = 0.10, 0.25
DIFFICULTY_FACTOR = 2.0
GAP_FAIL_M = 300.0
SIZE_WARN_KB, VERTICES_WARN = 150.0, 8000
PACK_WARN_MB = 8.0
BOUNDS_MARGIN_M = 300.0
AREA_CHANGE = 0.05
LIFT_MATCH_M = 30.0

STATUS_ORDER = ["PASS", "SKIP", "INFO", "WARN", "FAIL"]

CHECK_TITLES = {
    "L1": "Lift geometry degenerate (closed or <2 distinct points)",
    "L2": f"Lift length ({LIFT_MIN_M:.0f} m - {LIFT_MAX_M / 1000:.0f} km)",
    "L3": "Lift direction from DEM",
    "L4": f"Lift ends within {LIFT_END_PISTE_M:.0f} m of the piste network",
    "L5": "Unnamed included lift",
    "L6": "Lifts dropped by type (policy)",
    "L7": "Lift label hygiene",
    "L8": "Lifts per area vs official count",
    "P1": "Untagged difficulty share by length",
    "P2": "Difficulty mix vs official",
    "P3": f"Network connectivity ({rs.TOL_M:.0f} m)",
    "P4": "Leakage from non-member areas",
    "P5": "Orphans (features in no area)",
    "O1": f"GeoJSON size / vertices (<= {SIZE_WARN_KB:.0f} KB, {VERTICES_WARN} vertices)",
    "O2": "Hillshade pack",
    "O3": "Camera bounds",
    "O4": "Determinism (two runs, same bytes)",
    "O5": "Diff vs the committed asset",
}

# Words that make a lift name generic once digits are removed (L7).
_GENERIC_WORDS = ["ゴンドラリフト", "ゴンドラ", "ロープウェイ", "ロープウエイ", "リフト",
                  "クワッド", "トリプル", "ペア", "シングル", "高速", "第", "号", "線",
                  "chair", "lift", "gondola", "quad", "pair"]


@dataclass
class QaInput:
    resort_id: str
    mode: str                     # "bbox" | "areas"
    source: str                   # raw path or Overpass URL
    osm_base: Optional[str]       # Overpass timestamp_osm_base
    broad_query: Optional[bool]   # L6 evidence available? None: unknown
    to_wgs: Any                   # callable(geom_utm) -> geom_wgs
    pistes: list                  # selected piste feats (resort_select records)
    lifts: list                   # selected lift feats; src is oriented
    degenerate: list              # excluded lift dicts (L1)
    dropped: Optional[list]       # lift feats dropped by type (L6) or None
    selection: Optional[dict]     # resort_select.select_by_areas result
    areas: dict                   # area key -> name
    member_areas: Optional[list]
    text: str                     # generated GeoJSON
    features: list                # generated GeoJSON features
    previous: Optional[str]       # committed asset text, if any
    deterministic: Optional[bool]
    hillshade: Optional[dict]     # resorts.json hillshade block
    hillshade_dir: Optional[Path]
    registry: Optional[dict]      # {"camera_bounds": (s,w,n,e), "center": (lat, lon)}
    qa_config: dict = field(default_factory=dict)
    to_utm: Any = None            # callable(geom_wgs) -> geom_utm
    labels_applied: list = field(default_factory=list)  # [{"id", "osm_name", "label"}] (M5)
    labels_stale: list = field(default_factory=list)    # override way ids matching no drawn lift


def _latlon(to_wgs, pt):
    p = to_wgs(pt)
    return [round(p.y, 5), round(p.x, 5)]


def _item(check, level, msg, osm=None, coords=None, action=None, owner="muse"):
    return {"check": check, "level": level, "osm": osm, "coords": coords,
            "message": msg, "action": action, "owner": owner}


def _lift_label(src):
    return src.get("name") or f"(unnamed {src.get('aerialway')})"


def _worst(levels):
    return max(levels, key=STATUS_ORDER.index) if levels else "PASS"


# ----------------------------------------------------------------------
# Lift checks
# ----------------------------------------------------------------------

def check_l1(q):
    items = [_item("L1", "FAIL", f"{_lift_label(l)} ({l.get('aerialway')}) is a closed ring "
                   "or has <2 distinct points; excluded from the asset",
                   osm=f"way/{l.get('id')}", coords=[round(l['coords'][0][1], 5),
                                                     round(l['coords'][0][0], 5)],
                   action="Fix the way in OSM or confirm it is not a lift; it stays excluded")
             for l in q.degenerate]
    return items, f"{len(q.degenerate)} excluded" if items else "none"


def check_l2(q):
    items = []
    for f in q.lifts:
        length = f["geom"].length
        if length < LIFT_MIN_M or length > LIFT_MAX_M:
            items.append(_item("L2", "WARN", f"{_lift_label(f['src'])}: {length:.0f} m",
                               osm=f["key"], coords=_latlon(q.to_wgs, f["mid"]),
                               action="Compare the length with the official map; fix OSM or accept"))
    return items, f"{len(q.lifts)} lifts, {len(items)} outside range"


def check_l3(q):
    items = []
    for f in q.lifts:
        s = f["src"]
        name = _lift_label(s)
        eb, et = s.get("ele_bottom"), s.get("ele_top")
        rise = et - eb if eb is not None and et is not None else None
        where = dict(osm=f["key"], coords=_latlon(q.to_wgs, f["mid"]))
        if s.get("reversed"):
            items.append(_item("L3", "INFO", f"{name}: digitised top->bottom, reversed by DEM "
                               f"(rise {rise:+d} m)", **where))
        if s.get("direction_source") != "dem":
            why = "no DEM data at an end" if rise is None else f"DEM rise {rise:+d} m < {MIN_RISE_M:.0f} m"
            items.append(_item("L3", "WARN", f"{name}: direction from {s.get('direction_source')} "
                               f"({why})", action="Check the direction on the official map; "
                               "fix the OSM way order if wrong", **where))
        if s.get("station_conflict"):
            items.append(_item("L3", "WARN", f"{name}: station tags contradict the DEM (DEM used)",
                               action="Check the aerialway:station tags in OSM", **where))
        length = f["geom"].length
        if rise is not None and length > 0 and s.get("aerialway") in SLOPE_TYPES \
                and s.get("direction_source") == "dem":
            slope = abs(rise) / length
            if slope > SLOPE_MAX or slope < SLOPE_MIN:
                items.append(_item("L3", "WARN", f"{name}: rise/length {slope:.2f} "
                                   f"({rise:+d} m over {length:.0f} m)",
                                   action="Implausible slope; check the way's endpoints", **where))
    dem = sum(1 for f in q.lifts if f["src"].get("direction_source") == "dem")
    return items, f"{dem}/{len(q.lifts)} from DEM"


def check_l4(q):
    import shapely
    pistes = [f["geom"] for f in q.pistes]
    items = []
    if not pistes:
        return items, "no pistes"
    tree = shapely.STRtree(pistes)
    for f in q.lifts:
        far = []
        for pt in f["touch"].geoms:
            j = tree.nearest(pt)
            d = pistes[int(j)].distance(pt)
            if d > LIFT_END_PISTE_M:
                far.append((d, pt))
        for d, pt in far:
            items.append(_item("L4", "WARN", f"{_lift_label(f['src'])}: an end is {d:.0f} m "
                               "from the nearest piste", osm=f["key"], coords=_latlon(q.to_wgs, pt),
                               action="Missing piste or connection in OSM, or a non-ski lift?"))
    out = (q.selection or {}).get("orphans_out", [])
    out_lifts = [f for f in out if f["kind"] == "lift"]
    for f in out_lifts:
        items.append(_item("L4", "INFO", f"{_lift_label(f['src'])}: in no area and not connected; "
                           "excluded (P5)", osm=f["key"], coords=_latlon(q.to_wgs, f["mid"])))
    return items, f"{len([i for i in items if i['level'] == 'WARN'])} far ends"


def check_l5(q):
    items = [_item("L5", "WARN", f"unnamed {f['src'].get('aerialway')} drawn without a label",
                   osm=f["key"], coords=_latlon(q.to_wgs, f["mid"]),
                   action="Add the name in OSM, or a label override")
             for f in q.lifts if not f["src"].get("name")]
    return items, f"{len(items)} unnamed"


def check_l6(q):
    if q.dropped is None:
        return None, "raw was fetched with the policy-only query; refetch with --save-raw"
    items = [_item("L6", "INFO", f"{f['src'].get('aerialway')} '{f['name'] or '-'}' "
                   f"{f['geom'].length:.0f} m not drawn (type excluded by policy)",
                   osm=f["key"], coords=_latlon(q.to_wgs, f["mid"])) for f in q.dropped]
    return items, f"{len(items)} dropped"


def generic_name(name):
    """True if a lift name has no distinguishing word once digits and
    lift-type words are removed (e.g. 第2ゴンドラリフト, 第４ペア, A線)."""
    s = unicodedata.normalize("NFKC", name).lower()
    s = re.sub(r"[0-9\s\-_.・()（）#№]", "", s)
    for w in sorted(_GENERIC_WORDS, key=len, reverse=True):
        s = s.replace(w, "")
    return len(s) <= 1


def check_l7(q):
    items = []
    names = defaultdict(list)
    # Generic names (第1ペア) are only ambiguous across several ski areas.
    multi_area = len(q.member_areas or []) > 1
    for f in q.lifts:
        n = f["src"].get("name")
        if not n:
            continue
        names[n].append(f)
        where = dict(osm=f["key"], coords=_latlon(q.to_wgs, f["mid"]),
                     action="Add a label override (plan M5)")
        nfkc = unicodedata.normalize("NFKC", n)
        if nfkc != n:
            items.append(_item("L7", "WARN", f"{n}: full-width characters (NFKC: {nfkc})", **where))
        if len(n) > LABEL_MAX_CHARS:
            items.append(_item("L7", "WARN", f"{n}: {len(n)} characters (> {LABEL_MAX_CHARS})", **where))
        if multi_area and generic_name(n):
            items.append(_item("L7", "WARN", f"{n}: generic name without an area word", **where))
    for n, fs in sorted(names.items()):
        if len(fs) > 1:
            items.append(_item("L7", "WARN", f"{n}: {len(fs)} lifts share this name",
                               osm=", ".join(f["key"] for f in fs),
                               coords=_latlon(q.to_wgs, fs[0]["mid"]),
                               action="Disambiguate with label overrides (plan M5)"))
    issues = len(items)
    by_key = {f["key"]: f for f in q.lifts}
    for a in q.labels_applied:
        key = f"way/{a['id']}"
        f = by_key.get(key)
        items.append(_item("L7", "INFO", f"label override: {a['osm_name'] or '(unnamed)'} -> "
                           f"{a['label']}", osm=key,
                           coords=_latlon(q.to_wgs, f["mid"]) if f else None))
    for wid in q.labels_stale:
        items.append(_item("L7", "WARN", f"label override for way/{wid} matches no drawn lift",
                           osm=f"way/{wid}",
                           action="Remove the stale lift_labels entry or fix its way id"))
    detail = f"{issues} label issues"
    if q.labels_applied or q.labels_stale:
        detail += f", {len(q.labels_applied)} overrides applied"
        if q.labels_stale:
            detail += f", {len(q.labels_stale)} stale"
    return items, detail


def check_l8(q):
    expected = q.qa_config.get("expected_lifts")
    if not expected:
        return None, "no qa.expected_lifts in tool/resorts.json"
    counts = defaultdict(int)
    for f in q.lifts:
        counts[f.get("area")] += 1
    items = []
    for raw_key, n in sorted(expected.items()):
        key = raw_key if "/" in str(raw_key) else f"way/{raw_key}"
        got = counts.get(key, 0)
        if got != n:
            items.append(_item("L8", "WARN", f"{q.areas.get(key, key)}: {got} lifts drawn, "
                               f"official {n}", osm=key,
                               action="Find the missing/extra lift (OSM or policy)"))
    return items, f"{len(expected)} areas compared"


# ----------------------------------------------------------------------
# Piste checks
# ----------------------------------------------------------------------

def difficulty_shares(q):
    lengths = defaultdict(float)
    for f in q.pistes:
        if f["src"].get("connection"):
            continue
        g = f["geom"]
        lengths[f["src"].get("difficulty")] += g.length if g.geom_type == "LineString" \
            else g.exterior.length if g.geom_type == "Polygon" else g.length
    total = sum(lengths.values())
    return {k: v / total for k, v in lengths.items()} if total else {}, total


def check_p1(q):
    shares, total = difficulty_shares(q)
    u = shares.get(None, 0.0)
    level = "FAIL" if u > UNTAGGED_FAIL else "WARN" if u > UNTAGGED_WARN else "PASS"
    items = []
    if level != "PASS":
        items.append(_item("P1", level, f"untagged {u:.1%} of {total / 1000:.1f} km",
                           action="Tag piste:difficulty in OSM for the long untagged runs"))
    mix = ", ".join(f"{k or 'untagged'} {v:.1%}" for k, v in
                    sorted(shares.items(), key=lambda kv: -kv[1]))
    return items, f"untagged {u:.1%}; mix {mix}"


def check_p2(q):
    expected = q.qa_config.get("expected_difficulty")
    if not expected:
        return None, "no qa.expected_difficulty in tool/resorts.json"
    shares, _ = difficulty_shares(q)
    items = []
    for k, want in sorted(expected.items()):
        got = shares.get(k, 0.0)
        if want > 0 and (got == 0 or not (1 / DIFFICULTY_FACTOR <= got / want <= DIFFICULTY_FACTOR)):
            items.append(_item("P2", "WARN", f"{k}: {got:.1%} drawn vs {want:.1%} official",
                               action="Check difficulty tags against the official map"))
    return items, f"{len(expected)} classes compared"


def check_p3(q):
    feats = q.pistes + q.lifts
    comps = rs.components(feats)
    if len(comps) <= 1:
        return [], f"1 component, {len(feats)} features"
    items = []
    for d, a, b, (gd, i, pa, j, pb) in rs.gap_tree(feats, comps):
        fi, fj = feats[i], feats[j]
        desc = (f"gap {d:.0f} m between {fi['kind']} '{fi['name'] or '-'}' ({fi['key']}, "
                f"{q.areas.get(fi.get('area'), '-')}) and {fj['kind']} '{fj['name'] or '-'}' "
                f"({fj['key']}, {q.areas.get(fj.get('area'), '-')}); "
                f"parts of {len(comps[a])} and {len(comps[b])} features")
        coords = [_latlon(q.to_wgs, pa), _latlon(q.to_wgs, pb)]
        if d > GAP_FAIL_M:
            items.append(_item("P3", "FAIL", desc, osm=f"{fi['key']}, {fj['key']}", coords=coords,
                               action="Network splits: wrong cluster scope? Review select.areas",
                               owner="user"))
        else:
            items.append(_item("P3", "WARN", desc, osm=f"{fi['key']}, {fj['key']}", coords=coords,
                               action="Probably a link missing in OSM; confirm on the official map "
                                      "(plan M9)"))
    return items, f"{len(comps)} components"


def check_p4(q):
    if q.selection is None:
        return None, "bbox mode"
    by_area = defaultdict(list)
    for f in q.selection["leaked"]:
        by_area[f["area"]].append(f)
    items = [_item("P4", "INFO", f"{q.areas.get(k, k)}: {len(fs)} features inside the cluster "
                   "hull, excluded (not a member)", osm=k) for k, fs in sorted(by_area.items())]
    return items, f"{sum(map(len, by_area.values()))} features excluded"


def check_p5(q):
    if q.selection is None:
        return None, "bbox mode"
    items = []
    for f in q.selection["orphans_in"]:
        items.append(_item("P5", "INFO", f"{f['kind']} '{f['name'] or '-'}' in no area, "
                           "connected: included", osm=f["key"], coords=_latlon(q.to_wgs, f["mid"])))
    for f in q.selection["orphans_out"]:
        items.append(_item("P5", "INFO", f"{f['kind']} '{f['name'] or '-'}' in no area, "
                           "not connected: excluded", osm=f["key"], coords=_latlon(q.to_wgs, f["mid"])))
    return items, (f"{len(q.selection['orphans_in'])} included, "
                   f"{len(q.selection['orphans_out'])} excluded")


# ----------------------------------------------------------------------
# Output checks
# ----------------------------------------------------------------------

def _vertices(features):
    n = 0
    for f in features:
        g = f["geometry"]
        c = g["coordinates"]
        if g["type"] == "Point":  # course_label anchors
            n += 1
            continue
        n += (len(c) if g["type"] == "LineString" else sum(len(r) for r in c)
              if g["type"] == "Polygon" else sum(len(r) for p in c for r in p))
    return n


def check_o1(q):
    kb = len(q.text.encode("utf-8")) / 1024
    v = _vertices(q.features)
    items = []
    if kb > SIZE_WARN_KB or v > VERTICES_WARN:
        items.append(_item("O1", "WARN", f"{kb:.1f} KB, {v} vertices",
                           action="Size budget: accept, or raise the simplify tolerance",
                           owner="user"))
    return items, f"{kb:.1f} KB, {v} vertices"


def check_o2(q):
    if not q.hillshade:
        return None, "no hillshade pack configured"
    from fetch_terrain_tiles import tile_ranges  # Pillow; only needed here
    import resort_config
    bbox = resort_config.Bbox(q.hillshade["bbox"])
    d = q.hillshade_dir
    if d is None or not d.is_dir():
        return None, f"{d} not generated yet (tool/fetch_terrain_tiles.py)"
    expected = [f"{z}-{x}-{y}.webp" for z, x0, x1, y0, y1 in tile_ranges(bbox, q.hillshade["zooms"])
                for x in range(x0, x1 + 1) for y in range(y0, y1 + 1)]
    missing = [n for n in expected if not (d / n).is_file()]
    size = sum((d / n).stat().st_size for n in expected if (d / n).is_file())
    items = []
    if missing:
        items.append(_item("O2", "FAIL", f"{len(missing)}/{len(expected)} tiles missing, "
                           f"e.g. {missing[0]}", action="Re-run tool/fetch_terrain_tiles.py"))
    if size > PACK_WARN_MB * 1e6:
        items.append(_item("O2", "WARN", f"pack {size / 1e6:.2f} MB > {PACK_WARN_MB:.0f} MB",
                           action="Size budget: tighter pack bbox or fewer zooms", owner="user"))
    cam = (q.registry or {}).get("camera_bounds")
    if cam:
        hw, hh = rs.Z13_VIEW_KM[0] / 2 * 1000, rs.Z13_VIEW_KM[1] / 2 * 1000
        s, w, n, e = cam
        lat = (s + n) / 2
        need = (s - hh / rs.M_PER_DEG_LAT, w - hw / rs._m_per_deg_lon(lat),
                n + hh / rs.M_PER_DEG_LAT, e + hw / rs._m_per_deg_lon(lat))
        short = []
        for side, have, want, sign in (("south", bbox.south, need[0], 1), ("west", bbox.west, need[1], 1),
                                       ("north", bbox.north, need[2], -1), ("east", bbox.east, need[3], -1)):
            if sign * (have - want) > 1e-9:
                per_deg = rs.M_PER_DEG_LAT if side in ("south", "north") else rs._m_per_deg_lon(lat)
                short.append(f"{side} {abs(have - want) * per_deg / 1000:.1f} km")
        if short:
            items.append(_item("O2", "WARN", "pack does not cover cameraBounds + the z13 half-viewport "
                               f"({rs.Z13_VIEW_KM[0] / 2:g} x {rs.Z13_VIEW_KM[1] / 2:g} km): short "
                               + ", ".join(short),
                               action="Relief ends inside the screen at the bounds edge at z13; "
                                      "widen the pack (plan M4) or accept"))
    return items, f"{len(expected) - len(missing)}/{len(expected)} tiles, {size / 1e6:.2f} MB"


def cluster_extent(q):
    """(south, west, north, east) of every drawn feature (WGS84)."""
    lons, lats = [], []
    for f in q.features:
        g = f["geometry"]
        c = g["coordinates"]
        if g["type"] == "Point":  # course_label anchors lie on drawn pistes
            continue
        pts = c if g["type"] == "LineString" else [p for r in c for p in r] \
            if g["type"] == "Polygon" else [p for poly in c for r in poly for p in r]
        lons += [p[0] for p in pts]
        lats += [p[1] for p in pts]
    return (min(lats), min(lons), max(lats), max(lons)) if lats else None


def check_o3(q):
    ext = cluster_extent(q)
    if ext is None:
        return None, "no features"
    view = rs.propose_view(ext)
    w_km, h_km = view["extent_km"]
    items = []
    if not view["fits_z13"]:
        items.append(_item("O3", "WARN", f"extent {w_km:.1f} x {h_km:.1f} km exceeds the z13 "
                           f"viewport ({rs.Z13_VIEW_KM[0]:g} x {rs.Z13_VIEW_KM[1]:g} km)",
                           action="Consider min zoom 12 (ADR-009 review)", owner="user"))
    reg = q.registry
    if not reg:
        cb = view["camera_bounds"]
        items.append(_item("O3", "INFO", f"not in lib/resorts.dart yet; proposed cameraBounds "
                           f"{cb[0]}, {cb[1]} -> {cb[2]}, {cb[3]}, center {view['center']}, "
                           f"initialZoom {view['initial_zoom']:g}"))
        return items, f"extent {w_km:.1f} x {h_km:.1f} km"
    s, w, n, e = reg["camera_bounds"]
    lat = (s + n) / 2
    mlat, mlon = rs.M_PER_DEG_LAT, rs._m_per_deg_lon(lat)
    margins = {"south": (ext[0] - s) * mlat, "west": (ext[1] - w) * mlon,
               "north": (n - ext[2]) * mlat, "east": (e - ext[3]) * mlon}
    for side, m in margins.items():
        if m < BOUNDS_MARGIN_M:
            items.append(_item("O3", "WARN", f"cameraBounds {side} margin {m:.0f} m "
                               f"< {BOUNDS_MARGIN_M:.0f} m around the drawn features",
                               action="Widen cameraBounds in lib/resorts.dart"))
    c = reg.get("center")
    if c and not (s <= c[0] <= n and w <= c[1] <= e):
        items.append(_item("O3", "WARN", f"center {c} outside cameraBounds",
                           action="Move the center inside cameraBounds"))
    return items, (f"extent {w_km:.1f} x {h_km:.1f} km; min margin "
                   f"{min(margins.values()):.0f} m")


def check_o4(q):
    if q.deterministic is None:
        return None, "not run"
    if q.deterministic:
        return [], "identical"
    return [_item("O4", "FAIL", "two runs from the same input differ",
                  action="Find the non-deterministic step in tool/fetch_pistes.py")], "differs"


def _lift_sig(feature):
    c = feature["geometry"]["coordinates"]
    return feature["properties"].get("name"), tuple(c[0]), tuple(c[-1])


def check_o5(q):
    if q.previous is None:
        return [], "first generation (no committed asset)"
    if q.previous == q.text:
        return [], "byte-identical"
    try:
        old = json.loads(q.previous)["features"]
    except (ValueError, KeyError):
        return [_item("O5", "WARN", "committed asset is not parseable GeoJSON",
                      action="Review the diff by hand")], "unparseable"
    from shapely.geometry import Point, shape
    items = []

    def lifts(fs):
        return [f for f in fs if f["properties"].get("kind") == "lift"]

    def near(a, b):
        pa = q.to_utm(Point(a))
        pb = q.to_utm(Point(b))
        return pa.distance(pb) <= LIFT_MATCH_M

    old_l, new_l = lifts(old), lifts(q.features)
    matched_new = set()
    for o in old_l:
        on, ob, ot = _lift_sig(o)
        hit = None
        for k, nf in enumerate(new_l):
            if k in matched_new:
                continue
            nn, nb, nt = _lift_sig(nf)
            if near(ob, nb) and near(ot, nt) or near(ob, nt) and near(ot, nb):
                hit = k
                break
        if hit is None:
            items.append(_item("O5", "WARN", f"lift removed: {on or '(unnamed)'}",
                               coords=[ob[1], ob[0]], action="Review the regeneration diff"))
        else:
            matched_new.add(hit)
            nn = new_l[hit]["properties"].get("name")
            if nn != on:
                items.append(_item("O5", "WARN", f"lift renamed: {on} -> {nn}",
                                   coords=[ob[1], ob[0]], action="Review the regeneration diff"))
    for k, nf in enumerate(new_l):
        if k not in matched_new:
            nn, nb, _ = _lift_sig(nf)
            items.append(_item("O5", "WARN", f"lift added: {nn or '(unnamed)'}",
                               coords=[nb[1], nb[0]], action="Review the regeneration diff"))

    def areas(fs):
        out = defaultdict(float)
        for f in fs:
            if f["properties"].get("kind") == "piste":
                out[f["properties"].get("difficulty")] += q.to_utm(shape(f["geometry"])).area
        return out

    oa, na = areas(old), areas(q.features)
    for k in sorted(set(oa) | set(na), key=str):
        a, b = oa.get(k, 0.0), na.get(k, 0.0)
        if a == 0 or abs(b - a) / a > AREA_CHANGE:
            items.append(_item("O5", "WARN", f"{k or 'untagged'} area {a / 1e4:.1f} -> "
                               f"{b / 1e4:.1f} ha", action="Review the regeneration diff"))
    return items, f"{len(items)} changes over thresholds" if items else "changed, within thresholds"


CHECKS = [("L1", check_l1), ("L2", check_l2), ("L3", check_l3), ("L4", check_l4),
          ("L5", check_l5), ("L6", check_l6), ("L7", check_l7), ("L8", check_l8),
          ("P1", check_p1), ("P2", check_p2), ("P3", check_p3), ("P4", check_p4),
          ("P5", check_p5), ("O1", check_o1), ("O2", check_o2), ("O3", check_o3),
          ("O4", check_o4), ("O5", check_o5)]


def run(q):
    """Runs every check. Returns the report dict (see write())."""
    checks, items = [], []
    for cid, fn in CHECKS:
        found, detail = fn(q)
        if found is None:
            status = "SKIP"
            found = []
        else:
            status = _worst([i["level"] for i in found])
        checks.append({"id": cid, "title": CHECK_TITLES[cid], "status": status, "detail": detail})
        items += found
    shares, km = difficulty_shares(q)
    summary = {
        "resort": q.resort_id, "mode": q.mode, "source": q.source, "osm_base": q.osm_base,
        "members": [{"id": k, "name": q.areas.get(k, "?")} for k in (q.member_areas or [])],
        "lifts": len(q.lifts), "piste_ways": len(q.pistes), "piste_km": round(km / 1000, 1),
        "size_kb": round(len(q.text.encode("utf-8")) / 1024, 1),
        "vertices": _vertices(q.features),
    }
    status = _worst([c["status"] for c in checks if c["status"] != "SKIP"])
    return {"summary": summary, "status": status, "checks": checks, "items": items}


def _fmt_coords(c):
    if not c:
        return ""
    if isinstance(c[0], list):
        return " / ".join(f"{p[0]:.5f}, {p[1]:.5f}" for p in c)
    return f"{c[0]:.5f}, {c[1]:.5f}"


def to_markdown(report):
    s = report["summary"]
    lines = [f"# QA: {s['resort']}", ""]
    members = ", ".join(f"{m['name']} ({m['id']})" for m in s["members"]) or "-"
    lines += [f"**{report['status']}** · mode {s['mode']} · OSM {s['osm_base'] or '?'} · "
              f"source {s['source']}", "",
              f"{s['lifts']} lifts, {s['piste_ways']} piste ways ({s['piste_km']} km), "
              f"{s['size_kb']} KB, {s['vertices']} vertices.", ""]
    if s["mode"] == "areas":
        lines += [f"Members ({len(s['members'])}): {members}", ""]
    lines += ["| # | Check | Status | Detail |", "|---|---|---|---|"]
    for c in report["checks"]:
        lines.append(f"| {c['id']} | {c['title']} | {c['status']} | {c['detail']} |")
    exc = [i for i in report["items"] if i["level"] in ("WARN", "FAIL")]
    lines += ["", "## Exceptions", ""]
    if not exc:
        lines.append("None.")
    for i in exc:
        where = " · ".join(x for x in (i["osm"] or "", _fmt_coords(i["coords"])) if x)
        lines.append(f"- **{i['check']} {i['level']}** [{i['owner']}] {i['message']}"
                     + (f" — {where}" if where else "")
                     + (f". Action: {i['action']}" if i["action"] else ""))
    info = [i for i in report["items"] if i["level"] == "INFO"]
    if info:
        lines += ["", "## Info", ""]
        for i in info:
            where = " · ".join(x for x in (i["osm"] or "", _fmt_coords(i["coords"])) if x)
            lines.append(f"- {i['check']}: {i['message']}" + (f" — {where}" if where else ""))
    return "\n".join(lines) + "\n"


def write(report, out_dir, resort_id):
    out_dir = Path(out_dir)
    out_dir.mkdir(parents=True, exist_ok=True)
    jp = out_dir / f"{resort_id}.json"
    mp = out_dir / f"{resort_id}.md"
    jp.write_text(json.dumps(report, ensure_ascii=False, indent=1) + "\n", encoding="utf-8")
    mp.write_text(to_markdown(report), encoding="utf-8")
    return jp, mp


# ----------------------------------------------------------------------
# Registry (lib/resorts.dart) lookup for O2/O3
# ----------------------------------------------------------------------

_NUM = r"(-?\d+(?:\.\d+)?)"
_LATLNG = rf"LatLng\(\s*{_NUM}\s*,\s*{_NUM}\s*\)"


def registry_view(dart_text, resort_id):
    """{"camera_bounds": (s, w, n, e), "center": (lat, lon)} of the Resort
    with this id in lib/resorts.dart, or None. A plain regex over the
    `Resort(...)` literal; returns None when the layout is not recognised."""
    m = re.search(rf"Resort\(\s*id:\s*'{re.escape(resort_id)}'(.*?)\n\);", dart_text, re.S)
    if not m:
        return None
    body = m.group(1)
    cb = re.search(rf"cameraBounds:\s*LatLngBounds\(\s*(?:const\s+)?{_LATLNG}.*?"
                   rf"(?:const\s+)?{_LATLNG}", body, re.S)
    c = re.search(rf"center:\s*(?:const\s+)?{_LATLNG}", body)
    if not cb:
        return None
    a, b, cc, d = map(float, cb.groups())
    view = {"camera_bounds": (min(a, cc), min(b, d), max(a, cc), max(b, d))}
    if c:
        view["center"] = (float(c.group(1)), float(c.group(2)))
    return view
