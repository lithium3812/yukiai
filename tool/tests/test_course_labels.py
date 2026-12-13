"""Course-name label points (fetch_pistes.course_labels, generate)."""
import contextlib
import io
import json
import unittest
from unittest import mock

from shapely.geometry import LineString, Point, Polygon

from helpers import REPO, Shiga, fp

TO_UTM, TO_WGS = fp.utm_transformers(138.5)
X0, Y0 = fp.transform(TO_UTM, Point(138.5, 36.75)).coords[0]


def wgs(points_m):
    """Metre offsets from (X0, Y0) to (lon, lat) tuples."""
    out = []
    for dx, dy in points_m:
        p = fp.transform(TO_WGS, Point(X0 + dx, Y0 + dy))
        out.append((p.x, p.y))
    return out


def line(name, length, difficulty="easy", dy=0.0, connection=False, way_id=1):
    return {"id": way_id, "name": name, "difficulty": None if connection else difficulty,
            "connection": connection, "coords": wgs([(0, dy), (length, dy)])}


def square(name, w, h, difficulty="expert", dy=0.0):
    ring = wgs([(0, dy), (w, dy), (w, dy + h), (0, dy + h), (0, dy)])
    ring[-1] = ring[0]  # closed exactly, as OSM areas are
    return {"id": 9, "name": name, "difficulty": difficulty, "connection": False,
            "coords": ring}


def labels(pistes):
    return fp.course_labels(pistes, TO_UTM, TO_WGS)


def utm(label):
    return fp.transform(TO_UTM, Point(label["lon"], label["lat"]))


class CourseLabelTest(unittest.TestCase):
    def test_one_label_per_name_from_the_longest_member(self):
        out, stats = labels([
            line("Giant", 300, "advanced", dy=0),
            line("Giant", 600, "intermediate", dy=100),
            line("Giant", 200, "advanced", dy=200),
        ])
        self.assertEqual(len(out), 1)
        g = out[0]
        self.assertEqual((g["name"], g["difficulty"], g["length_m"]),
                         ("Giant", "intermediate", 600))
        # Anchor: the middle of the 600 m centerline.
        self.assertAlmostEqual(utm(g).x - X0, 300, delta=1)
        self.assertAlmostEqual(utm(g).y - Y0, 100, delta=1)
        self.assertEqual(stats["variants"], {})

    def test_spelling_variants_share_one_label(self):
        out, stats = labels([line("SAWA 2", 450, dy=0), line("SAWA2", 500, dy=50),
                             line("ｓａｗａ２", 100, dy=100)])
        self.assertEqual([l["name"] for l in out], ["SAWA2"])
        self.assertEqual(stats["variants"], {"SAWA2": ["SAWA 2", "ｓａｗａ２"]})

    def test_unnamed_connection_and_short_courses_are_skipped(self):
        out, stats = labels([
            line(None, 900), line("   ", 900, dy=10),
            line("Link", 900, connection=True, dy=20),
            line("Stub", fp.MIN_COURSE_LABEL_M - 1, dy=30),
            line("Kept", fp.MIN_COURSE_LABEL_M + 1, dy=40),
        ])
        self.assertEqual([l["name"] for l in out], ["Kept"])
        self.assertEqual(stats["unnamed"], 2)
        self.assertEqual(stats["connection"], 1)
        self.assertEqual(stats["short"], [("Stub", 149)])

    def test_a_connection_does_not_label_a_same_named_piste_away(self):
        out, _ = labels([line("Path", 400, connection=True), line("Path", 200, dy=50)])
        self.assertEqual([(l["name"], l["length_m"]) for l in out], [("Path", 200)])

    def test_polygon_length_and_anchor(self):
        out, _ = labels([square("Bowl", 120, 480)])
        self.assertEqual(out[0]["length_m"], 480)  # long side of the rectangle
        self.assertTrue(Polygon([(0, 0), (120, 0), (120, 480), (0, 480)]).contains(
            Point(utm(out[0]).x - X0, utm(out[0]).y - Y0)))

    def test_degenerate_rotated_rectangle_does_not_crash(self):
        # minimum_rotated_rectangle can collapse to a LineString or Point
        # (no .exterior) for slivers; forced here, as real slivers rarely
        # reproduce it deterministically.
        def patched(rect):
            return mock.patch.object(Polygon, "minimum_rotated_rectangle",
                                     new_callable=mock.PropertyMock, return_value=rect)
        with patched(LineString([(0, 0), (0, 300)])):
            out, _ = labels([square("Sliver", 1, 300)])
        self.assertEqual([(l["name"], l["length_m"]) for l in out], [("Sliver", 300)])
        with patched(Point(0, 0)):
            out, stats = labels([square("Dot", 1, 300)])
        self.assertEqual(out, [])
        self.assertEqual(stats["short"], [])

    def test_short_course_log_never_reaches_the_threshold(self):
        _, stats = labels([line("Almost", fp.MIN_COURSE_LABEL_M - 0.3)])
        self.assertEqual(stats["short"], [("Almost", int(fp.MIN_COURSE_LABEL_M) - 1)])

    def test_variants_of_a_short_course_are_not_reported(self):
        _, stats = labels([line("Tiny 1", 100), line("Tiny1", 90, dy=20)])
        self.assertEqual(stats["variants"], {})
        self.assertEqual([n for n, _ in stats["short"]], ["Tiny 1"])

    def test_longer_centerline_beats_polygon(self):
        out, _ = labels([square("Run", 100, 300), line("Run", 400, "expert", dy=-50)])
        self.assertAlmostEqual(utm(out[0]).y - Y0, -50, delta=1)

    def test_order_is_length_then_name_and_input_order_free(self):
        pistes = [line("B", 300, dy=0), line("A", 300, dy=10), line("C", 900, dy=20)]
        out, _ = labels(pistes)
        self.assertEqual([l["name"] for l in out], ["C", "A", "B"])
        self.assertEqual(labels(list(reversed(pistes)))[0], out)


class GenerateTest(unittest.TestCase):
    def test_labels_follow_areas_and_lifts_as_points(self):
        s = Shiga()
        with contextlib.redirect_stdout(io.StringIO()):
            text, features, _, _ = fp.generate(s.pistes, s.lifts, s.stations, s.samples(),
                                               s.policy, s.to_utm, s.to_wgs)
        kinds = [f["properties"]["kind"] for f in features]
        first = kinds.index("course_label")
        self.assertTrue(all(k == "course_label" for k in kinds[first:]))
        self.assertIn("lift", kinds[:first])
        for f in features[first:]:
            self.assertEqual(f["geometry"]["type"], "Point")
            self.assertEqual(set(f["properties"]),
                             {"kind", "name", "difficulty", "length_m"})
            self.assertGreaterEqual(f["properties"]["length_m"], fp.MIN_COURSE_LABEL_M)
        self.assertEqual(len(json.loads(text)["features"]), len(features))


class BundledAssetTest(unittest.TestCase):
    def test_bundled_labels_are_unique_and_long_enough(self):
        for rid in ("madarao", "shiga_kogen"):
            doc = json.loads((REPO / "assets" / f"{rid}_pistes.geojson").read_text(encoding="utf-8"))
            names = [f["properties"]["name"] for f in doc["features"]
                     if f["properties"]["kind"] == "course_label"]
            self.assertTrue(names, rid)
            keys = [fp.course_name_key(n) for n in names]
            self.assertEqual(len(keys), len(set(keys)), rid)


if __name__ == "__main__":
    unittest.main()
