# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_TEST_REACTION_BOTH_SIDES_DUMP_RETRY
# purpose: reaction_visible_both_sides must not read a failed uiautomator dump (empty
#   file, "could not get idle state") as "reaction not shown": it polls fresh dumps.
#   Run 20261204T124250Z failed that way with the peer's own check passing.
# input: none. output: unittest result. sideEffects: temp dir only.
# END_TEST_REACTION_BOTH_SIDES_DUMP_RETRY

import os
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import scenario  # noqa: E402
import scenario_lib as lib  # noqa: E402

SHOWN = ('<hierarchy><node class="android.widget.Button" text="" content-desc="You reacted '
         '&#128077; - tap to toggle" bounds="[0,0][400,100]"/></hierarchy>')
OTHER = ('<hierarchy><node class="android.widget.TextView" text="hi" content-desc="" '
         'bounds="[0,0][400,100]"/></hierarchy>')


class ScriptedDevice(scenario.Device):
    """nodes() answers from a script of dumps; "" is a failed dump (empty list)."""

    def __init__(self, outdir, script):
        super().__init__("fake", outdir)
        self.script, self.calls = list(script), 0

    def nodes(self):
        self.calls += 1
        xml = self.script.pop(0) if len(self.script) > 1 else self.script[0]
        self.last_xml = xml
        if xml == "":
            self.dump_failures = ["rc=0 ERROR: could not get idle state."]
            return []
        self.dump_failures = []
        return lib.parse_dump(xml)

    def adb(self, *a, binary=False):
        return b"" if binary else ""

    def save_a11y_events(self, base):
        pass


def runner(script, tmp):
    r = scenario.Runner(ScriptedDevice(tmp, script), {})
    r.peer = lambda *a: (True, "peer react ok room=enc decrypted_reactions=1")
    return r


class BothSides(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp()
        os.environ["SCENARIO_PHONE"] = "phone"
        self.sleeps = []
        self._sleep = scenario.time.sleep
        scenario.time.sleep = self.sleeps.append

    def tearDown(self):
        scenario.time.sleep = self._sleep

    def test_failed_dump_then_good_dump_passes(self):
        r = runner(["", "", SHOWN], self.tmp)
        ok, _name, note = r.s_reaction_both_sides()
        self.assertTrue(ok, note)
        self.assertIn("reaction seen on the phone after", note)

    def test_every_dump_failed_is_not_reported_as_reaction_missing(self):
        t = iter(range(0, 1000, 7))
        self._mono = scenario.time.monotonic
        scenario.time.monotonic = lambda: next(t)
        try:
            r = runner([""], self.tmp)
            ok, _name, note = r.s_reaction_both_sides()
        finally:
            scenario.time.monotonic = self._mono
        self.assertFalse(ok)
        self.assertIn("no ui dump could be taken", note)
        self.assertNotIn("reaction not shown on the phone within", note)

    def test_real_dump_without_reaction_still_fails(self):
        t = iter(range(0, 1000, 7))
        self._mono = scenario.time.monotonic
        scenario.time.monotonic = lambda: next(t)
        try:
            r = runner([OTHER], self.tmp)
            ok, _name, note = r.s_reaction_both_sides()
        finally:
            scenario.time.monotonic = self._mono
        self.assertFalse(ok)
        self.assertIn("reaction not shown on the phone within", note)

    def test_good_dump_then_failed_dumps_is_reaction_missing_not_no_dump(self):
        t = iter(range(0, 1000, 7))
        self._mono = scenario.time.monotonic
        scenario.time.monotonic = lambda: next(t)
        try:
            r = runner([OTHER, ""], self.tmp)
            ok, _name, note = r.s_reaction_both_sides()
        finally:
            scenario.time.monotonic = self._mono
        self.assertFalse(ok)
        self.assertIn("reaction not shown on the phone within", note)
        self.assertNotIn("no ui dump could be taken", note)


if __name__ == "__main__":
    unittest.main()
