# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_TEST_PEER_TO_PHONE_BLIND_DUMP
# purpose: s_peer_to_phone must not read failed uiautomator dumps as "message not shown",
#   and must record the peer's reply as the room's last message once the server accepted it.
#   Run release-20261204T155537Z-1052813 failed preview_after_restart because of this.
# input: none. output: unittest result. sideEffects: temp dir only.
# END_TEST_PEER_TO_PHONE_BLIND_DUMP

import glob
import os
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import scenario  # noqa: E402
import scenario_lib as lib  # noqa: E402

STAMP = "184317"
TEXT = "peer-enc " + STAMP
SHOWN = ('<hierarchy><node class="android.view.View" text="" content-desc="%s, Encrypted" '
         'bounds="[0,0][400,100]"/></hierarchy>' % TEXT)
OTHER = ('<hierarchy><node class="android.widget.TextView" text="hi" content-desc="" '
         'bounds="[0,0][400,100]"/></hierarchy>')


class ScriptedDevice(scenario.Device):
    """nodes() answers from a script of dumps; "" is a failed dump (empty list)."""

    def __init__(self, outdir, script):
        super().__init__("fake", outdir)
        self.script = list(script)

    def nodes(self):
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


class PeerToPhone(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp()
        os.environ["SCENARIO_PHONE"] = "phone"
        self.sleeps = []
        self._sleep, self._time = scenario.time.sleep, scenario.time.time
        scenario.time.sleep = self.sleeps.append
        clock = iter(range(0, 100000, 20))
        scenario.time.time = lambda: next(clock)  # wait_for ends after one dump

    def tearDown(self):
        scenario.time.sleep, scenario.time.time = self._sleep, self._time

    def runner(self, script, peer=(True, "peer reply ok room=enc event_id=$x")):
        r = scenario.Runner(ScriptedDevice(self.tmp, script), {})
        r.stamp = STAMP
        r.expect_preview = "secret old"
        r.peer = lambda *a: peer
        return r

    def retries(self):
        return glob.glob(os.path.join(self.tmp, "*-retry*"))

    def test_all_dumps_blind_fails_plainly_and_keeps_preview(self):
        r = self.runner([""])
        ok, _name, note = r.s_peer_to_phone()
        self.assertFalse(ok)
        self.assertIn("unreadable", note)
        self.assertEqual(r.expect_preview, TEXT)
        self.assertEqual(self.sleeps.count(3), 3)

    def test_blind_then_good_dump_passes(self):
        r = self.runner(["", "", "", SHOWN])
        ok, _name, note = r.s_peer_to_phone()
        self.assertTrue(ok, note)
        self.assertEqual(r.expect_preview, TEXT)

    def test_good_dump_without_message_is_not_blind(self):
        r = self.runner([OTHER])
        ok, _name, note = r.s_peer_to_phone()
        self.assertFalse(ok)
        self.assertNotIn("unreadable", note)
        self.assertEqual(self.retries(), [])

    def test_peer_reply_failed_leaves_preview(self):
        r = self.runner([SHOWN], peer=(False, "peer reply failed"))
        ok, _name, _note = r.s_peer_to_phone()
        self.assertFalse(ok)
        self.assertEqual(r.expect_preview, "secret old")


if __name__ == "__main__":
    unittest.main()
