#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Device-free test of the reaction show/redact steps: measured delay against an
explicit limit; late arrival and loss are told apart. Fake clock, fake screens."""
import os
import sys
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "android_scenario"))
import scenario  # noqa: E402
import scenario_lib as lib  # noqa: E402
from test_scenario_lib import dump  # noqa: E402

LIMIT_MS = 10000
SHOWN_CHIP = lib.parse_dump(dump(("Button", "", "You and x reacted \U0001F44D — tap to toggle",
                                  "[27,400][87,441]")))
NO_CHIP = lib.parse_dump(dump(("View", "", "peer-enc 1\nReactions", "[9,324][309,598]")))
MENU = lib.parse_dump(dump(("Button", "", "\U0001F44D", "[27,400][87,441]")))

# Scenarios: seconds on the fake clock when the condition starts to hold.
IN_TIME_S, LATE_S, NEVER_S = 2.0, 14.0, 1000.0


def run(step, condition_after_s):
    """Run one runner step on a fake clock; condition holds from condition_after_s."""
    real = scenario.time.monotonic, scenario.time.sleep
    clock = [0.0]
    scenario.time.monotonic = lambda: clock[0]
    scenario.time.sleep = lambda s: clock.__setitem__(0, clock[0] + s)
    try:
        class Dev:
            def adb(self, *a):
                return "10\n" if "pidof" in a else ""

            def nodes(self):
                held = clock[0] >= condition_after_s
                if step == "show":
                    return SHOWN_CHIP if held else NO_CHIP
                return NO_CHIP if held else SHOWN_CHIP

            def evidence(self, label):
                return label, self.nodes()

            def tap_node(self, n):
                pass

        r = scenario.Runner(Dev(), {})
        if step == "show":
            r.peer = lambda *a: (False, "")
            r.open_menu_for = lambda text: MENU
            os.environ.setdefault("SCENARIO_PHONE", "x")
            res = r.s_reaction_input()
        else:
            res = r.s_reaction_redact_app_alive()
        return res, r.latency
    finally:
        scenario.time.monotonic, scenario.time.sleep = real


class ReactionTiming(unittest.TestCase):
    def check(self, step, name):
        (ok, _, note), lat = run(step, IN_TIME_S)
        self.assertTrue(ok, note)
        self.assertEqual(lat, [(name, 2000, LIMIT_MS)])
        self.assertIn("after 2000 ms (limit 10000 ms)", note)

        (ok, _, note), lat = run(step, LATE_S)
        self.assertFalse(ok)
        self.assertEqual(lat, [(name, 14000, LIMIT_MS)])
        self.assertIn("14000 ms", note)
        self.assertIn("10000 ms", note)
        self.assertIn("late", note)
        self.assertNotIn("loss", note)

        (ok, _, note), lat = run(step, NEVER_S)
        self.assertFalse(ok)
        self.assertEqual(lat, [(name, None, LIMIT_MS)])
        self.assertIn("loss: not seen within 10000 ms", note)

    def test_show_three_branches(self):
        self.check("show", "reaction_input_phone")

    def test_redact_three_branches(self):
        self.check("redact", "reaction_redact_app_alive")

    def test_delay_line_for_late_and_loss(self):
        self.assertEqual(lib.latency_line("reaction_input_phone", 14000, LIMIT_MS, "1.00"),
                         "DELAY reaction_input_phone 14000 10000 load=1.00")
        self.assertEqual(lib.latency_line("reaction_input_phone", None, LIMIT_MS, "1.00"),
                         "DELAY reaction_input_phone - 10000 load=1.00")


if __name__ == "__main__":
    res = unittest.main(exit=False, verbosity=1).result
    if res.wasSuccessful():
        print("REACTION-TIMING OK")
    sys.exit(0 if res.wasSuccessful() else 1)
