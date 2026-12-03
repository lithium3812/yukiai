#!/usr/bin/env python3
"""Download GSI hillshade tiles for a resort bbox and bundle them as WebP.

Usage:
    python3 tool/fetch_terrain_tiles.py

Downloads Geospatial Information Authority of Japan (GSI) hillshade
tiles (https://cyberjapandata.gsi.go.jp/xyz/hillshademap/{z}/{x}/{y}.png)
for the Madarao area, converts them to grayscale WebP (the source tiles
are opaque grayscale PNGs, so this is lossless in content and ~10x
smaller), and writes them as flat files (Flutter asset directories are
not recursive) under:

    assets/terrain/madarao_hillshade/{z}-{x}-{y}.webp

The bundled coverage (zoom -> x/y ranges) must stay in sync with
lib/terrain_tiles.dart (kBundledHillshadeRanges).
"""
import io
import math
import sys
import urllib.request
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

from PIL import Image

# Madarao Mountain Resort incl. the Tangram side.
LAT_NORTH, LAT_SOUTH = 36.92, 36.80
LON_WEST, LON_EAST = 138.21, 138.36
ZOOMS = (13, 14, 15)

OUT_DIR = Path(__file__).resolve().parent.parent / "assets" / "terrain" / "madarao_hillshade"
URL = "https://cyberjapandata.gsi.go.jp/xyz/hillshademap/{z}/{x}/{y}.png"


def tile_x(lon: float, z: int) -> int:
    return int((lon + 180.0) / 360.0 * 2**z)


def tile_y(lat: float, z: int) -> int:
    r = math.radians(lat)
    return int((1 - math.log(math.tan(r) + 1 / math.cos(r)) / math.pi) / 2 * 2**z)


def fetch_one(args):
    z, x, y = args
    url = URL.format(z=z, x=x, y=y)
    req = urllib.request.Request(url, headers={"User-Agent": "ski-meetup-terrain-fetch"})
    with urllib.request.urlopen(req, timeout=30) as resp:
        data = resp.read()
    img = Image.open(io.BytesIO(data)).convert("L")
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    out = OUT_DIR / f"{z}-{x}-{y}.webp"
    img.save(out, "WEBP", quality=75)
    return out


def main() -> int:
    jobs = []
    for z in ZOOMS:
        x0, x1 = tile_x(LON_WEST, z), tile_x(LON_EAST, z)
        y0, y1 = tile_y(LAT_NORTH, z), tile_y(LAT_SOUTH, z)
        print(f"z{z}: x {x0}..{x1}, y {y0}..{y1} ({(x1-x0+1)*(y1-y0+1)} tiles)")
        for x in range(x0, x1 + 1):
            for y in range(y0, y1 + 1):
                jobs.append((z, x, y))
    failures = []
    with ThreadPoolExecutor(max_workers=8) as pool:
        for job, result in zip(jobs, pool.map(lambda j: _safe(j), jobs)):
            if result is not None:
                failures.append((job, result))
    total = sum(p.stat().st_size for p in OUT_DIR.rglob("*.webp"))
    print(f"downloaded {len(jobs) - len(failures)}/{len(jobs)} tiles, "
          f"total {total / 1e6:.2f} MB under {OUT_DIR}")
    for job, err in failures:
        print(f"FAILED {job}: {err}", file=sys.stderr)
    return 1 if failures else 0


def _safe(job):
    try:
        fetch_one(job)
        return None
    except Exception as e:  # noqa: BLE001 - report and continue
        return e


if __name__ == "__main__":
    raise SystemExit(main())
