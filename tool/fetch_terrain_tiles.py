#!/usr/bin/env python3
"""Download GSI hillshade tiles for a resort and bundle them as WebP.

Usage (from the repo root, inside the tool venv; see tool/requirements.txt):
    python tool/fetch_terrain_tiles.py --resort madarao
    python tool/fetch_terrain_tiles.py --resort madarao --out-dir DIR

Downloads Geospatial Information Authority of Japan (GSI) hillshade
tiles (https://cyberjapandata.gsi.go.jp/xyz/hillshademap/{z}/{x}/{y}.png)
covering the resort's hillshade.bbox at hillshade.zooms (both from
tool/resorts.json), converts them to grayscale WebP (the source tiles
are opaque grayscale PNGs, so this is lossless in content and ~10x
smaller), and writes them as flat files (Flutter asset directories are
not recursive) under hillshade.out_dir, e.g.:

    assets/terrain/madarao_hillshade/{z}-{x}-{y}.webp

Existing files are overwritten; stale files outside the new range are
not removed. Re-encoded WebP bytes can differ between libwebp versions,
while the decoded pixels stay the same.

The bundled coverage (zoom -> x/y ranges) must match the resort's
HillshadePack ranges in lib/resorts.dart; test/resort_config_test.dart
recomputes them from resorts.json and fails on drift.

Dependencies: Pillow (tool/requirements.txt). Runs on any OS.
"""
import argparse
import io
import math
import sys
import urllib.request
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

from PIL import Image

import resort_config

URL = "https://cyberjapandata.gsi.go.jp/xyz/hillshademap/{z}/{x}/{y}.png"


def tile_x(lon: float, z: int) -> int:
    return int((lon + 180.0) / 360.0 * 2**z)


def tile_y(lat: float, z: int) -> int:
    r = math.radians(lat)
    return int((1 - math.log(math.tan(r) + 1 / math.cos(r)) / math.pi) / 2 * 2**z)


def tile_ranges(bbox, zooms):
    """[(z, x0, x1, y0, y1)] covering bbox (inclusive, north = smaller y)."""
    return [
        (z, tile_x(bbox.west, z), tile_x(bbox.east, z),
         tile_y(bbox.north, z), tile_y(bbox.south, z))
        for z in zooms
    ]


def fetch_one(job, out_dir):
    z, x, y = job
    url = URL.format(z=z, x=x, y=y)
    req = urllib.request.Request(url, headers={"User-Agent": "yukiai-terrain-fetch"})
    with urllib.request.urlopen(req, timeout=30) as resp:
        data = resp.read()
    img = Image.open(io.BytesIO(data)).convert("L")
    out_dir.mkdir(parents=True, exist_ok=True)
    out = out_dir / f"{z}-{x}-{y}.webp"
    img.save(out, "WEBP", quality=75)
    return out


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--resort", required=True, metavar="ID",
                    help="resort id in tool/resorts.json")
    ap.add_argument("--out-dir", help="output directory (default: the resort's hillshade.out_dir)")
    args = ap.parse_args()

    resort = resort_config.load_resort(args.resort)
    hs = resort.get("hillshade")
    if not hs:
        print(f"{resort['id']} has no hillshade pack in tool/resorts.json", file=sys.stderr)
        return 1
    bbox = resort_config.Bbox(hs["bbox"])
    out_dir = Path(args.out_dir) if args.out_dir else resort_config.repo_path(hs["out_dir"])

    jobs = []
    for z, x0, x1, y0, y1 in tile_ranges(bbox, hs["zooms"]):
        print(f"z{z}: x {x0}..{x1}, y {y0}..{y1} ({(x1-x0+1)*(y1-y0+1)} tiles)")
        for x in range(x0, x1 + 1):
            for y in range(y0, y1 + 1):
                jobs.append((z, x, y))
    failures = []
    with ThreadPoolExecutor(max_workers=8) as pool:
        for job, result in zip(jobs, pool.map(lambda j: _safe(j, out_dir), jobs)):
            if result is not None:
                failures.append((job, result))
    total = sum(p.stat().st_size for p in out_dir.rglob("*.webp"))
    print(f"downloaded {len(jobs) - len(failures)}/{len(jobs)} tiles, "
          f"total {total / 1e6:.2f} MB under {out_dir}")
    for job, err in failures:
        print(f"FAILED {job}: {err}", file=sys.stderr)
    return 1 if failures else 0


def _safe(job, out_dir):
    try:
        fetch_one(job, out_dir)
        return None
    except Exception as e:  # noqa: BLE001 - report and continue
        return e


if __name__ == "__main__":
    raise SystemExit(main())
