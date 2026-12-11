"""Per-resort generator config, read from tool/resorts.json (stdlib only).

Shared by tool/fetch_pistes.py and tool/fetch_terrain_tiles.py. Each
entry in resorts.json describes one registry resort:

    id         stable slug, same as Resort.id in lib/resorts.dart
    select     which OSM features belong to the resort; currently only
               {"bbox": {south, west, north, east}} (degrees, WGS84)
    pistes     {"out": repo-relative GeoJSON path}
    hillshade  {"bbox": {...}, "zooms": [...], "out_dir": repo-relative
               directory}, or absent/null for no pack

lib/resorts.dart must agree with it (test/resort_config_test.dart).
"""
import json
import math
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
CONFIG_PATH = REPO_ROOT / "tool" / "resorts.json"


class Bbox:
    def __init__(self, d):
        self.south = float(d["south"])
        self.west = float(d["west"])
        self.north = float(d["north"])
        self.east = float(d["east"])
        if not (self.south < self.north and self.west < self.east):
            raise ValueError(f"bad bbox {d}")

    @property
    def center_lon(self):
        return (self.west + self.east) / 2

    def overpass(self):
        """Overpass bbox filter string: south,west,north,east."""
        return f"{self.south},{self.west},{self.north},{self.east}"


def load_all(path=CONFIG_PATH):
    return json.loads(Path(path).read_text(encoding="utf-8"))["resorts"]


def load_resort(resort_id, path=CONFIG_PATH):
    """Returns the resorts.json entry for resort_id or raises SystemExit."""
    resorts = load_all(path)
    for r in resorts:
        if r["id"] == resort_id:
            return r
    known = ", ".join(r["id"] for r in resorts)
    raise SystemExit(f"unknown resort {resort_id!r} (known: {known})")


def select_bbox(resort):
    select = resort["select"]
    if "bbox" not in select:
        raise SystemExit(f"{resort['id']}: only select.bbox is supported")
    return Bbox(select["bbox"])


def utm_zone(lon):
    """UTM zone number for a longitude (no Norway/Svalbard exceptions)."""
    return int(math.floor((lon + 180.0) / 6.0)) + 1


def utm_epsg_north(lon):
    """EPSG code of the WGS84 / UTM north zone containing lon (326xx)."""
    return 32600 + utm_zone(lon)


def repo_path(rel):
    return REPO_ROOT / rel
