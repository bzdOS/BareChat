# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_TEST_DUMP_FAILED_EVENTS
# purpose: when a dump fails, evidence() saves the accessibility event stream
#   (`uiautomator events`) next to -dump-failed.txt; a good dump makes no such call.
# input: none. output: unittest result. sideEffects: temp dirs only.
# END_TEST_DUMP_FAILED_EVENTS

import os
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import scenario  # noqa: E402
from test_stale_dump import FakeDevice, screen  # noqa: E402

FAIL = ("fail", "ERROR: could not get idle state")


class EventsDevice(FakeDevice):
    def __init__(self, outdir):
        super().__init__(outdir)
        self.events_calls = []
        self.events_text = "TYPE_WINDOW_CONTENT_CHANGED pkg=im.barechat class=android.view.View\n"
        self.events_raise = None

    def adb(self, *args, binary=False):
        if "events" in args and "uiautomator" in args:
            self.events_calls.append(args)
            if self.events_raise:
                raise self.events_raise
            return self.events_text
        return super().adb(*args, binary=binary)


class DumpFailedEvents(unittest.TestCase):
    def setUp(self):
        self._sleep = scenario.time.sleep
        scenario.time.sleep = lambda s: None
        self.tmp = tempfile.TemporaryDirectory()
        self.dev = EventsDevice(self.tmp.name)
        self.path = os.path.join(self.tmp.name, "01-lbl-a11y-events.txt")

    def tearDown(self):
        scenario.time.sleep = self._sleep
        self.tmp.cleanup()

    def test_a_failed_dump_saves_events(self):
        self.dev.script = [FAIL] * 3
        self.dev.evidence("lbl")
        self.assertTrue(os.path.exists(self.path))
        body = open(self.path, encoding="utf-8").read()
        self.assertIn("TYPE_WINDOW_CONTENT_CHANGED pkg=im.barechat", body)
        self.assertTrue(body.startswith("uiautomator events for 3s after a failed dump"))
        self.assertIn("01-lbl-a11y-events.txt", self.dev.made)
        self.assertEqual(self.dev.events_calls,
                         [("shell", "timeout", "3", "uiautomator", "events")])

    def test_a2_output_cut_to_400_lines(self):
        self.dev.events_text = "".join("ev%d\n" % i for i in range(1000))
        self.dev.script = [FAIL] * 3
        self.dev.evidence("lbl")
        lines = open(self.path, encoding="utf-8").read().splitlines()
        self.assertEqual(len(lines), 401)
        self.assertEqual(lines[-1], "ev399")

    def test_b_good_dump_makes_no_events_call(self):
        self.dev.script = [("ok", screen("A"))]
        self.dev.evidence("lbl")
        self.assertFalse(os.path.exists(self.path))
        self.assertEqual(self.dev.events_calls, [])
        self.assertFalse([m for m in self.dev.made if "a11y-events" in m])

    def test_c_events_call_raises(self):
        self.dev.events_raise = RuntimeError("adb timed out")
        self.dev.script = [FAIL] * 3
        name, ns = self.dev.evidence("lbl")
        self.assertEqual(ns, [])
        body = open(self.path, encoding="utf-8").read()
        self.assertIn("events capture failed: adb timed out", body)
        self.assertIn("01-lbl-a11y-events.txt", self.dev.made)


if __name__ == "__main__":
    unittest.main()
