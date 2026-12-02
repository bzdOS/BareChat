# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
import glob
import os
import sys
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
sys.path.insert(0, os.path.join(ROOT, "tool", "scenario"))
import headless_runner as hr  # noqa: E402

GEN = os.environ.get("SCENARIO_DIR", os.path.join(ROOT, "tool", "scenario", "generated"))
FILES = sorted(glob.glob(os.path.join(GEN, "*.g.tsv")))


class HeadlessRunner(unittest.TestCase):
    def test_generated_files_exist(self):
        self.assertTrue(FILES)

    def test_wired_steps_pass_on_model(self):
        for f in FILES:
            rows = [r for r in hr.load(f) if r["wired"] == "yes"]
            for step, res, why in hr.run_scenario(hr.default_model(), rows):
                self.assertEqual(res, hr.PASS, "%s %s %s" % (f, step, why))

    def test_unwired_reported_not_passed(self):
        res = hr.run_scenario(hr.default_model(), hr.load(FILES[0]))
        self.assertIn(hr.UNWIRED, [r[1] for r in res])
        self.assertEqual(hr.main([FILES[0]]), 1)
        self.assertEqual(hr.main(["--allow-unwired", FILES[0]]), 0)

    # falsification: the checker must fail on a real defect
    def test_placeholder_preview_fails(self):
        d = hr.default_model()
        d.el["chatlist.room-preview"] = {"text": "No messages yet"}
        rows = [r for r in hr.load(FILES[0]) if r["wired"] == "yes"]
        self.assertIn(hr.FAIL, [r[1] for r in hr.run_scenario(d, rows)])

    def test_missing_element_fails(self):
        d = hr.default_model()
        del d.el["chat.message-bubble"]
        rows = [r for r in hr.load(FILES[0]) if r["wired"] == "yes"]
        self.assertIn(hr.FAIL, [r[1] for r in hr.run_scenario(d, rows)])

    def test_rect_inside(self):
        self.assertTrue(hr._inside((1, 1, 2, 2), (0, 0, 10, 10)))
        self.assertFalse(hr._inside((9, 1, 5, 2), (0, 0, 10, 10)))


if __name__ == "__main__":
    unittest.main()
