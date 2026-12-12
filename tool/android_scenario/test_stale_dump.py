# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_TEST_STALE_DUMP
# purpose: Device.nodes() must never return a stale UI dump: a failed uiautomator dump
#   gives [] and a recorded failure, never the previous screen.
# input: none. output: unittest result. sideEffects: temp dirs only.
# END_TEST_STALE_DUMP

import os
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import scenario  # noqa: E402


def screen(text):
    return ('<hierarchy><node class="android.widget.TextView" text=%r content-desc="" '
            'bounds="[0,0][100,100]"/></hierarchy>' % text).replace("'", '"')


class FakeDevice(scenario.Device):
    """Simulates the device side of the one-line screen read (scenario.DUMP_SCRIPT): the file
    /sdcard/scn.xml is removed, then dumped, then printed behind the exit-code marker."""

    def __init__(self, outdir):
        super().__init__("fake", outdir)
        self.file = None
        self.script = []  # per dump call: ("ok", xml) or ("fail", output)

    def adb(self, *args, binary=False):
        return ""

    def adb_full(self, *args):
        assert args == ("shell", scenario.DUMP_SCRIPT), args
        self.file = None  # the script's rm -f
        kind, val = self.script.pop(0)
        if kind == "ok":
            self.file = val
            return 0, "UI hierchary dumped to: /sdcard/scn.xml\n%s0@@\n%s" % (scenario.DUMP_RC_MARK, self.file), ""
        return 0, "%s1@@\n" % scenario.DUMP_RC_MARK, val


class StaleDump(unittest.TestCase):
    def setUp(self):
        self._sleep = scenario.time.sleep
        scenario.time.sleep = lambda s: None
        self.tmp = tempfile.TemporaryDirectory()
        self.dev = FakeDevice(self.tmp.name)

    def tearDown(self):
        scenario.time.sleep = self._sleep
        self.tmp.cleanup()

    def texts(self, ns):
        return [n.get("text") if isinstance(n, dict) else getattr(n, "text", None) for n in ns]

    def test_a_failed_dump_after_good_one_is_not_stale(self):
        a = screen("screen-A")
        self.dev.script = [("ok", a)]
        self.assertTrue(self.dev.nodes())
        self.dev.script = [("fail", "ERROR: could not get idle state")] * 3
        self.assertEqual(self.dev.nodes(), [])
        self.assertEqual(self.dev.last_xml, "")
        self.assertEqual(len(self.dev.dump_failures), 3)
        self.assertIn("could not get idle state", self.dev.dump_failures[0])

    def test_b_healthy_dump_new_screen_clears_failures(self):
        self.dev.script = [("fail", "x")] * 3
        self.dev.nodes()
        self.assertTrue(self.dev.dump_failures)
        self.dev.script = [("ok", screen("screen-B"))]
        ns = self.dev.nodes()
        self.assertTrue(ns)
        self.assertIn("screen-B", self.dev.last_xml)
        self.assertEqual(self.dev.dump_failures, [])

    def test_c_two_failures_then_success(self):
        self.dev.script = [("fail", "e1"), ("fail", "e2"), ("ok", screen("screen-C"))]
        self.assertTrue(self.dev.nodes())
        self.assertIn("screen-C", self.dev.last_xml)
        self.assertEqual(self.dev.dump_failures, [])

    def test_d_evidence_writes_dump_failed_file(self):
        self.dev.script = [("ok", screen("screen-A"))]
        self.dev.nodes()
        self.dev.script = [("fail", "ERROR: could not get idle state")] * 3
        name, ns = self.dev.evidence("lbl")
        self.assertEqual(ns, [])
        path = os.path.join(self.tmp.name, "01-lbl-dump-failed.txt")
        self.assertTrue(os.path.exists(path))
        body = open(path, encoding="utf-8").read()
        self.assertIn("could not get idle state", body)
        self.assertEqual(open(os.path.join(self.tmp.name, "01-lbl.xml")).read(), "")

    def test_d2_healthy_evidence_has_no_failed_file(self):
        self.dev.script = [("ok", screen("screen-A"))]
        self.dev.evidence("lbl")
        self.assertFalse(os.path.exists(os.path.join(self.tmp.name, "01-lbl-dump-failed.txt")))


if __name__ == "__main__":
    unittest.main()
