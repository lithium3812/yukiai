"""Area assignment, connectivity, selection and the proposer."""
import unittest

from helpers import BUNADAIRA, GIANT, HASUIKE, NISHITATEYAMA, Shiga, rs


class AreaAssignmentTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.s = Shiga()

    def test_parses_the_four_areas(self):
        self.assertEqual({a["key"] for a in self.s.areas},
                         {GIANT, HASUIKE, BUNADAIRA, NISHITATEYAMA})

    def test_midpoint_assignment(self):
        self.assertEqual(self.s.feat("way/456207422")["area"], GIANT)          # 七曲り
        self.assertEqual(self.s.feat("way/456207439")["area"], NISHITATEYAMA)  # 西館山中級上部
        self.assertEqual(self.s.feat("way/92190491")["area"], BUNADAIRA)       # ブナ平ゴンドラ
        self.assertEqual(self.s.feat("way/917853912")["area"], GIANT)          # リゾートゴンドラ

    def test_spanning_feature_has_one_area_and_lists_both(self):
        f = self.s.feat("way/538112890")  # connection Giant <-> 蓮池
        self.assertEqual(f["area"], GIANT)
        self.assertEqual(set(f["near_areas"]), {GIANT, HASUIKE})
        keys = [g["key"] for g in self.s.feats]
        self.assertEqual(len(keys), len(set(keys)))

    def test_feature_outside_every_area_is_an_orphan(self):
        self.assertIsNone(self.s.feat("way/538112900")["area"])   # 前山サマーリフト
        self.assertIsNone(self.s.feat("way/1347039229")["area"])

    def test_short_area_name(self):
        self.assertEqual(rs.short_area_name("志賀高原 ジャイアントスキー場"), "ジャイアント")
        self.assertEqual(rs.short_area_name("奥志賀高原スキー場"), "奥志賀高原")


class DegenerateLiftTest(unittest.TestCase):
    def test_closed_ring_and_single_point(self):
        self.assertTrue(rs.is_degenerate([(1, 1), (2, 2), (1, 1)]))
        self.assertTrue(rs.is_degenerate([(1, 1), (1, 1)]))
        self.assertFalse(rs.is_degenerate([(1, 1), (2, 2)]))

    def test_yes_ring_is_not_a_lift_under_the_default_policy(self):
        s = Shiga()
        self.assertNotIn(1164600270, [l["id"] for l in s.lifts + s.degenerate])

    def test_yes_ring_is_degenerate_when_its_type_is_included(self):
        policy = rs_policy_with("yes")
        s = Shiga(policy)
        self.assertEqual([l["id"] for l in s.degenerate], [1164600270])


def rs_policy_with(extra_type):
    from helpers import default_policy
    p = default_policy()
    return {**p, "lift_types": p["lift_types"] + [extra_type]}


class ConnectivityTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.s = Shiga()

    def comp_of(self, feats, key):
        for c in rs.components(feats):
            if any(feats[i]["key"] == key for i in c):
                return {feats[i]["key"] for i in c}
        raise AssertionError(key)

    def test_connection_ways_join_giant_and_hasuike(self):
        comp = self.comp_of(self.s.feats, "way/309503826")  # ジャイアントペア
        self.assertIn("way/309503827", comp)                # 蓮池トリプル

    def test_without_connection_ways_giant_and_hasuike_split(self):
        feats = [f for f in self.s.feats if not f["src"].get("connection")]
        comp = self.comp_of(feats, "way/309503826")
        self.assertNotIn("way/309503827", comp)

    def test_giant_bunadaira_gap_is_129_m(self):
        feats = self.s.feats
        comps = rs.components(feats)
        gaps = rs.gap_tree(feats, comps)
        d, _, _, (gd, i, pa, j, pb) = gaps[0]
        self.assertAlmostEqual(d, 129, delta=1)
        self.assertEqual({feats[i]["key"], feats[j]["key"]}, {"way/456207422", "way/456207439"})
        lat = self.s.W(pa).y
        self.assertAlmostEqual(lat, 36.7207, delta=0.001)

    def test_lift_touches_only_at_its_ends(self):
        from shapely.geometry import LineString
        lift = {"key": "way/1", "kind": "lift", "geom": LineString([(0, 0), (1000, 0)])}
        lift["touch"] = rs.MultiPoint([(0, 0), (1000, 0)])
        mid_piste = {"key": "way/2", "kind": "piste", "geom": LineString([(500, -50), (500, 50)])}
        mid_piste["touch"] = mid_piste["geom"]
        end_piste = {"key": "way/3", "kind": "piste", "geom": LineString([(1030, -50), (1030, 50)])}
        end_piste["touch"] = end_piste["geom"]
        self.assertEqual(len(rs.components([lift, mid_piste])), 2)
        self.assertEqual(len(rs.components([lift, end_piste])), 1)


class SelectionTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.s = Shiga()
        cls.sel = rs.select_by_areas(cls.s.feats, cls.s.areas, [GIANT, HASUIKE])

    def keys(self, fs):
        return {f["key"] for f in fs}

    def test_members_only(self):
        sel = self.keys(self.sel["selected"])
        self.assertIn("way/309503826", sel)
        self.assertIn("way/538112892", sel)       # connection, assigned to 蓮池
        self.assertNotIn("way/92190491", sel)     # ブナ平ゴンドラ (non-member)
        self.assertNotIn("way/456207439", sel)

    def test_connected_orphans_included_unconnected_excluded(self):
        self.assertIn("way/1347039229", self.keys(self.sel["orphans_in"]))
        self.assertIn("way/538112900", self.keys(self.sel["orphans_out"]))   # 前山サマーリフト
        self.assertIn("way/917853913", self.keys(self.sel["orphans_out"]))

    def test_no_duplicates_and_input_order(self):
        keys = [f["key"] for f in self.sel["selected"]]
        self.assertEqual(len(keys), len(set(keys)))
        order = [f["key"] for f in self.s.feats if f["key"] in set(keys)]
        self.assertEqual(keys, order)

    def test_missing_area_reported(self):
        sel = rs.select_by_areas(self.s.feats, self.s.areas, [GIANT, "way/1"])
        self.assertEqual(sel["missing_areas"], ["way/1"])

    def test_leakage(self):
        sel = rs.select_by_areas(self.s.feats, self.s.areas, [GIANT, NISHITATEYAMA])
        # 蓮池 lies south of Giant, outside the Giant+西館山 hull, so no leak
        # from it; the ブナ平 features between the two members do leak.
        leaked_areas = {f["area"] for f in sel["leaked"]}
        self.assertIn(BUNADAIRA, leaked_areas)


class ProposerTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.s = Shiga()

    def test_seed_lookup(self):
        areas = rs.parse_areas(self.s.payload)
        self.assertEqual(rs.find_seed(areas, "937398573"), GIANT)
        self.assertEqual(rs.find_seed(areas, "ジャイアント"), GIANT)
        with self.assertRaises(ValueError):
            rs.find_seed(areas, "志賀高原")   # ambiguous
        with self.assertRaises(ValueError):
            rs.find_seed(areas, "Hakuba")

    def test_giant_joins_bunadaira_across_the_129_m_gap(self):
        res = rs.propose(self.s.feats, self.s.areas, GIANT)
        self.assertEqual(res["members"], sorted([GIANT, HASUIKE, BUNADAIRA, NISHITATEYAMA],
                                                key=rs._key_sort))
        self.assertEqual(len(res["joined"]), 2)
        self.assertAlmostEqual(res["joined"][1][1], 129, delta=1)

    def test_join_gap_below_the_gap_keeps_networks_apart(self):
        res = rs.propose(self.s.feats, self.s.areas, GIANT, join_gap=100)
        self.assertEqual(res["members"], sorted([GIANT, HASUIKE], key=rs._key_sort))
        self.assertEqual(len(res["nearby"]), 1)
        self.assertAlmostEqual(res["nearby"][0]["distance"], 129, delta=1)

    def test_orphan_fragments_never_join(self):
        res = rs.propose(self.s.feats, self.s.areas, GIANT, join_gap=5000)
        joined = {c for c, _, _, _ in res["joined"]}
        for c in res["fragments"]:
            self.assertNotIn(c, joined)

    def test_view_arithmetic(self):
        # Plan §2 option B: area extent -> cameraBounds with a 500 m margin.
        v = rs.propose_view((36.712, 138.483, 36.781, 138.535))
        self.assertEqual(v["camera_bounds"], (36.708, 138.477, 36.785, 138.541))
        self.assertEqual(v["initial_zoom"], 13.5)
        self.assertTrue(v["fits_z13"])
        s, w, n, e = v["pack_bbox"]
        self.assertTrue(s <= 36.66 and w <= 138.42 and n >= 36.83 and e >= 138.60)
        # ~2 x 2 km fits the z14 viewport (3.0 km wide). Madarao's pistes
        # are 3.1 km wide, so the rule says 13.5 there; its curated 14 is
        # a device-checked override, not something the proposer derives.
        small = rs.propose_view((36.84, 138.26, 36.858, 138.282))
        self.assertEqual(small["initial_zoom"], 14.0)
        huge = rs.propose_view((36.0, 138.0, 36.2, 138.2))
        self.assertFalse(huge["fits_z13"])


if __name__ == "__main__":
    unittest.main()
