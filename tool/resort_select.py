"""Ski-area based selection, ski-network connectivity and the cluster
proposer for tool/fetch_pistes.py (plan: .cc-runs/shiga-central-plan.md
§2, §7, step G4).

Vocabulary
  area     an OSM landuse=winter_sports polygon (way or multipolygon
           relation), e.g. 志賀高原 ジャイアントスキー場 (way 937398573).
  feature  a piste, connection or lift way that passed the inclusion
           policy (resort_config.policy), keyed by "way/<id>".
  network  features joined within a tolerance (TOL_M, 25 m): pistes and
           connections touch anywhere along their geometry; lifts touch
           only at their two ends (stations), with LIFT_END_TOL_M.
  cluster  the registry unit: a set of ski-connected areas.

Area assignment: a feature belongs to the area whose polygon its midpoint
lies in, or is within ASSIGN_BUFFER_M (30 m) of; the nearest one wins if
several qualify (ties: the smaller polygon, then the lower id). So every
feature has at most one area and features spanning two areas are never
emitted twice. A feature with no area is an orphan (QA P5): it is
included when the network joins it to a member area's feature, else
excluded and listed.

Needs shapely/pyproj (tool/requirements.txt).
"""
import math
from collections import defaultdict

import shapely
from shapely.geometry import LineString, MultiPoint, Point, Polygon
from shapely.ops import nearest_points, polygonize, unary_union

TOL_M = 25.0            # piste <-> piste, lift end <-> lift end
LIFT_END_TOL_M = 37.5   # lift end <-> piste (stations sit off the run ends)
ASSIGN_BUFFER_M = 30.0
JOIN_GAP_M = 300.0      # proposer joins components this close (= P3 FAIL limit)
REPORT_RADIUS_M = 5000.0
CAMERA_MARGIN_M = 500.0   # ADR-009 margin around the cluster
PACK_MARGIN_M = 5000.0    # hillshade pack margin around cameraBounds (Madarao)
FETCH_MARGIN_M = 1000.0   # suggested select.bbox margin around the areas
# Portrait phone viewport after app chrome, km (plan §2): z13 ~6 x 10.
Z13_VIEW_KM = (6.0, 10.0)
M_PER_DEG_LAT = 111_320.0


def osm_key(kind, osm_id):
    return f"{kind}/{osm_id}"


# ----------------------------------------------------------------------
# Areas
# ----------------------------------------------------------------------

def _ring(coords):
    return [(p["lon"], p["lat"]) for p in coords if p]


def parse_areas(payload):
    """landuse=winter_sports areas in an Overpass payload (with geometry).

    Returns [{"key", "name", "coords_polygon": shapely Polygon/MultiPolygon
    in WGS84}], sorted by key. Unclosed or empty areas are skipped.
    """
    out = []
    for el in payload.get("elements", []):
        tags = el.get("tags", {})
        if tags.get("landuse") != "winter_sports":
            continue
        poly = None
        if el.get("type") == "way":
            c = _ring(el.get("geometry", []))
            if len(c) >= 4 and c[0] == c[-1]:
                poly = Polygon(c).buffer(0)
        elif el.get("type") == "relation":
            def rings(role):
                lines = [LineString(_ring(m["geometry"])) for m in el.get("members", [])
                         if m.get("role") == role and len(_ring(m.get("geometry", []))) >= 2]
                return list(polygonize(unary_union(lines))) if lines else []
            outer = rings("outer")
            if outer:
                poly = unary_union(outer)
                inner = rings("inner")
                if inner:
                    poly = poly.difference(unary_union(inner))
        if poly is None or poly.is_empty:
            continue
        out.append({"key": osm_key(el["type"], el["id"]),
                    "name": tags.get("name") or "", "wgs": poly})
    return sorted(out, key=lambda a: _key_sort(a["key"]))


def _key_sort(key):
    kind, _, num = key.partition("/")
    return (kind, int(num) if num.isdigit() else 0)


def short_area_name(name):
    """志賀高原 ジャイアントスキー場 -> ジャイアント (for compact output)."""
    for prefix in ("志賀高原 ", "志賀高原"):
        if name.startswith(prefix) and len(name) > len(prefix):
            name = name[len(prefix):]
    for suffix in ("スキー場", "スキーリゾート"):
        if name.endswith(suffix) and len(name) > len(suffix):
            name = name[: -len(suffix)]
    return name.strip() or "?"


def is_degenerate(coords):
    """QA L1: a lift that is a closed ring (first == last vertex) or has
    fewer than 2 distinct points. Such ways are excluded from the output."""
    return len(set(map(tuple, coords))) < 2 or tuple(coords[0]) == tuple(coords[-1])


# ----------------------------------------------------------------------
# Features (UTM)
# ----------------------------------------------------------------------

def build_features(pistes, lifts, transform_fn):
    """UTM feature records for pistes (incl. connections) and lifts.

    transform_fn(geom) reprojects a WGS84 shapely geometry to UTM metres.
    Each record: {"key", "kind": "piste"|"lift", "name", "src": the input
    dict, "geom", "touch" (what can touch the network), "mid" (Point)}.
    """
    feats = []
    for p in pistes:
        c = p["coords"]
        closed = len(c) >= 4 and c[0] == c[-1]
        geom = transform_fn(Polygon(c).buffer(0) if closed else LineString(c))
        if geom.is_empty:
            continue
        mid = geom.representative_point() if closed else geom.interpolate(0.5, normalized=True)
        feats.append({"key": osm_key("way", p.get("id")), "kind": "piste",
                      "name": p.get("name"), "src": p, "geom": geom,
                      "touch": geom, "mid": mid})
    for lift in lifts:
        geom = transform_fn(LineString(lift["coords"]))
        ends = MultiPoint([geom.coords[0], geom.coords[-1]])
        feats.append({"key": osm_key("way", lift.get("id")), "kind": "lift",
                      "name": lift.get("name"), "src": lift, "geom": geom,
                      "touch": ends, "mid": geom.interpolate(0.5, normalized=True)})
    return feats


def utm_areas(areas, transform_fn):
    return [{**a, "geom": transform_fn(a["wgs"])} for a in areas]


def assign_areas(feats, areas_utm, buffer_m=ASSIGN_BUFFER_M):
    """Sets feat["area"] (area key or None) and feat["near_areas"] (every
    area within buffer_m of the midpoint, nearest first)."""
    tree = shapely.STRtree([a["geom"] for a in areas_utm]) if areas_utm else None
    for f in feats:
        cands = []
        if tree is not None:
            for i in tree.query(f["mid"], predicate="dwithin", distance=buffer_m):
                a = areas_utm[int(i)]
                cands.append((a["geom"].distance(f["mid"]), a["geom"].area,
                              _key_sort(a["key"]), a["key"]))
        cands.sort()
        f["near_areas"] = [c[3] for c in cands]
        f["area"] = cands[0][3] if cands else None
    return feats


# ----------------------------------------------------------------------
# Network
# ----------------------------------------------------------------------

def _edge(fa, fb, tol, lift_end_tol):
    """Whether two features touch (see the module docstring)."""
    if fa["kind"] == "lift" and fb["kind"] == "lift":
        return fa["touch"].distance(fb["touch"]) <= tol
    if fa["kind"] == "lift" or fb["kind"] == "lift":
        return fa["touch"].distance(fb["touch"]) <= lift_end_tol
    return fa["geom"].distance(fb["geom"]) <= tol


def components(feats, tol=TOL_M, lift_end_tol=LIFT_END_TOL_M):
    """Connected components: list of sorted index lists, largest first
    (ties: by the smallest feature key, for determinism)."""
    parent = list(range(len(feats)))

    def find(i):
        while parent[i] != i:
            parent[i] = parent[parent[i]]
            i = parent[i]
        return i

    if feats:
        reach = max(tol, lift_end_tol)
        tree = shapely.STRtree([f["touch"] for f in feats])
        for i, f in enumerate(feats):
            for j in tree.query(f["touch"], predicate="dwithin", distance=reach):
                j = int(j)
                if j > i and find(i) != find(j) and _edge(f, feats[j], tol, lift_end_tol):
                    parent[find(i)] = find(j)
    groups = defaultdict(list)
    for i in range(len(feats)):
        groups[find(i)].append(i)
    comps = [sorted(g) for g in groups.values()]
    comps.sort(key=lambda g: (-len(g), min(_key_sort(feats[i]["key"]) for i in g)))
    return comps


def _comp_geom(feats, comp):
    return unary_union([feats[i]["touch"] for i in comp])


def component_gap(feats, comp_a, comp_b):
    """(distance_m, feat_index_a, point_a, feat_index_b, point_b) of the
    nearest pair of features between two components (UTM points)."""
    ga = shapely.STRtree([feats[i]["touch"] for i in comp_a])
    best = None
    for j in comp_b:
        k = int(ga.nearest(feats[j]["touch"]))
        i = comp_a[k]
        d = feats[i]["touch"].distance(feats[j]["touch"])
        if best is None or d < best[0]:
            best = (d, i, j)
    d, i, j = best
    pa, pb = nearest_points(feats[i]["touch"], feats[j]["touch"])
    return d, i, pa, j, pb


def gap_tree(feats, comps):
    """Minimum spanning tree over components (single linkage). Returns
    [(distance_m, comp_a, comp_b, gap tuple)] sorted by distance; each
    edge is the shortest hop that would join two parts of the network."""
    n = len(comps)
    if n < 2:
        return []
    geoms = [_comp_geom(feats, c) for c in comps]
    pairs = sorted((geoms[a].distance(geoms[b]), a, b)
                   for a in range(n) for b in range(a + 1, n))
    parent = list(range(n))

    def find(i):
        while parent[i] != i:
            parent[i] = parent[parent[i]]
            i = parent[i]
        return i

    out = []
    for d, a, b in pairs:
        if find(a) != find(b):
            parent[find(a)] = find(b)
            out.append((d, a, b, component_gap(feats, comps[a], comps[b])))
            if len(out) == n - 1:
                break
    return out


# ----------------------------------------------------------------------
# Selection by areas
# ----------------------------------------------------------------------

def select_by_areas(feats, areas_utm, member_keys, tol=TOL_M, lift_end_tol=LIFT_END_TOL_M):
    """Area-mode selection. feats must already be assigned (assign_areas).

    Returns {"selected": [feat], "orphans_in": [feat], "orphans_out":
    [feat], "leaked": [feat], "missing_areas": [key]}. "leaked" are
    features of non-member areas whose midpoint is inside the convex hull
    of the member areas (QA P4: confirms they are excluded).
    """
    members = set(member_keys)
    known = {a["key"] for a in areas_utm}
    missing = sorted(members - known, key=_key_sort)
    member_feats = [f for f in feats if f["area"] in members]
    orphans = [f for f in feats if f["area"] is None]
    pool = member_feats + orphans
    comps = components(pool, tol, lift_end_tol)
    orphans_in, orphans_out = [], []
    for comp in comps:
        has_member = any(pool[i]["area"] is not None for i in comp)
        for i in comp:
            if pool[i]["area"] is None:
                (orphans_in if has_member else orphans_out).append(pool[i])
    keep = {id(f) for f in member_feats + orphans_in}
    selected = [f for f in feats if id(f) in keep]  # input order preserved
    hull = unary_union([a["geom"] for a in areas_utm if a["key"] in members]).convex_hull \
        if member_feats else None
    leaked = [f for f in feats if f["area"] is not None and f["area"] not in members
              and hull is not None and hull.contains(f["mid"])]
    return {"selected": selected, "orphans_in": orphans_in, "orphans_out": orphans_out,
            "leaked": leaked, "missing_areas": missing}


# ----------------------------------------------------------------------
# Bounds
# ----------------------------------------------------------------------

def _m_per_deg_lon(lat):
    return M_PER_DEG_LAT * math.cos(math.radians(lat))


def expand_bounds(b, margin_m):
    """b = (south, west, north, east) degrees, grown by margin_m."""
    s, w, n, e = b
    lat = (s + n) / 2
    dlat = margin_m / M_PER_DEG_LAT
    dlon = margin_m / _m_per_deg_lon(lat)
    return (s - dlat, w - dlon, n + dlat, e + dlon)


def bounds_size_km(b):
    s, w, n, e = b
    lat = (s + n) / 2
    return ((e - w) * _m_per_deg_lon(lat) / 1000, (n - s) * M_PER_DEG_LAT / 1000)


def outward(b, step=0.01):
    """Rounds bounds outward to a step (pack/fetch bboxes)."""
    s, w, n, e = b
    f = 1 / step
    return (math.floor(s * f + 1e-9) / f, math.floor(w * f + 1e-9) / f,
            math.ceil(n * f - 1e-9) / f, math.ceil(e * f - 1e-9) / f)


def propose_view(extent):
    """Proposed camera bounds, centre, zooms and boxes for an extent
    (south, west, north, east) of the cluster (plan §2 arithmetic)."""
    camera = expand_bounds(extent, CAMERA_MARGIN_M)
    w_km, h_km = bounds_size_km(extent)
    zw, zh = Z13_VIEW_KM
    if w_km <= zw / 2 and h_km <= zh / 2:
        initial = 14.0
    elif w_km <= zw and h_km <= zh:
        initial = 13.5
    else:
        initial = 13.0
    return {
        "extent": extent,
        "extent_km": (w_km, h_km),
        "camera_bounds": tuple(round(v, 3) for v in camera),
        "center": (round((extent[0] + extent[2]) / 2, 4), round((extent[1] + extent[3]) / 2, 4)),
        "initial_zoom": initial,
        "min_zoom": 13.0,
        "fits_z13": w_km <= zw and h_km <= zh,
        "pack_bbox": outward(expand_bounds(camera, PACK_MARGIN_M)),
        "fetch_bbox": outward(expand_bounds(extent, FETCH_MARGIN_M)),
    }


def wgs_bounds(geoms_wgs):
    """(south, west, north, east) of WGS84 geometries."""
    w, s, e, n = unary_union(list(geoms_wgs)).bounds
    return (s, w, n, e)


# ----------------------------------------------------------------------
# Proposer
# ----------------------------------------------------------------------

def area_links(feats, areas_by_key, tol=TOL_M, lift_end_tol=LIFT_END_TOL_M):
    """{(area_a, area_b): [evidence str]} between areas. Evidence is a
    feature near both areas (midpoint within ASSIGN_BUFFER_M of each), or
    two touching features assigned to different areas."""
    links = defaultdict(set)

    def label(f):
        src = f["src"]
        t = f"lift:{src.get('aerialway')}" if f["kind"] == "lift" else (
            "connection" if src.get("connection") else "piste")
        return f"{t} '{f['name'] or '-'}' ({f['key']})"

    for f in feats:
        near = [k for k in f["near_areas"] if k in areas_by_key]
        for a in near:
            for b in near:
                if a < b:
                    links[(a, b)].add(f"{label(f)} spans")
    assigned = [f for f in feats if f["area"] in areas_by_key]
    if assigned:
        reach = max(tol, lift_end_tol)
        tree = shapely.STRtree([f["touch"] for f in assigned])
        for i, f in enumerate(assigned):
            for j in tree.query(f["touch"], predicate="dwithin", distance=reach):
                g = assigned[int(j)]
                if int(j) > i and g["area"] != f["area"] and _edge(f, g, tol, lift_end_tol):
                    a, b = sorted((f["area"], g["area"]))
                    links[(a, b)].add(f"{label(f)} x {label(g)}")
    return {k: sorted(v) for k, v in links.items()}


def find_seed(areas, seed):
    """Area key for a seed: an OSM id (int or 'way/N'), or a unique
    substring of the area name. Raises ValueError otherwise."""
    s = str(seed).strip()
    if s.isdigit():
        s = osm_key("way", s)
    for a in areas:
        if a["key"] == s:
            return a["key"]
    hits = [a for a in areas if s and s in a["name"]]
    if len(hits) == 1:
        return hits[0]["key"]
    if not hits:
        raise ValueError(f"no winter_sports area matches {seed!r}")
    raise ValueError(f"{seed!r} matches {len(hits)} areas: "
                     + ", ".join(f"{a['key']} {a['name']}" for a in hits))


def propose(feats, areas_utm, seed_key, tol=TOL_M, lift_end_tol=LIFT_END_TOL_M,
            join_gap=JOIN_GAP_M, report_radius=REPORT_RADIUS_M):
    """Cluster proposal from a seed area. feats must be assigned.

    The seed's network component is N1. Components within join_gap of the
    growing cluster join it (single linkage) with their gap recorded (QA
    P3 WARN: probably a missing OSM link). Components further away but
    within report_radius are grouped into "nearby" networks (same linkage),
    not joined. Orphan-only components ("fragments") never join.
    An area is a member if most of its features are in the cluster.

    Returns {"comps", "comp_of", "seed_comp", "joined": [(comp, gap_m,
    attached_comp, component_gap)], "nearby": [{"comps", "distance",
    "gap"}], "fragments": [comp], "members": [area key], "per_area":
    {key: [in cluster, total]}, "comp_areas": fn([comp]) -> [(area,
    count)], "links": area_links(...)}. Geometry is UTM.
    """
    comps = components(feats, tol, lift_end_tol)
    comp_of = {}
    for ci, comp in enumerate(comps):
        for i in comp:
            comp_of[i] = ci
    seed_feats = [i for i, f in enumerate(feats) if f["area"] == seed_key]
    if not seed_feats:
        raise ValueError(f"seed area {seed_key} has no included features")
    # The seed's main component: the one holding most of its features.
    votes = defaultdict(int)
    for i in seed_feats:
        votes[comp_of[i]] += 1
    seed_comp = min(votes, key=lambda c: (-votes[c], c))

    geoms = [_comp_geom(feats, c) for c in comps]
    # Components made only of orphans never join or get a label: area
    # selection includes an orphan only if it touches the network (P5).
    has_area = [any(feats[i]["area"] is not None for i in comp) for comp in comps]
    # (comp, gap_m, attached-to comp, component_gap tuple); N1 first.
    joined = [(seed_comp, 0.0, None, None)]
    in_cluster = {seed_comp}
    while True:
        best = None
        for c in range(len(comps)):
            if c in in_cluster or not has_area[c]:
                continue
            for jc in sorted(in_cluster):
                d = geoms[jc].distance(geoms[c])
                if best is None or (d, c) < (best[0], best[1]):
                    best = (d, c, jc)
        if best is None or best[0] > join_gap:
            break
        d, c, jc = best
        joined.append((c, d, jc, component_gap(feats, comps[jc], comps[c])))
        in_cluster.add(c)

    # Nearby networks: other components within report_radius, grouped by
    # the same single linkage (join_gap), largest first.
    cluster_geom = unary_union([geoms[c] for c in in_cluster])
    near = [c for c in range(len(comps)) if c not in in_cluster and has_area[c]
            and cluster_geom.distance(geoms[c]) <= report_radius]
    group = {c: c for c in near}

    def root(c):
        while group[c] != c:
            c = group[c]
        return c

    for x in near:
        for y in near:
            if x < y and root(x) != root(y) and geoms[x].distance(geoms[y]) <= join_gap:
                group[root(y)] = root(x)
    networks = defaultdict(list)
    for c in near:
        networks[root(c)].append(c)
    nearby = []
    for cs in networks.values():
        d, c = min((cluster_geom.distance(geoms[c]), c) for c in cs)
        nearest = min(in_cluster, key=lambda jc: (geoms[jc].distance(geoms[c]), jc))
        nearby.append({"comps": sorted(cs), "distance": d,
                       "gap": component_gap(feats, comps[nearest], comps[c])})
    nearby.sort(key=lambda n: (-sum(len(comps[c]) for c in n["comps"]), n["distance"]))
    fragments = [c for c in range(len(comps)) if not has_area[c]]

    # Area membership by majority of features.
    per_area = defaultdict(lambda: [0, 0])  # key -> [in cluster, total]
    for i, f in enumerate(feats):
        if f["area"] is None:
            continue
        per_area[f["area"]][1] += 1
        if comp_of[i] in in_cluster:
            per_area[f["area"]][0] += 1
    members = sorted((k for k, (a, t) in per_area.items() if a * 2 > t), key=_key_sort)
    by_key = {a["key"]: a for a in areas_utm}

    def comp_areas(cs):
        cnt = defaultdict(int)
        for i in (i for c in cs for i in comps[c]):
            cnt[feats[i]["area"]] += 1
        return sorted(cnt.items(), key=lambda kv: (-kv[1], str(kv[0])))

    member_set = set(members)
    links = area_links([f for f in feats if f["area"] in member_set], by_key, tol, lift_end_tol)
    return {
        "comps": comps, "comp_of": comp_of, "seed_comp": seed_comp,
        "joined": joined, "nearby": nearby, "fragments": fragments, "members": members,
        "per_area": dict(per_area), "comp_areas": comp_areas, "links": links,
    }
