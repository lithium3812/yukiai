"""tool/preview_resort.py: style constants mirror the Dart sources, and
the geometry ports agree with the app's conventions."""
import contextlib
import io
import math
import re
import tempfile
import unittest
from pathlib import Path

from helpers import REPO

import preview_resort as pr


def dart(name):
    return (REPO / "lib" / name).read_text(encoding="utf-8")


def const(text, name):
    m = re.search(rf"const (?:double|int) {name} =\s*([^;]+);", text)
    if not m:
        raise AssertionError(f"{name} not found")
    return m.group(1).strip()


class StyleMirrorsDart(unittest.TestCase):
    def test_legend_difficulties(self):
        body = dart("pistes.dart").split("const List<DifficultyStyle> kLegendDifficulties")[1]
        body = body.split("];")[0]
        rows = re.findall(r"DifficultyStyle\((.*?)\n  \)", body, re.S)
        parsed = []
        for row in rows:
            diffs = tuple(re.findall(r"'([a-z]+)'", row.split("label:")[0]))
            base = int(re.search(r"base: Color\(0xFF([0-9A-Fa-f]{6})\)", row).group(1), 16)
            alpha = float(re.search(r"alpha: ([0-9.]+)", row).group(1))
            hatched = "hatched: true" in row
            parsed.append((diffs, base, alpha, hatched))
        self.assertEqual(parsed, pr.DIFFICULTY_STYLES)

    def test_untagged_and_draw_order(self):
        text = dart("pistes.dart")
        self.assertIn("Colors.grey.withValues(alpha: 0.10)", text)
        self.assertEqual(pr.UNTAGGED_STYLE, (0x9E9E9E, 0.10))  # Colors.grey[500]
        for diff, order in pr.DRAW_ORDER.items():
            self.assertIn(f"'{diff}' => {order},", text)

    def test_lift_line(self):
        text = dart("pistes.dart")
        self.assertIn("coreColor = Color(0xFF212121)", text)
        self.assertIn("casingColor = Color(0xFFFFFFFF)", text)
        for name, value in [("coreWidth", pr.LIFT_CORE_WIDTH), ("casingWidth", pr.LIFT_CASING_WIDTH),
                            ("stationRadius", pr.STATION_RADIUS),
                            ("stationBorderWidth", pr.STATION_BORDER_WIDTH)]:
            self.assertEqual(float(re.search(rf"static const double {name} = ([0-9.]+);", text)
                                   .group(1)), value, name)

    def test_lift_direction(self):
        text = dart("lift_direction.dart")
        for name, value in [("kLiftArrowLength", pr.ARROW_LENGTH),
                            ("kLiftArrowBaseWidth", pr.ARROW_BASE_WIDTH),
                            ("kLiftArrowCasingWidth", pr.ARROW_CASING_WIDTH),
                            ("kLiftArrowBackoffMeters", pr.ARROW_BACKOFF_M),
                            ("kLiftChevronMinZoom", pr.CHEVRON_MIN_ZOOM),
                            ("kLiftChevronDepth", pr.CHEVRON_DEPTH),
                            ("kLiftChevronHalfWidth", pr.CHEVRON_HALF_WIDTH),
                            ("kLiftChevronStrokeWidth", pr.CHEVRON_STROKE_WIDTH),
                            ("kLiftChevronCasingWidth", pr.CHEVRON_CASING_WIDTH),
                            ("kLiftChevronSpacing", pr.CHEVRON_SPACING),
                            ("kLiftChevronBottomInset", pr.CHEVRON_BOTTOM_INSET)]:
            self.assertEqual(float(const(text, name)), value, name)
        self.assertEqual(const(text, "kLiftChevronTopInset"), "kLiftArrowLength + 14")

    def test_labels_hatch_hillshade(self):
        labels = dart("lift_labels.dart")
        self.assertEqual(float(const(labels, "kLiftLabelMinZoom")), pr.LABEL_MIN_ZOOM)
        self.assertEqual(float(const(labels, "kLiftLabelFontSize")), pr.LABEL_FONT_SIZE)
        self.assertEqual(float(const(labels, "kLiftLabelPadding")), pr.LABEL_PADDING)
        self.assertIn(f"haloWidth = {pr.LABEL_HALO_WIDTH:g};", labels)
        self.assertIn("fillColor = Color(0xFF212121)", labels)
        hatch = dart("hatch.dart")
        self.assertEqual(float(const(hatch, "kHatchSpacingMeters")), pr.HATCH_SPACING_M)
        self.assertEqual(float(const(hatch, "kHatchAngleDegrees")), pr.HATCH_ANGLE_DEG)
        self.assertEqual(float(const(hatch, "kHatchAlpha")), pr.HATCH_ALPHA)
        self.assertEqual(float(const(hatch, "kHatchStrokeWidth")), pr.HATCH_STROKE_WIDTH)
        self.assertIn("kHatchBaseColor = Color(0xFF212121)", hatch)
        self.assertEqual(float(const(dart("terrain_tiles.dart"), "kHillshadeOpacity")),
                         pr.HILLSHADE_OPACITY)

    def test_blank_map_url(self):
        text = dart("map_page.dart")
        self.assertIn(pr.BLANK_URL, text)
        self.assertIn(f"maxNativeZoom: {pr.BLANK_MAX_ZOOM},", text)


class Geometry(unittest.TestCase):
    def test_world_px_matches_registry_tile_range(self):
        # lib/resorts.dart: Madarao z13 pack starts at x 7241, y 3190 for
        # the pack bbox north-west corner (36.92, 138.21).
        x, y = pr.world_px(36.92, 138.21, 13)
        self.assertEqual((int(x // 256), int(y // 256)), (7241, 3190))

    def test_lift_label(self):
        self.assertEqual(pr.lift_label(" No. 2 "), "No.2")
        self.assertEqual(pr.lift_label("No.1"), "No.1")
        self.assertIsNone(pr.lift_label("  "))
        self.assertIsNone(pr.lift_label(None))

    def test_arrow_bearing_points_uphill(self):
        # Lift running due north: arrow points up the screen (-pi/2).
        pts = [(36.85, 138.28), (36.86, 138.28)]
        self.assertAlmostEqual(pr.arrow_bearing(pts), -math.pi / 2, places=6)
        self.assertAlmostEqual(pr.arrow_bearing(pts[::-1]), math.pi / 2, places=6)
        self.assertIsNone(pr.arrow_bearing(pts[:1]))

    def test_chevrons_symmetric_with_midpoint_gap(self):
        placements = pr.chevron_placements([(0, 0), (400, 0)])
        xs = [c[0][0] for c in placements]
        self.assertEqual(xs, [92.0, 164.0, 236.0, 308.0])
        self.assertTrue(all(c[1] == 0 for c in placements))
        self.assertEqual(pr.chevron_placements([(0, 0), (40, 0)]), [])

    def test_label_selection_longest_first(self):
        a = ("A", 100, (0, 0, 10, 10))
        b = ("B", 200, (5, 5, 15, 15))
        c = ("C", 50, (20, 0, 30, 10))
        off = ("D", 300, (95, 0, 105, 10))
        got = pr.select_labels([a, b, c, off], (0, 0, 100, 100))
        self.assertEqual([x[0] for x in got], ["B", "C"])


class Render(unittest.TestCase):
    def test_madarao_renders_unregistered_path(self):
        with tempfile.TemporaryDirectory() as tmp, \
                contextlib.redirect_stdout(io.StringIO()):
            pr.main(["--id", "probe", "--geojson", str(REPO / "assets/madarao_pistes.geojson"),
                     "--no-hillshade", "--zoom", "13", "--scale", "1", "--supersample", "1",
                     "--out-dir", tmp])
            path = Path(tmp) / "probe-z13.png"
            self.assertTrue(path.exists())
            from PIL import Image
            im = Image.open(path)
            self.assertGreater(im.width, 200)

    def test_two_point_qa_item_gets_a_marker_at_each_end(self):
        self.assertEqual(pr.marker_points([36.8, 138.3]), [(36.8, 138.3)])
        self.assertEqual(pr.marker_points([[36.8, 138.3], [36.81, 138.31]]),
                         [(36.8, 138.3), (36.81, 138.31)])
        # A P3 gap item carries both ends; rendering it must not crash.
        with tempfile.TemporaryDirectory() as tmp, \
                contextlib.redirect_stdout(io.StringIO()):
            qa = Path(tmp) / "probe.json"
            qa.write_text('{"items": [{"check": "P3", "level": "WARN", "message": "gap", '
                          '"coords": [[36.86, 138.28], [36.861, 138.281]]}]}', encoding="utf-8")
            pr.main(["--id", "probe", "--geojson", str(REPO / "assets/madarao_pistes.geojson"),
                     "--qa", str(qa), "--no-hillshade", "--zoom", "13", "--scale", "1",
                     "--supersample", "1", "--out-dir", tmp])
            self.assertTrue((Path(tmp) / "probe-z13.png").exists())


if __name__ == "__main__":
    unittest.main()
