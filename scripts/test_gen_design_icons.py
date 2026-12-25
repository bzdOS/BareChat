# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_TEST_GEN_DESIGN_ICONS
# purpose: Check scripts/gen_design_icons.py and that the committed Dart is what
#   the data file generates.
# context: run python3 scripts/test_gen_design_icons.py or pytest.
# END_TEST_GEN_DESIGN_ICONS
import os
import subprocess
import sys
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import gen_design_icons as gen  # noqa: E402


class PathCalls(unittest.TestCase):
    def test_relative_commands_become_absolute(self):
        self.assertEqual(
            gen.path_calls("M2 3h4v1l-1-1z"),
            ["..moveTo(2, 3)", "..lineTo(6, 3)", "..lineTo(6, 4)",
             "..lineTo(5, 3)", "..close()"])

    def test_pairs_after_a_moveto_are_lines(self):
        self.assertEqual(gen.path_calls("m1 1 2 2"),
                         ["..moveTo(1, 1)", "..lineTo(3, 3)"])

    def test_a_smooth_curve_mirrors_the_control_point(self):
        calls = gen.path_calls("M0 0C0 1 2 3 4 4s4 1 4 0")
        self.assertEqual(calls[-1], "..cubicTo(6, 5, 8, 5, 8, 4)")

    def test_an_arc_keeps_its_flags(self):
        calls = gen.path_calls("M4 4a2 2 0 011 1")
        self.assertIn("largeArc: false, clockwise: true", calls[-1])

    def test_an_unknown_command_is_an_error(self):
        with self.assertRaises(ValueError):
            gen.path_calls("M0 0Q1 1 2 2")

    def test_the_committed_file_is_current(self):
        done = subprocess.run(
            [sys.executable, os.path.join(HERE, "gen_design_icons.py"), "--check"],
            capture_output=True, text=True)
        self.assertEqual(done.returncode, 0, done.stdout + done.stderr)


if __name__ == "__main__":
    unittest.main()
