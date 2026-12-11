"""Config parsing, UTM zones, the Overpass query and Madarao regeneration."""
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

from helpers import REPO, TOOL, fp, rc


class UtmZoneTest(unittest.TestCase):
    def test_zones(self):
        self.assertEqual(rc.utm_zone(138.28), 54)     # Madarao
        self.assertEqual(rc.utm_zone(138.51), 54)     # Shiga
        self.assertEqual(rc.utm_zone(137.85), 53)     # Hakuba
        self.assertEqual(rc.utm_zone(138.0), 54)      # zone edge belongs east
        self.assertEqual(rc.utm_epsg_north(138.28), 32654)


class ConfigTest(unittest.TestCase):
    def resort(self, select):
        return {"id": "t", "select": select}

    BOX = {"south": 36.7, "west": 138.47, "north": 36.8, "east": 138.55}

    def test_bbox_mode(self):
        r = self.resort({"bbox": self.BOX})
        self.assertIsNone(rc.select_areas(r))
        self.assertAlmostEqual(rc.select_bbox(r).center_lon, 138.51)

    def test_areas_mode_normalises_ids(self):
        r = self.resort({"bbox": self.BOX, "areas": [937398573, "relation/5", "way/7"]})
        self.assertEqual(rc.select_areas(r), ["way/937398573", "relation/5", "way/7"])

    def test_bad_select(self):
        for select in ({"areas": [1]},                          # no fetch window
                       {"bbox": self.BOX, "areas": []},
                       {"bbox": self.BOX, "areas": ["node/1"]},
                       {"bbox": self.BOX, "areas": [1, 1]},
                       {"bbox": self.BOX, "area": [1]}):        # typo
            with self.assertRaises(SystemExit, msg=str(select)):
                r = self.resort(select)
                rc.select_bbox(r)
                rc.select_areas(r)

    def test_repo_config_is_valid(self):
        for r in rc.load_all():
            rc.select_bbox(r)
            rc.select_areas(r)
            rc.policy(r)


class QueryTest(unittest.TestCase):
    def test_query_is_broad(self):
        q = fp.overpass_query(rc.Bbox(ConfigTest.BOX))
        self.assertTrue(fp.is_broad_query(q))
        self.assertIn('wr["landuse"="winter_sports"]', q)
        self.assertFalse(fp.is_broad_query(None))
        self.assertFalse(fp.is_broad_query('way["aerialway"~"^(chair_lift)$"](1,2,3,4);'))

    def test_policy_still_filters_a_broad_raw(self):
        from helpers import load_payload, default_policy
        pistes, lifts, _ = fp.parse_overpass(load_payload(), default_policy())
        self.assertNotIn("drag_lift", {l["aerialway"] for l in lifts})
        self.assertTrue(all(isinstance(p["id"], int) for p in pistes))


class MadaraoRegenerationTest(unittest.TestCase):
    """Bbox mode from the committed raw cache must reproduce the bundled
    asset byte for byte (plan G1/G4 DoD, QA O4)."""

    def test_byte_identical(self):
        with tempfile.TemporaryDirectory() as tmp:
            out = Path(tmp) / "madarao.geojson"
            proc = subprocess.run(
                [sys.executable, str(TOOL / "fetch_pistes.py"), "--resort", "madarao",
                 "--from-raw", str(TOOL / "raw"), "--out", str(out),
                 "--qa-dir", str(Path(tmp) / "qa")],
                cwd=REPO, capture_output=True, text=True)
            self.assertEqual(proc.returncode, 0, proc.stderr)
            self.assertEqual(out.read_bytes(),
                             (REPO / "assets" / "madarao_pistes.geojson").read_bytes())
            report = json.loads((Path(tmp) / "qa" / "madarao.json").read_text(encoding="utf-8"))
            checks = {c["id"]: c["status"] for c in report["checks"]}
            self.assertEqual(checks["O4"], "PASS")
            self.assertEqual(checks["L3"], "PASS")
            self.assertNotEqual(report["status"], "FAIL")


class ShigaKogenRegenerationTest(unittest.TestCase):
    """Areas mode from the committed raw cache (plan G6, M7) must reproduce
    the bundled asset byte for byte, with the M5 label overrides applied."""

    def test_byte_identical(self):
        with tempfile.TemporaryDirectory() as tmp:
            out = Path(tmp) / "shiga_kogen.geojson"
            proc = subprocess.run(
                [sys.executable, str(TOOL / "fetch_pistes.py"), "--resort", "shiga_kogen",
                 "--from-raw", str(TOOL / "raw"), "--out", str(out),
                 "--qa-dir", str(Path(tmp) / "qa")],
                cwd=REPO, capture_output=True, text=True)
            self.assertEqual(proc.returncode, 0, proc.stderr)
            self.assertEqual(out.read_bytes(),
                             (REPO / "assets" / "shiga_kogen_pistes.geojson").read_bytes())
            report = json.loads((Path(tmp) / "qa" / "shiga_kogen.json").read_text(encoding="utf-8"))
            checks = {c["id"]: c["status"] for c in report["checks"]}
            self.assertEqual(checks["O4"], "PASS")
            self.assertNotEqual(report["status"], "FAIL")
            stale = [i for i in report["items"] if i["check"] == "L7" and "matches no" in i["message"]]
            self.assertEqual(stale, [])


if __name__ == "__main__":
    unittest.main()
