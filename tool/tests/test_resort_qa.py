"""QA checks on the Shiga fixture (flat lift, gaps, orphans, labels, ...)."""
import contextlib
import io
import json
import unittest

from helpers import GIANT, HASUIKE, REPO, Shiga, fp, rc, rs

import resort_qa as qa


def make_input(s, members=None, **over):
    """QaInput for the fixture, generated through the real pipeline."""
    feats = s.feats
    selection = None
    if members:
        selection = rs.select_by_areas(s.feats, s.areas, members)
        feats = selection["selected"]
    pistes = [f["src"] for f in feats if f["kind"] == "piste"]
    lifts = [f["src"] for f in feats if f["kind"] == "lift"]
    with contextlib.redirect_stdout(io.StringIO()):
        text, features, oriented, _ = fp.generate(pistes, lifts, s.stations, s.samples(),
                                                  s.policy, s.to_utm, s.to_wgs)
    lift_feats = rs.assign_areas(rs.build_features([], oriented, s.T), s.areas)
    args = dict(
        resort_id="fixture", mode="areas" if members else "bbox", source="fixture",
        osm_base=None, broad_query=True, to_wgs=s.W, to_utm=s.T,
        pistes=[f for f in feats if f["kind"] == "piste"], lifts=lift_feats,
        degenerate=s.degenerate, dropped=None, selection=selection,
        areas={a["key"]: rs.short_area_name(a["name"]) for a in s.areas},
        member_areas=members, text=text, features=features, previous=None,
        deterministic=True, hillshade=None, hillshade_dir=None, registry=None)
    args.update(over)
    return qa.QaInput(**args)


def items(report, check, level=None):
    return [i for i in report["items"] if i["check"] == check
            and (level is None or i["level"] == level)]


def status(report, check):
    return next(c["status"] for c in report["checks"] if c["id"] == check)


class FixtureQaTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.s = Shiga()
        cls.bbox_report = qa.run(make_input(cls.s))
        cls.area_report = qa.run(make_input(cls.s, [GIANT, HASUIKE]))

    def test_flat_lift_falls_back_to_osm_order_and_warns(self):
        warn = items(self.bbox_report, "L3", "WARN")
        flat = [i for i in warn if i["osm"] == "way/917853913"]   # 一の瀬ダイヤモンドペア
        self.assertEqual(len(flat), 1)
        self.assertIn("+6 m", flat[0]["message"])

    def test_short_lift_warns(self):
        osm = {i["osm"] for i in items(self.bbox_report, "L2", "WARN")}
        self.assertIn("way/917853913", osm)   # 91 m

    def test_gap_is_a_warn_with_coordinates(self):
        warn = items(self.bbox_report, "P3", "WARN")
        gap = [i for i in warn if "129 m" in i["message"]]
        self.assertEqual(len(gap), 1)
        self.assertEqual(len(gap[0]["coords"]), 2)
        self.assertEqual(gap[0]["owner"], "muse")

    def test_far_gap_fails_for_the_user(self):
        # In bbox mode the isolated 前山サマーリフト is kept, 2.7 km away.
        fail = items(self.bbox_report, "P3", "FAIL")
        self.assertTrue(fail)
        self.assertTrue(all(i["owner"] == "user" for i in fail))
        self.assertEqual(self.bbox_report["status"], "FAIL")

    def test_area_mode_drops_isolated_orphans(self):
        self.assertEqual(status(self.area_report, "P3"), "PASS")
        self.assertEqual(status(self.area_report, "P5"), "INFO")
        out = {i["osm"] for i in items(self.area_report, "P5") if "excluded" in i["message"]}
        self.assertIn("way/538112900", out)

    def test_bbox_mode_skips_area_checks(self):
        self.assertEqual(status(self.bbox_report, "P4"), "SKIP")
        self.assertEqual(status(self.bbox_report, "P5"), "SKIP")

    def test_l1_lists_degenerate_lifts_as_fail(self):
        ring = {"id": 1164600270, "name": None, "aerialway": "yes",
                "coords": [(138.5, 36.7), (138.501, 36.7), (138.5, 36.7)]}
        r = qa.run(make_input(self.s, degenerate=[ring]))
        self.assertEqual(status(r, "L1"), "FAIL")
        self.assertEqual(items(r, "L1")[0]["osm"], "way/1164600270")

    def test_l6_skips_without_the_broad_query(self):
        self.assertEqual(status(self.bbox_report, "L6"), "SKIP")

    def test_l6_lists_dropped_lifts(self):
        dropped = fp.dropped_lifts(self.s.payload, self.s.policy)
        self.assertEqual(sorted(l["aerialway"] for l in dropped), ["drag_lift", "yes"])
        feats = rs.build_features([], dropped, self.s.T)
        r = qa.run(make_input(self.s, dropped=feats))
        self.assertEqual(status(r, "L6"), "INFO")
        self.assertEqual(len(items(r, "L6")), 2)

    def test_o4_and_o5(self):
        q = make_input(self.s, deterministic=False)
        self.assertEqual(status(qa.run(q), "O4"), "FAIL")
        same = make_input(self.s)
        same.previous = same.text
        self.assertEqual(qa.check_o5(same)[1], "byte-identical")
        # Drop one lift from the "previous" asset: the regeneration adds it.
        prev = json.loads(same.text)
        prev["features"] = [f for f in prev["features"]
                            if f["properties"].get("name") != "ジャイアントペア"]
        same.previous = json.dumps(prev, ensure_ascii=False)
        found, _ = qa.check_o5(same)
        self.assertTrue(any("lift added: ジャイアントペア" in i["message"] for i in found))

    def test_markdown_has_table_and_exceptions(self):
        md = qa.to_markdown(self.bbox_report)
        self.assertIn("| P3 |", md)
        self.assertIn("## Exceptions", md)
        self.assertIn("[user]", md)
        self.assertIn("[muse]", md)


class LabelTest(unittest.TestCase):
    def test_generic_names(self):
        for n in ("第1ペア", "第４ペア", "第2ゴンドラリフト", "第2高速リフト", "A線"):
            self.assertTrue(qa.generic_name(n), n)
        for n in ("焼額山第1ゴンドラリフト", "一の瀬クワッド", "ジャイアントペア", "No.3"):
            self.assertFalse(qa.generic_name(n), n)


class LabelOverrideTest(unittest.TestCase):
    """Plan M5: lift_labels in tool/resorts.json replace OSM lift names."""

    def test_config_validation(self):
        ok = rc.lift_labels({"id": "t", "lift_labels": {"_comment": "x", "917853913": "一の瀬A"}})
        self.assertEqual(ok, {917853913: "一の瀬A"})
        self.assertEqual(rc.lift_labels({"id": "t"}), {})
        for bad in ({"way/1": "x"}, {"1": ""}, {"1": " x"}, {"1": "第４ペア"}, {"1": 3}):
            with self.assertRaises(SystemExit, msg=bad):
                rc.lift_labels({"id": "t", "lift_labels": bad})

    def test_shiga_kogen_overrides_are_valid(self):
        labels = rc.lift_labels(rc.load_resort("shiga_kogen"))
        self.assertEqual(len(labels), 8)
        for label in labels.values():
            self.assertFalse(qa.generic_name(label), label)

    def test_applied_and_stale_overrides_reach_asset_and_qa(self):
        s = Shiga()
        lifts = [dict(l) for l in s.lifts]
        applied = fp.apply_lift_labels(lifts, {917853913: "一の瀬ダイヤモンドA", 1: "nowhere"})
        self.assertEqual(applied, [{"id": 917853913, "osm_name": "一の瀬ダイヤモンドペア",
                                    "label": "一の瀬ダイヤモンドA"}])
        s.lifts = lifts
        s.feats = rs.assign_areas(rs.build_features(s.pistes, s.lifts, s.T), s.areas)
        report = qa.run(make_input(s, labels_applied=applied, labels_stale=[1]))
        names = {f["properties"]["name"] for f in json.loads(make_input(s).text)["features"]
                 if f["properties"]["kind"] == "lift"}
        self.assertIn("一の瀬ダイヤモンドA", names)
        self.assertNotIn("一の瀬ダイヤモンドペア", names)
        info = items(report, "L7", "INFO")
        self.assertEqual([i["osm"] for i in info], ["way/917853913"])
        self.assertIn("一の瀬ダイヤモンドペア -> 一の瀬ダイヤモンドA", info[0]["message"])
        stale = items(report, "L7", "WARN")
        self.assertEqual([i["osm"] for i in stale], ["way/1"])
        self.assertEqual(status(report, "L7"), "WARN")


class RegistryTest(unittest.TestCase):
    def test_reads_madarao_from_lib_resorts_dart(self):
        text = (REPO / "lib" / "resorts.dart").read_text(encoding="utf-8")
        view = qa.registry_view(text, "madarao")
        self.assertIsNotNone(view)
        s, w, n, e = view["camera_bounds"]
        self.assertTrue(s < n and w < e)
        self.assertTrue(s <= view["center"][0] <= n and w <= view["center"][1] <= e)
        self.assertIsNone(qa.registry_view(text, "no_such_resort"))


if __name__ == "__main__":
    unittest.main()
