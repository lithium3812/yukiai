#!/usr/bin/env python3
"""Render preview PNGs of a resort overlay as the app would draw it.

Output: build/preview/<id>-z13.png, -z14.png, -z15.png (one per --zoom).
Each image covers the resort frame (cameraBounds from lib/resorts.dart
united with the data extent, plus a margin; or --bounds) and has a
footer with the render settings and the numbered QA items.

Layers, bottom to top, mirroring lib/map_page.dart:
  1. background: white, or the GSI blank map (--underlay blank, fetched
     over the network and cached in build/preview/cache/; maxNativeZoom
     14 like the app, so z15 upscales the z14 tiles)
  2. the bundled hillshade pack at kHillshadeOpacity (--no-hillshade to
     drop it; the app has it OFF by default behind the pseudo-3D toggle)
  3. piste fills per difficulty (kLegendDifficulties), advanced hatch
  4. lift casings, lift cores, uphill chevrons (z >= 15), bottom-station
     dots, top-station arrowheads (ADR-013/014)
  5. lift labels (z >= 14), greedy overlap removal longest lift first;
     the "screen" is the whole image, so edge behaviour differs from a
     phone viewport
  6. cameraBounds as a dashed blue rectangle (registry resorts or
     --camera-bounds)
  7. numbered red QA markers from build/qa/<id>.json (items with coords)

Style constants are copied from the Dart sources and checked against
them by tool/tests/test_preview_resort.py. Sizes are logical pixels times
--scale (default 2); geometry is drawn --supersample times larger and
downsampled for anti-aliasing.

Usage (repo root, tool venv):
  ~/.venvs/yukiai-tool/bin/python tool/preview_resort.py --resort madarao
  ... --resort madarao --underlay blank --zoom 14
  # a generated asset that is in neither tool/resorts.json nor the app:
  ... --id shiga --geojson /tmp/shiga_pistes.geojson \\
      --hillshade-dir /tmp/shiga_hillshade --qa build/qa/shiga.json
"""
import argparse
import io
import json
import math
import re
import sys
import time
import urllib.request
from pathlib import Path

from PIL import Image, ImageChops, ImageDraw, ImageFont

sys.path.insert(0, str(Path(__file__).resolve().parent))
import resort_config  # noqa: E402
import resort_qa  # noqa: E402

REPO = resort_config.REPO_ROOT

# ----------------------------------------------------------------------
# Style, mirrored from the Dart sources (test_preview_resort.py checks)
# ----------------------------------------------------------------------

# lib/pistes.dart kLegendDifficulties: (difficulties, base RGB, alpha, hatched)
DIFFICULTY_STYLES = [
    (("easy",), 0x4CAF50, 0.40, False),
    (("intermediate",), 0xE53935, 0.40, False),
    (("advanced",), 0x212121, 0.18, True),
    (("expert", "freeride"), 0x6A1B9A, 0.20, False),
]
# PisteArea.fillColor fallback: Colors.grey (0xFF9E9E9E) at 0.10.
UNTAGGED_STYLE = (0x9E9E9E, 0.10)
# PisteArea.drawOrder
DRAW_ORDER = {"easy": 1, "intermediate": 2, "advanced": 3, "expert": 4, "freeride": 5}

# lib/pistes.dart LiftLine
LIFT_CORE_COLOR = 0x212121
LIFT_CORE_WIDTH = 2.0
LIFT_CASING_COLOR = 0xFFFFFF
LIFT_CASING_WIDTH = 4.5
STATION_RADIUS = 4.0
STATION_BORDER_WIDTH = 1.5

# lib/lift_direction.dart
ARROW_LENGTH = 10.0
ARROW_BASE_WIDTH = 9.0
ARROW_CASING_WIDTH = 3.0
ARROW_BACKOFF_M = 25.0
CHEVRON_MIN_ZOOM = 15
CHEVRON_DEPTH = 4.0
CHEVRON_HALF_WIDTH = 4.5
CHEVRON_STROKE_WIDTH = 1.6
CHEVRON_CASING_WIDTH = 3.6
CHEVRON_SPACING = 72.0
CHEVRON_BOTTOM_INSET = 24.0
CHEVRON_TOP_INSET = ARROW_LENGTH + 14

# lib/lift_labels.dart
LABEL_MIN_ZOOM = 14
LABEL_FONT_SIZE = 11.0
LABEL_PADDING = 3.0
LABEL_HALO_WIDTH = 3.0
LABEL_COLOR = 0x212121

# lib/hatch.dart
HATCH_SPACING_M = 30.0
HATCH_ANGLE_DEG = 45.0
HATCH_COLOR = 0x212121
HATCH_ALPHA = 0.80
HATCH_STROKE_WIDTH = 0.8

# lib/terrain_tiles.dart
HILLSHADE_OPACITY = 0.23

# lib/map_page.dart: GSI blank map, maxNativeZoom 14 (ADR-012)
BLANK_URL = "https://cyberjapandata.gsi.go.jp/xyz/blank/{z}/{x}/{y}.png"
BLANK_MAX_ZOOM = 14

QA_COLORS = {"FAIL": (198, 40, 40), "WARN": (230, 81, 0), "INFO": (21, 101, 192)}
CAMERA_BOUNDS_COLOR = (21, 101, 192)

FONT_CANDIDATES = [
    ("/usr/share/fonts/opentype/noto/NotoSansCJK-Bold.ttc", 0),
    ("/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc", 0),
    ("/System/Library/Fonts/ヒラギノ角ゴシック W6.ttc", 0),
    ("C:/Windows/Fonts/meiryob.ttc", 0),
    ("/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf", 0),
]

EARTH_RADIUS = 6378137.0
TILE = 256


def rgb(c):
    return ((c >> 16) & 255, (c >> 8) & 255, c & 255)


def style_for(difficulty):
    """(base RGB int, alpha, hatched) for an OSM difficulty."""
    for diffs, base, alpha, hatched in DIFFICULTY_STYLES:
        if difficulty in diffs:
            return base, alpha, hatched
    return UNTAGGED_STYLE[0], UNTAGGED_STYLE[1], False


# ----------------------------------------------------------------------
# Projection (Web Mercator, logical pixels at a zoom)
# ----------------------------------------------------------------------

def world_px(lat, lon, zoom):
    """Slippy-map world pixel (x, y) of a point at `zoom` (256-px tiles)."""
    n = TILE * 2 ** zoom
    x = (lon + 180.0) / 360.0 * n
    rad = math.radians(lat)
    y = (1.0 - math.log(math.tan(rad) + 1.0 / math.cos(rad)) / math.pi) / 2.0 * n
    return x, y


def metres_per_px(lat, zoom):
    return 2 * math.pi * EARTH_RADIUS * math.cos(math.radians(lat)) / (TILE * 2 ** zoom)


class Frame:
    """Maps lat/lon to image pixels for a bbox at a zoom; `k` image
    pixels per logical pixel."""

    def __init__(self, bounds, zoom, k):
        s, w, n, e = bounds
        self.zoom, self.k = zoom, k
        self.x0, self.y0 = world_px(n, w, zoom)
        x1, y1 = world_px(s, e, zoom)
        self.w_log, self.h_log = x1 - self.x0, y1 - self.y0
        self.size = (math.ceil(self.w_log * k), math.ceil(self.h_log * k))
        self.lat_mid = (s + n) / 2

    def log(self, lat, lon):
        """Logical pixel offset from the frame's top-left."""
        x, y = world_px(lat, lon, self.zoom)
        return x - self.x0, y - self.y0

    def px(self, lat, lon):
        x, y = self.log(lat, lon)
        return x * self.k, y * self.k


# ----------------------------------------------------------------------
# Data loading
# ----------------------------------------------------------------------

def load_overlay(path):
    """(areas, lifts) from a generated GeoJSON. Areas are (difficulty,
    [(outer, [holes])]) in draw order with rings as [(lat, lon)]; lifts
    are dicts with name/points (bottom first)."""
    data = json.loads(Path(path).read_text(encoding="utf-8"))
    areas, lifts = [], []
    for f in data["features"]:
        p, g = f.get("properties") or {}, f["geometry"]
        if p.get("kind") == "piste":
            polys = g["coordinates"] if g["type"] == "MultiPolygon" else [g["coordinates"]]
            parts = [([(lat, lon) for lon, lat, *_ in poly[0]],
                      [[(lat, lon) for lon, lat, *_ in h] for h in poly[1:]]) for poly in polys]
            areas.append((p.get("difficulty"), parts))
        elif p.get("kind") == "lift" and g["type"] == "LineString":
            lifts.append({"name": p.get("name"),
                          "points": [(lat, lon) for lon, lat, *_ in g["coordinates"]]})
    areas.sort(key=lambda a: DRAW_ORDER.get(a[0], 0))
    return areas, lifts


def hillshade_tiles(directory):
    """{zoom: {(x, y): path}} from a pack of flat z-x-y.webp files."""
    tiles = {}
    for p in Path(directory).glob("*-*-*.webp"):
        z, x, y = map(int, p.stem.split("-"))
        tiles.setdefault(z, {})[(x, y)] = p
    return tiles


def load_qa(path):
    """Numbered QA items with coords: [(n, item)], numbering in file
    order over items that have coords (WARN/FAIL first, then INFO, as in
    the markdown report)."""
    if not path or not Path(path).exists():
        return []
    items = json.loads(Path(path).read_text(encoding="utf-8")).get("items", [])
    order = {"FAIL": 0, "WARN": 0, "INFO": 1}
    items = sorted((i for i in items if i.get("coords")),
                   key=lambda i: order.get(i.get("level"), 2))
    return list(enumerate(items, 1))


def marker_points(coords):
    """[(lat, lon)] of a QA item: coords is one [lat, lon] pair or, for
    two-ended items such as a P3 gap, a list of pairs."""
    if coords and isinstance(coords[0], (list, tuple)):
        return [tuple(c) for c in coords]
    return [tuple(coords)]


# ----------------------------------------------------------------------
# Lift geometry (ports of lib/pistes.dart / lib/lift_direction.dart)
# ----------------------------------------------------------------------

def _dist_m(a, b):
    """Equirectangular metres between (lat, lon) points."""
    lat = math.radians((a[0] + b[0]) / 2)
    dx = math.radians(b[1] - a[1]) * EARTH_RADIUS * math.cos(lat)
    dy = math.radians(b[0] - a[0]) * EARTH_RADIUS
    return math.hypot(dx, dy)


def lift_label(name):
    """LiftLine.label: trimmed, leading `No. ` collapsed to `No.`."""
    if name is None:
        return None
    t = name.strip()
    return re.sub(r"^No\.\s+", "No.", t, count=1) if t else None


def lift_length(points):
    return sum(_dist_m(points[i - 1], points[i]) for i in range(1, len(points)))


def lift_midpoint(points):
    """Point at half the length, linear in lat/lon within a segment."""
    lengths = [_dist_m(points[i - 1], points[i]) for i in range(1, len(points))]
    total = sum(lengths)
    if total == 0:
        return points[0]
    remaining = total / 2
    for i, length in enumerate(lengths):
        if remaining <= length and length > 0:
            t = remaining / length
            a, b = points[i], points[i + 1]
            return a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t
        remaining -= length
    return points[-1]


def arrow_bearing(points, backoff=ARROW_BACKOFF_M):
    """liftArrowBearing: screen angle (atan2, y down) of the chord from
    `backoff` metres back along the line to the top station."""
    if len(points) < 2:
        return None
    top = points[-1]
    cos_lat = math.cos(math.radians(top[0]))

    def xy(p):
        return (math.radians(p[1] - top[1]) * EARTH_RADIUS * cos_lat,
                math.radians(p[0] - top[0]) * EARTH_RADIUS)

    remaining = backoff
    start = xy(points[0])
    for i in range(len(points) - 1, 0, -1):
        b, a = xy(points[i]), xy(points[i - 1])
        seg = math.hypot(a[0] - b[0], a[1] - b[1])
        if seg >= remaining and seg > 0:
            f = remaining / seg
            start = (b[0] + (a[0] - b[0]) * f, b[1] + (a[1] - b[1]) * f)
            break
        remaining -= seg
    cx, cy = -start[0], -start[1]
    if cx == 0 and cy == 0:
        return None
    return math.atan2(-cy, cx)


def arrowhead_vertices(tip, angle, length=ARROW_LENGTH, base=ARROW_BASE_WIDTH):
    dx, dy = math.cos(angle), math.sin(angle)
    lx, ly = dy, -dx
    bx, by = tip[0] - dx * length, tip[1] - dy * length
    h = base / 2
    return [tip, (bx + lx * h, by + ly * h), (bx - lx * h, by - ly * h)]


def chevron_vertices(centre, angle, depth=CHEVRON_DEPTH, half=CHEVRON_HALF_WIDTH):
    dx, dy = math.cos(angle), math.sin(angle)
    lx, ly = dy, -dx
    ax, ay = centre[0] + dx * depth / 2, centre[1] + dy * depth / 2
    bx, by = centre[0] - dx * depth / 2, centre[1] - dy * depth / 2
    return [(bx + lx * half, by + ly * half), (ax, ay), (bx - lx * half, by - ly * half)]


def chevron_placements(pts, spacing=CHEVRON_SPACING, inset=CHEVRON_BOTTOM_INSET,
                       arrow_inset=CHEVRON_TOP_INSET):
    """chevronPlacements without viewport culling: [(centre, angle)] on
    screen points `pts` (bottom first)."""
    if len(pts) < 2:
        return []
    cum = [0.0]
    for i in range(1, len(pts)):
        cum.append(cum[-1] + math.dist(pts[i - 1], pts[i]))
    total = cum[-1]
    lo, hi = inset, total - arrow_inset
    if total == 0 or hi < lo:
        return []
    mid = total / 2
    ds = []
    off = spacing / 2
    while True:
        below, above = mid - off, mid + off
        bok, aok = below >= lo, above <= hi
        if not bok and not aok:
            break
        if bok:
            ds.append(below)
        if aok:
            ds.append(above)
        off += spacing
    ds.sort()
    out, seg = [], 0
    for d in ds:
        while seg < len(pts) - 2 and (cum[seg + 1] < d or cum[seg + 1] == cum[seg]):
            seg += 1
        a, b = pts[seg], pts[seg + 1]
        length = cum[seg + 1] - cum[seg]
        if length == 0:
            continue
        t = (d - cum[seg]) / length
        out.append(((a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t),
                    math.atan2(b[1] - a[1], b[0] - a[0])))
    return out


def select_labels(candidates, viewport):
    """selectLiftLabels: candidates are (label, length, rect) with rect
    (l, t, r, b); greedy longest first, then by label; must lie fully in
    the viewport and not overlap an accepted rect."""
    def overlaps(a, b):
        return a[0] < b[2] and b[0] < a[2] and a[1] < b[3] and b[1] < a[3]

    vl, vt, vr, vb = viewport
    accepted = []
    for c in sorted(candidates, key=lambda c: (-c[1], c[0])):
        l, t, r, b = c[2]
        if l < vl or t < vt or r > vr or b > vb:
            continue
        if any(overlaps(a[2], c[2]) for a in accepted):
            continue
        accepted.append(c)
    return accepted


# ----------------------------------------------------------------------
# Raster helpers
# ----------------------------------------------------------------------

def load_font(size):
    for path, index in FONT_CANDIDATES:
        if Path(path).exists():
            return ImageFont.truetype(path, max(1, round(size)), index=index)
    return ImageFont.load_default(size=max(1, round(size)))


def composite_colour(canvas, mask, colour, alpha):
    """Composite a flat colour through an L mask scaled by alpha."""
    layer = Image.new("RGBA", canvas.size, rgb(colour) + (0,))
    layer.putalpha(mask.point(lambda v: round(v * alpha)))
    canvas.alpha_composite(layer)


def round_line(draw, pts, width, fill):
    """Polyline with round caps and joins (Flutter's Polyline defaults)."""
    w = max(1, round(width))
    draw.line(pts, fill=fill, width=w, joint="curve")
    r = width / 2
    for x, y in (pts[0], pts[-1]):
        draw.ellipse((x - r, y - r, x + r, y + r), fill=fill)


def disc(draw, c, r, fill):
    draw.ellipse((c[0] - r, c[1] - r, c[0] + r, c[1] + r), fill=fill)


def tile_mosaic(frame, tiles_at, tz, missing=None):
    """RGBA image of the frame built from XYZ tiles at zoom tz, resampled
    to frame.size. `tiles_at(x, y)` returns a PIL image or None; pixels
    without a tile are transparent (or `missing`)."""
    f = 2 ** (tz - frame.zoom)  # tz pixels per frame-zoom pixel
    gx0, gy0 = frame.x0 * f, frame.y0 * f
    gx1, gy1 = (frame.x0 + frame.w_log) * f, (frame.y0 + frame.h_log) * f
    tx0, ty0 = int(gx0 // TILE), int(gy0 // TILE)
    tx1, ty1 = int((gx1 - 1e-9) // TILE), int((gy1 - 1e-9) // TILE)
    mosaic = Image.new("RGBA", ((tx1 - tx0 + 1) * TILE, (ty1 - ty0 + 1) * TILE),
                       missing or (0, 0, 0, 0))
    found = 0
    for tx in range(tx0, tx1 + 1):
        for ty in range(ty0, ty1 + 1):
            im = tiles_at(tx, ty)
            if im is not None:
                mosaic.paste(im.convert("RGBA"), ((tx - tx0) * TILE, (ty - ty0) * TILE))
                found += 1
    box = (gx0 - tx0 * TILE, gy0 - ty0 * TILE, gx1 - tx0 * TILE, gy1 - ty0 * TILE)
    return mosaic.transform(frame.size, Image.Transform.EXTENT, box,
                            Image.Resampling.BICUBIC), found


def blank_tile_fetcher(cache_dir, user_agent):
    cache_dir.mkdir(parents=True, exist_ok=True)
    stats = {"fetched": 0, "cached": 0, "missing": 0}

    def fetch(z, x, y):
        path = cache_dir / f"{z}-{x}-{y}.png"
        missing = cache_dir / f"{z}-{x}-{y}.404"
        if path.exists():
            stats["cached"] += 1
            return Image.open(path)
        if missing.exists():
            stats["missing"] += 1
            return None
        req = urllib.request.Request(BLANK_URL.format(z=z, x=x, y=y),
                                     headers={"User-Agent": user_agent})
        try:
            with urllib.request.urlopen(req, timeout=30) as r:
                data = r.read()
        except urllib.error.HTTPError as e:
            if e.code == 404:
                missing.touch()
                stats["missing"] += 1
                return None
            raise
        path.write_bytes(data)
        stats["fetched"] += 1
        time.sleep(0.1)
        return Image.open(io.BytesIO(data))

    return fetch, stats


def dashed_rect(draw, box, colour, width, dash):
    l, t, r, b = box
    for (x0, y0), (x1, y1) in (((l, t), (r, t)), ((r, t), (r, b)), ((r, b), (l, b)), ((l, b), (l, t))):
        length = math.hypot(x1 - x0, y1 - y0)
        n = max(1, int(length // dash))
        for i in range(0, n, 2):
            a, c = i / n, min(1, (i + 1) / n)
            draw.line((x0 + (x1 - x0) * a, y0 + (y1 - y0) * a,
                       x0 + (x1 - x0) * c, y0 + (y1 - y0) * c), fill=colour, width=width)


# ----------------------------------------------------------------------
# Rendering
# ----------------------------------------------------------------------

def render(zoom, bounds, areas, lifts, *, scale, ss, hillshade=None,
           hillshade_opacity=HILLSHADE_OPACITY, underlay=None, camera_bounds=None,
           qa_items=(), title=""):
    """One preview image (RGB). Returns (image, stats)."""
    big = Frame(bounds, zoom, scale * ss)
    k = big.k
    canvas = Image.new("RGBA", big.size, (255, 255, 255, 255))
    stats = {}

    # 1. underlay
    if underlay is not None:
        tz = min(zoom, BLANK_MAX_ZOOM)
        im, n = tile_mosaic(big, lambda x, y: underlay(tz, x, y), tz, missing=(255, 255, 255, 255))
        canvas.alpha_composite(im)
        stats["underlay_tiles"] = n

    # 2. hillshade (native zoom: this one, else the nearest bundled one,
    # like the app's min/maxNativeZoom)
    if hillshade:
        zs = sorted(hillshade)
        tz = zoom if zoom in hillshade else (max([z for z in zs if z < zoom], default=zs[0]))
        im, n = tile_mosaic(big, lambda x, y: (Image.open(hillshade[tz][(x, y)])
                                               if (x, y) in hillshade[tz] else None), tz)
        a = im.getchannel("A").point(lambda v: round(v * hillshade_opacity))
        im.putalpha(a)
        canvas.alpha_composite(im)
        stats["hillshade_tiles"] = n
        stats["hillshade_zoom"] = tz

    # 3. piste fills and the advanced hatch
    hatch_mask = Image.new("L", big.size, 0)
    for difficulty, parts in areas:
        base, alpha, hatched = style_for(difficulty)
        mask = Image.new("L", big.size, 0)
        d = ImageDraw.Draw(mask)
        for outer, holes in parts:
            d.polygon([big.px(*p) for p in outer], fill=255)
            for h in holes:
                d.polygon([big.px(*p) for p in h], fill=0)
        composite_colour(canvas, mask, base, alpha)
        if hatched:
            hatch_mask = ImageChops.lighter(hatch_mask, mask)
    if hatch_mask.getbbox():
        lines = Image.new("L", big.size, 0)
        d = ImageDraw.Draw(lines)
        spacing = HATCH_SPACING_M / metres_per_px(big.lat_mid, zoom) * k
        a = math.radians(HATCH_ANGLE_DEG)
        dx, dy = math.cos(a), -math.sin(a)  # along the line, screen y down
        nx, ny = -dy, dx                     # perpendicular
        diag = math.hypot(*big.size)
        # Anchor the grid to world pixels so it does not shift with the frame.
        ox, oy = -big.x0 * k, -big.y0 * k
        u0 = ox * nx + oy * ny
        kmin = math.floor((-diag - u0) / spacing)
        kmax = math.ceil((diag - u0) / spacing)
        w = max(1, round(HATCH_STROKE_WIDTH * k))
        for i in range(kmin, kmax + 1):
            u = u0 + i * spacing
            cx, cy = nx * u, ny * u
            d.line((cx - dx * diag, cy - dy * diag, cx + dx * diag, cy + dy * diag), fill=255, width=w)
        composite_colour(canvas, ImageChops.multiply(lines, hatch_mask), HATCH_COLOR, HATCH_ALPHA)

    # 4. lifts
    d = ImageDraw.Draw(canvas)
    screen = [[big.px(*p) for p in l["points"]] for l in lifts if len(l["points"]) >= 2]
    white, dark = rgb(LIFT_CASING_COLOR) + (255,), rgb(LIFT_CORE_COLOR) + (255,)
    for pts in screen:
        round_line(d, pts, LIFT_CASING_WIDTH * k, white)
    for pts in screen:
        round_line(d, pts, LIFT_CORE_WIDTH * k, dark)
    chevrons = 0
    if zoom >= CHEVRON_MIN_ZOOM:
        for pts in screen:
            log_pts = [(x / k, y / k) for x, y in pts]
            for centre, angle in chevron_placements(log_pts):
                v = [(x * k, y * k) for x, y in chevron_vertices(centre, angle)]
                round_line(d, v, CHEVRON_CASING_WIDTH * k, white)
                round_line(d, v, CHEVRON_STROKE_WIDTH * k, dark)
                chevrons += 1
    stats["chevrons"] = chevrons
    for pts in screen:  # bottom dots: border straddles the radius
        disc(d, pts[0], (STATION_RADIUS + STATION_BORDER_WIDTH / 2) * k, white)
        disc(d, pts[0], (STATION_RADIUS - STATION_BORDER_WIDTH / 2) * k, dark)
    for l in lifts:
        angle = arrow_bearing(l["points"])
        if angle is None:
            continue
        tip = big.log(*l["points"][-1])
        v = [(x * k, y * k) for x, y in arrowhead_vertices(tip, angle)]
        d.line(v + [v[0]], fill=white, width=max(1, round(ARROW_CASING_WIDTH * k)), joint="curve")
        for x, y in v:
            disc(d, (x, y), ARROW_CASING_WIDTH * k / 2, white)
        d.polygon(v, fill=dark)

    # Downsample; text and markers are drawn at the final resolution.
    small = Frame(bounds, zoom, scale)
    img = canvas.resize(small.size, Image.Resampling.LANCZOS)
    d = ImageDraw.Draw(img)

    # 6. cameraBounds (under the labels so labels stay readable)
    if camera_bounds:
        s, w, n, e = camera_bounds
        x0, y0 = small.px(n, w)
        x1, y1 = small.px(s, e)
        dashed_rect(d, (x0, y0, x1, y1), CAMERA_BOUNDS_COLOR + (255,), max(1, round(1.5 * scale)),
                    6 * scale)

    # 5. labels
    shown = 0
    if zoom >= LABEL_MIN_ZOOM:
        font = load_font(LABEL_FONT_SIZE * scale)
        asc, desc = font.getmetrics()
        cands = []
        for l in lifts:
            label = lift_label(l["name"])
            if not label or len(l["points"]) < 2:
                continue
            cx, cy = small.log(*lift_midpoint(l["points"]))
            tw = font.getlength(label) / scale
            th = (asc + desc) / scale
            hw, hh = tw / 2 + LABEL_PADDING, th / 2 + LABEL_PADDING
            cands.append((label, lift_length(l["points"]), (cx - hw, cy - hh, cx + hw, cy + hh)))
        for label, _, (l_, t, r, b) in select_labels(cands, (0, 0, small.w_log, small.h_log)):
            d.text(((l_ + r) / 2 * scale, (t + b) / 2 * scale), label, font=font, anchor="mm",
                   fill=rgb(LABEL_COLOR) + (255,), stroke_width=max(1, round(LABEL_HALO_WIDTH / 2 * scale)),
                   stroke_fill=(255, 255, 255, 255))
            shown += 1
        stats["labels"] = f"{shown}/{len(cands)}"

    # 7. QA markers
    mfont = load_font(10 * scale)
    off = []
    for n_, item in qa_items:
        pts = [small.px(lat, lon) for lat, lon in marker_points(item["coords"])]
        pts = [(x, y) for x, y in pts if 0 <= x < img.width and 0 <= y < img.height]
        if not pts:
            off.append(n_)
            continue
        r = 8 * scale
        colour = QA_COLORS.get(item.get("level"), QA_COLORS["INFO"])
        for x, y in pts:
            disc(d, (x, y), r + scale, (255, 255, 255, 255))
            disc(d, (x, y), r, colour + (255,))
            d.text((x, y), str(n_), font=mfont, anchor="mm", fill=(255, 255, 255, 255))
    stats["qa_markers"] = len(qa_items) - len(off)

    return add_footer(img.convert("RGB"), title, qa_items, off, scale), stats


def add_footer(img, title, qa_items, off, scale):
    font = load_font(10 * scale)
    lines = [title]
    for n_, i in qa_items:
        lines.append(f"{n_}. {i['check']} {i['level']} {i['message']}"
                     + (f" [{i['osm']}]" if i.get("osm") else "")
                     + (" (outside frame)" if n_ in off else ""))
    # Wrap to the image width.
    wrapped = []
    maxw = img.width - 12 * scale
    for line in lines:
        cur = ""
        for word in re.split(r"(?<= )", line):  # keep the spaces
            if cur.strip() and font.getlength(cur + word) > maxw:
                wrapped.append(cur.rstrip())
                cur = "    "
            cur += word
        wrapped.append(cur.rstrip())
    lh = round(14 * scale)
    out = Image.new("RGB", (img.width, img.height + lh * len(wrapped) + round(8 * scale)),
                    (245, 245, 245))
    out.paste(img, (0, 0))
    d = ImageDraw.Draw(out)
    for i, line in enumerate(wrapped):
        d.text((6 * scale, img.height + 4 * scale + i * lh), line, font=font, fill=(33, 33, 33))
    return out


# ----------------------------------------------------------------------
# CLI
# ----------------------------------------------------------------------

def data_extent(areas, lifts):
    pts = [p for _, parts in areas for outer, _ in parts for p in outer]
    pts += [p for l in lifts for p in l["points"]]
    if not pts:
        raise SystemExit("overlay has no features")
    lats, lons = [p[0] for p in pts], [p[1] for p in pts]
    return min(lats), min(lons), max(lats), max(lons)


def expand(bounds, margin_m):
    s, w, n, e = bounds
    dlat = margin_m / (math.pi / 180 * EARTH_RADIUS)
    dlon = dlat / math.cos(math.radians((s + n) / 2))
    return s - dlat, w - dlon, n + dlat, e + dlon


def union(a, b):
    return min(a[0], b[0]), min(a[1], b[1]), max(a[2], b[2]), max(a[3], b[3])


def parse_bbox(text):
    v = [float(x) for x in text.split(",")]
    if len(v) != 4 or not (v[0] < v[2] and v[1] < v[3]):
        raise argparse.ArgumentTypeError("expected south,west,north,east")
    return tuple(v)


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--resort", help="resort id in tool/resorts.json (paths taken from there)")
    ap.add_argument("--id", help="output id when not using --resort (default: GeoJSON stem)")
    ap.add_argument("--geojson", help="generated pistes GeoJSON (overrides the config)")
    ap.add_argument("--hillshade-dir", help="hillshade pack directory (overrides the config)")
    ap.add_argument("--qa", help="QA json (default build/qa/<id>.json if it exists)")
    ap.add_argument("--zoom", type=int, action="append", help="zoom(s) to render (default 13 14 15)")
    ap.add_argument("--bounds", type=parse_bbox, help="frame south,west,north,east (default: "
                    "cameraBounds united with the data extent, plus --margin-m)")
    ap.add_argument("--margin-m", type=float, default=300, help="frame margin in metres (default 300)")
    ap.add_argument("--camera-bounds", type=parse_bbox,
                    help="cameraBounds to draw (default: lib/resorts.dart for registry resorts)")
    ap.add_argument("--no-hillshade", action="store_true", help="omit the hillshade layer")
    ap.add_argument("--hillshade-opacity", type=float, default=HILLSHADE_OPACITY)
    ap.add_argument("--underlay", choices=["none", "blank"], default="none",
                    help="blank = GSI 白地図 fetched over the network (cached)")
    ap.add_argument("--scale", type=float, default=2, help="device pixels per logical pixel (default 2)")
    ap.add_argument("--supersample", type=int, default=2, help="anti-aliasing factor (default 2)")
    ap.add_argument("--out-dir", default=str(REPO / "build" / "preview"))
    args = ap.parse_args(argv)

    geojson, hs_dir, rid = args.geojson, args.hillshade_dir, args.id
    if args.resort:
        cfg = resort_config.load_resort(args.resort)
        rid = rid or cfg["id"]
        geojson = geojson or str(resort_config.repo_path(cfg["pistes"]["out"]))
        if not hs_dir and cfg.get("hillshade"):
            hs_dir = str(resort_config.repo_path(cfg["hillshade"]["out_dir"]))
    if not geojson:
        ap.error("give --resort or --geojson")
    rid = rid or Path(geojson).stem.removesuffix("_pistes")

    areas, lifts = load_overlay(geojson)
    hillshade = None
    if hs_dir and not args.no_hillshade:
        hillshade = hillshade_tiles(hs_dir) or None
        if hillshade is None:
            print(f"warning: no tiles in {hs_dir}", file=sys.stderr)

    camera = args.camera_bounds
    if camera is None:
        dart = REPO / "lib" / "resorts.dart"
        view = resort_qa.registry_view(dart.read_text(encoding="utf-8"), rid) if dart.exists() else None
        camera = view["camera_bounds"] if view else None
    frame = args.bounds or expand(union(data_extent(areas, lifts), camera) if camera
                                  else data_extent(areas, lifts), args.margin_m)

    qa_path = args.qa or str(REPO / "build" / "qa" / f"{rid}.json")
    qa_items = load_qa(qa_path)

    underlay, ustats = None, None
    if args.underlay == "blank":
        underlay, ustats = blank_tile_fetcher(REPO / "build" / "preview" / "cache" / "gsi-blank",
                                              "yukiai-preview-tool/1.0")

    out_dir = Path(args.out_dir)
    out_dir.mkdir(parents=True, exist_ok=True)
    for zoom in args.zoom or [13, 14, 15]:
        title = (f"{rid} z{zoom} · scale {args.scale:g} · "
                 f"hillshade {'off' if not hillshade else f'{args.hillshade_opacity:g}'} · "
                 f"underlay {args.underlay} · frame {', '.join(f'{v:.4f}' for v in frame)}"
                 + (" · dashed = cameraBounds" if camera else "")
                 + (f" · QA {Path(qa_path).name}" if qa_items else ""))
        img, stats = render(zoom, frame, areas, lifts, scale=args.scale, ss=args.supersample,
                            hillshade=hillshade, hillshade_opacity=args.hillshade_opacity,
                            underlay=underlay, camera_bounds=camera, qa_items=qa_items, title=title)
        path = out_dir / f"{rid}-z{zoom}.png"
        img.save(path, optimize=True)
        print(f"{path.relative_to(REPO) if path.is_relative_to(REPO) else path}: "
              f"{img.width}x{img.height}, {path.stat().st_size / 1024:.0f} KB, "
              + ", ".join(f"{k} {v}" for k, v in stats.items()))
    if ustats:
        print(f"GSI blank tiles: {ustats}")


if __name__ == "__main__":
    main()
