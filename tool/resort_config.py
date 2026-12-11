"""Per-resort generator config, read from tool/resorts.json (stdlib only).

Shared by tool/fetch_pistes.py and tool/fetch_terrain_tiles.py. Each
entry in resorts.json describes one registry resort:

    id         stable slug, same as Resort.id in lib/resorts.dart
    select     which OSM features belong to the resort; currently only
               {"bbox": {south, west, north, east}} (degrees, WGS84)
    pistes     {"out": repo-relative GeoJSON path}, plus optional
               overrides of defaults.pistes
    lifts      optional overrides of defaults.lifts
    hillshade  {"bbox": {...}, "zooms": [...], "out_dir": repo-relative
               directory}, or absent/null for no pack

The top-level "defaults" holds the OSM inclusion policy shared by all
resorts (lift types, piste types, connection ribbons); see policy().

lib/resorts.dart must agree with it (test/resort_config_test.dart).
"""
import json
import math
import re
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


# OSM tag values end up inside an Overpass regex, so keep them plain.
_TAG_VALUE = re.compile(r"^[a-z][a-z0-9_-]*$")


def _tag_values(where, values, allow_empty=False):
    if not isinstance(values, list) or (not values and not allow_empty):
        raise SystemExit(f"{where}: expected a non-empty list of OSM tag values")
    for v in values:
        if not isinstance(v, str) or not _TAG_VALUE.match(v):
            raise SystemExit(f"{where}: bad OSM tag value {v!r}")
    return list(values)


def policy(resort, path=CONFIG_PATH):
    """OSM inclusion policy for a resort: the top-level "defaults" with the
    resort's own "lifts"/"pistes" keys laid over them (key by key).

    Returns {"lift_types": [...], "require_name": bool,
             "piste_types": [...], "connection_types": [...],
             "connection_width_m": float}.
    """
    defaults = json.loads(Path(path).read_text(encoding="utf-8")).get("defaults", {})
    lifts = {**defaults.get("lifts", {}), **resort.get("lifts", {})}
    pistes = {**defaults.get("pistes", {}), **resort.get("pistes", {})}
    rid = resort["id"]
    try:
        out = {
            "lift_types": _tag_values(f"{rid}: lifts.aerialway", lifts["aerialway"]),
            "require_name": bool(lifts["require_name"]),
            "piste_types": _tag_values(f"{rid}: pistes.types", pistes["types"]),
            "connection_types": _tag_values(f"{rid}: pistes.connection_types",
                                            pistes.get("connection_types", []),
                                            allow_empty=True),
            "connection_width_m": float(pistes.get("connection_width_m", 15)),
        }
    except KeyError as e:
        raise SystemExit(f"{rid}: policy key {e} missing (tool/resorts.json defaults)") from e
    overlap = set(out["piste_types"]) & set(out["connection_types"])
    if overlap:
        raise SystemExit(f"{rid}: piste types {sorted(overlap)} are both drawn and connections")
    if out["connection_width_m"] <= 0:
        raise SystemExit(f"{rid}: pistes.connection_width_m must be > 0")
    return out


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
