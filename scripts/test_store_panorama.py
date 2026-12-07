import json
import os
import subprocess
import sys
import tempfile
import unittest

from PIL import Image

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import store_panorama as sp  # noqa: E402


class StorePanoramaTests(unittest.TestCase):
    def test_slices_are_store_size_rgb_and_seams_continue(self):
        with tempfile.TemporaryDirectory() as raw, tempfile.TemporaryDirectory() as out:
            plan = {"slots": [], "extras": [], "plates": []}
            for i, color in enumerate(["saffron", "tomato", "plum"]):
                Image.new("RGB", (1320, 2868), (200, 40 * i, 90)).save(os.path.join(raw, f"s{i}.png"))
                plan["slots"].append({"name": f"n{i}", "headline": "Dinner, planned in a tap",
                                      "shot": f"s{i}", "color": color})
            plan["extras"].append({"slot": 0, "shot": "s1", "side": "right"})
            plan["plates"].append({"shot": "s2", "box": [0, 0, 600, 600], "seam": 1, "y": 2400})
            manifest = sp.compose(raw, out, plan)
            self.assertEqual([m["file"] for m in manifest], ["01-n0.png", "02-n1.png", "03-n2.png"])
            shots = [Image.open(os.path.join(out, m["file"])) for m in manifest]
            for im in shots:
                self.assertEqual(im.size, (1320, 2868))
                self.assertEqual(im.mode, "RGB")
            # Across the first seam the picture continues: edge columns nearly match.
            a = shots[0].crop((1319, 0, 1320, 2868)).resize((1, 64))
            b = shots[1].crop((0, 0, 1, 2868)).resize((1, 64))
            diff = sum(abs(x - y) for pa, pb in zip(a.getdata(), b.getdata()) for x, y in zip(pa, pb))
            self.assertLess(diff / (64 * 3), 12)
            pano = Image.open(os.path.join(out, "panorama.png"))
            self.assertEqual(pano.size, (1320 * 3 // 2, 2868 // 2))
            with open(os.path.join(out, "manifest.json")) as fh:
                self.assertEqual(len(json.load(fh)["shots"]), 3)

    def test_text_colour_contrasts(self):
        self.assertEqual(sp.text_color(sp.PALETTE["plum"]), (255, 255, 255))
        self.assertEqual(sp.text_color(sp.PALETTE["saffron"]), (16, 48, 29))


if __name__ == "__main__":
    unittest.main()
