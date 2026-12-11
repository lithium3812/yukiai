"""Shared setup for tool/tests (stdlib unittest; needs the tool venv).

Run from the repo root:
    ~/.venvs/yukiai-tool/bin/python -m unittest discover -s tool/tests

Fixtures in fixtures/ are cut from the Shiga Kogen evidence
(.cc-runs/shiga-evidence/overpass-wide-raw.json, OSM base
2026-12-11T08:41Z): the 志賀高原 ジャイアント / 蓮池 / 発哺ブナ平 / 西館山
areas with every piste and lift within ~600 m of the Giant <-> ブナ平
valley floor, plus three far-away lifts used by the checks (the
aerialway=yes ring 1164600270, the flat 一の瀬ダイヤモンドペア 917853913
and the isolated 前山サマーリフト 538112900). shiga_giant.dem.json holds
the GSI DEM samples for its lift endpoints.
"""
import json
import sys
from pathlib import Path

TOOL = Path(__file__).resolve().parent.parent
REPO = TOOL.parent
FIXTURES = Path(__file__).resolve().parent / "fixtures"
if str(TOOL) not in sys.path:
    sys.path.insert(0, str(TOOL))

import fetch_pistes as fp  # noqa: E402
import resort_config as rc  # noqa: E402
import resort_select as rs  # noqa: E402

GIANT = "way/937398573"
HASUIKE = "way/937398571"
BUNADAIRA = "way/937398574"
NISHITATEYAMA = "way/937384811"


def load_payload():
    return json.loads((FIXTURES / "shiga_giant.overpass.json").read_text(encoding="utf-8"))


def default_policy():
    return rc.policy({"id": "test"})


class Shiga:
    """Parsed fixture: pistes, lifts (degenerate removed), areas, feats."""

    def __init__(self, policy=None):
        self.payload = load_payload()
        self.policy = policy or default_policy()
        self.to_utm, self.to_wgs = fp.utm_transformers(138.5)
        self.T = lambda g: fp.transform(self.to_utm, g)
        self.W = lambda g: fp.transform(self.to_wgs, g)
        self.pistes, lifts, self.stations = fp.parse_overpass(self.payload, self.policy)
        self.degenerate = [l for l in lifts if rs.is_degenerate(l["coords"])]
        self.lifts = [l for l in lifts if not rs.is_degenerate(l["coords"])]
        self.areas = rs.utm_areas(rs.parse_areas(self.payload), self.T)
        self.feats = rs.assign_areas(rs.build_features(self.pistes, self.lifts, self.T), self.areas)

    def feat(self, key):
        return next(f for f in self.feats if f["key"] == key)

    def samples(self):
        doc = json.loads((FIXTURES / "shiga_giant.dem.json").read_text(encoding="utf-8"))
        return doc["samples"]
