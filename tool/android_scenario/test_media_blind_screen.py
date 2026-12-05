# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_TEST_MEDIA_BLIND_SCREEN
# purpose: Media steps on a screen uiautomator cannot read (every dump fails "could not get idle
#   state", the app's recording timer: the 2026-12-05 run) say so instead of "recording did not
#   start" / "control not on screen", stop the recording they started, and end within about
#   UI_WAIT_S of fake time instead of re-dumping the blind screen through open_room (613 s).
# input: none. output: unittest/pytest result. sideEffects: none (fake device, fake clock).
# END_TEST_MEDIA_BLIND_SCREEN

import json
import os
import sys
import tempfile
import unittest
import unittest.mock
from xml.sax.saxutils import quoteattr

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import media_fixtures as mf  # noqa: E402
import scenario_lib as lib  # noqa: E402

APP = lib.APP_PKG
SEND_ID = lib.SEMANTICS_IDS["chat"]["chat-send-button"]
REC = lib.arb_strings(["chatInputRecordVoiceTooltip"])[-1]
STOP = lib.arb_strings(["chatInputStopRecordingTooltip"])[-1]
ERR = "rc=0 ERROR: could not get idle state."
DUMP_COST_S = 30  # fake seconds one blind d.nodes() costs (3 dump tries, as measured)


def tree(*rows):
    xml = "".join('<node class="android.widget.Button" text="" content-desc=%s resource-id=%s package=%s '
                  'bounds="[0,%d][400,%d]"/>' % (quoteattr(d), quoteattr(rid), quoteattr(APP), 100 + i * 100, 190 + i * 100)
                  for i, (rid, d) in enumerate(rows))
    return lib.parse_dump("<hierarchy>" + xml + "</hierarchy>")


class Clock:
    def __init__(self):
        self.t = 0.0

    def monotonic(self):
        return self.t

    def sleep(self, s):
        self.t += s


class Dev:
    """`script`: screens returned by successive nodes() calls (the last one repeats); [] is a blind
    read that costs DUMP_COST_S and sets dump_failures. Taps are recorded."""

    def __init__(self, outdir, clock, script):
        self.outdir, self.clock, self.script, self.i = outdir, clock, script, 0
        self.dump_failures, self.taps, self.reads = [], [], 0

    def nodes(self):
        self.reads += 1
        ns = self.script[min(self.i, len(self.script) - 1)]
        self.i += 1
        if ns:
            self.dump_failures = []
        else:
            self.dump_failures = [ERR]
            self.clock.t += DUMP_COST_S
        return ns

    def wait_for(self, pred, secs=15, step=1.5):
        return mf.lib.poll_until(self.nodes, pred, self.clock.monotonic, self.clock.sleep, secs, step)[0]

    def evidence(self, label):
        return label + ".xml", []

    def tap_node(self, node):
        self.taps.append(node["desc"] or node["rid"])

    def adb(self, *a):
        return ""


class Runner:
    def __init__(self, dev):
        self.dev, self.stamp, self.rooms = dev, "1", {"names": {"enc": "RoomX"}}
        self.peer_calls, self.open_calls = [], 0
        self.peer_env = {}

    def open_room(self, name):
        # like the real one: several more dumps of whatever is on screen
        self.open_calls += 1
        ns = []
        for _ in range(14):
            ns = self.dev.nodes()
        return ns

    def peer_full(self, *a, **k):
        self.peer_calls.append(a)
        return True, json.dumps({"ok": False, "error": "not_found"})


class BlindScreen(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.clock = Clock()
        for p in (unittest.mock.patch.object(mf, "time", self.clock),
                  unittest.mock.patch.object(mf.lib, "arb_strings", mf.lib.arb_strings)):
            p.start()
            self.addCleanup(p.stop)
        self.clock.sleep = self.clock.sleep  # patched module replacement: time.sleep advances the fake clock

    def run_step(self, step, script):
        dev = Dev(self.tmp.name, self.clock, script)
        r = Runner(dev)
        return dev, r, step(r)

    def test_a_voice_record_tapped_then_blind(self):
        chat = tree((SEND_ID, REC))
        dev, r, (ok, _, note) = self.run_step(mf.step_send_voice, [chat, []])
        self.assertFalse(ok)
        self.assertIn("uiautomator dump failed", note)
        self.assertIn("could not get idle state", note)
        self.assertNotIn("recording did not start", note)
        self.assertEqual(dev.taps, [REC, REC])  # record, then the same node again = stop
        self.assertIn("tapped the record/stop button again", note)
        self.assertFalse(r.peer_calls)

    def test_b_voice_readable_but_no_stop_label_does_not_tap_again(self):
        # A readable screen without the stop label means no recording runs: a second tap on the
        # record button would start one and leave it running.
        chat = tree((SEND_ID, REC))
        dev, r, (ok, _, note) = self.run_step(mf.step_send_voice, [chat])
        self.assertFalse(ok)
        self.assertIn("recording did not start", note)
        self.assertEqual(dev.taps, [REC])
        self.assertNotIn("tapped the record/stop button again", note)

    def test_c_video_note_blind_from_the_start_fails_fast(self):
        dev, r, (ok, _, note) = self.run_step(mf.step_send_video_note, [[]])
        self.assertFalse(ok)
        self.assertIn("uiautomator dump failed", note)
        self.assertIn("could not get idle state", note)
        self.assertNotIn("not on screen", note)
        self.assertEqual(r.open_calls, 0)
        self.assertEqual(dev.reads, 1)
        self.assertLessEqual(self.clock.t, mf.UI_WAIT_S * 2)

    def test_c2_sticker_blind_from_the_start_fails_fast(self):
        with unittest.mock.patch.object(mf, "make_fixture", lambda *a, **k: {"name": "s.png"}), \
                unittest.mock.patch.object(mf, "push_for_picker", lambda *a, **k: None):
            dev, r, (ok, _, note) = self.run_step(mf.step_send_sticker, [[]])
        self.assertFalse(ok)
        self.assertIn("uiautomator dump failed", note)
        self.assertEqual(r.open_calls, 0)
        self.assertLessEqual(self.clock.t, mf.UI_WAIT_S * 2)

    def test_c3_video_note_goes_blind_after_tap_ends_at_first_wait(self):
        chat = tree((SEND_ID, ""), (mf.IDS["chat-composer-attach-file"], ""))
        dev, r, (ok, _, note) = self.run_step(mf.step_send_video_note, [chat, chat, []])
        self.assertFalse(ok)
        self.assertIn("uiautomator dump failed", note)
        self.assertLessEqual(self.clock.t, mf.UI_WAIT_S + DUMP_COST_S * 2)

    def test_d_readable_screen_without_control_keeps_old_note(self):
        other = tree(("", "other"))
        dev, r, (ok, _, note) = self.run_step(mf.step_send_video_note, [other])
        self.assertFalse(ok)
        self.assertIn("not on screen", note)
        self.assertNotIn("could not be read", note)
        self.assertEqual(r.open_calls, 1)


if __name__ == "__main__":
    unittest.main()
