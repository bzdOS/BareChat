# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_TEST_MEDIA_RECOVERY
# purpose: A failed Android media step must not poison the later ones: the chat is brought back to
#   a readable composer (stop a running recording, BACK, reopen the room, else force-stop and
#   relaunch), a screen that cannot be read ends a step within the blind budget, and when the chat
#   cannot be recovered the remaining media steps are skipped at once. Fake device (the real
#   Device.nodes() budget logic on a fake dump), fake clock; no adb.
# input: none. output: unittest/pytest result. sideEffects: temp dir only.
# END_TEST_MEDIA_RECOVERY

import contextlib
import io
import os
import sys
import tempfile
import unittest
import unittest.mock
from xml.sax.saxutils import quoteattr

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import media_fixtures as mf  # noqa: E402
import scenario as scn  # noqa: E402
import scenario_lib as lib  # noqa: E402

APP = lib.APP_PKG
SEND = mf.IDS["chat-send-button"]
ATTACH = mf.IDS["chat-composer-attach-file"]
REC = lib.arb_strings(["chatInputRecordVoiceTooltip"])[-1]
STOP = lib.arb_strings(["chatInputStopRecordingTooltip"])[-1]
BLIND_COST_S = 28  # fake seconds of one failed dump read (3 tries), as measured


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

    def time(self):
        return self.t

    def sleep(self, s):
        self.t += s


class FakeApp(scn.Device):
    """Real Device.nodes(); the dump itself is faked. state: chat | recording | list.
    `ticking`: while recording, every dump fails (the recording timer churn).
    `stop_ignored`: the second tap on the record button does nothing (recording stays on).
    `always_blind`: no dump ever works, BACK and relaunch do not help."""

    def __init__(self, outdir, clock, ticking=True, stop_ignored=True, always_blind=False):
        super().__init__("fake", outdir)
        self.k, self.state = clock, "chat"
        self.clock = clock.monotonic
        self.ticking, self.stop_ignored, self.always_blind = ticking, stop_ignored, always_blind
        self.log, self.taps, self.relaunches = [], [], 0

    def blind(self):
        return self.always_blind or (self.state == "recording" and self.ticking)

    def _take(self):
        if self.blind():
            self.k.t += BLIND_COST_S
            self.dump_failures = ["rc=0 ERROR: could not get idle state."]
            self.last_xml = ""
            return []
        self.dump_failures = []
        ns = {"chat": tree((SEND, REC), (ATTACH, "")), "list": tree(("", "Чаты ("))}[self.state] \
            if self.state != "recording" else tree((SEND, STOP), (ATTACH, ""))
        self.last_xml = "<hierarchy/>"
        return ns

    def tap_node(self, node):
        d = node["desc"]
        self.taps.append(d or node["rid"])
        if d == REC and self.state == "chat":
            self.state = "recording"
        elif d in (REC, STOP) and self.state == "recording" and not self.stop_ignored:
            self.state = "chat"
        elif d == STOP and self.state == "recording":
            self.state = "chat"

    def adb(self, *a, binary=False):
        self.log.append(a)
        if a[:3] == ("shell", "input", "keyevent") and a[3] == "KEYCODE_BACK" and self.state in ("chat", "recording"):
            self.state = "list"  # leaving the chat ends a recording
        if a[:2] == ("shell", "am") and a[2] == "force-stop":
            self.state = "list"
        if "monkey" in a:
            self.relaunches += 1
        return "01-01 00:00:00.000" if a[:2] == ("shell", "date") else ""

    def save_accept_logcat(self, since, kind="accept"):
        pass


def make_runner(dev, clock):
    r = scn.Runner.__new__(scn.Runner)
    r.dev, r.peer_env, r.clock = dev, {}, clock.monotonic
    r.rows, r.row_ms, r._step_t0, r.peer_calls, r.cur_step = [], [], None, [], ""
    r.rooms = {"names": {"enc": "RoomX"}}

    def open_room(name):
        if dev.state == "list" and not dev.always_blind:
            dev.state = "chat"
        return dev.nodes()
    r.open_room = open_room
    return r


class Recovery(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.k = Clock()
        for target in (mf.time, scn.time):
            for name in ("sleep", "monotonic", "time"):
                p = unittest.mock.patch.object(target, name, getattr(self.k, name))
                p.start()
                self.addCleanup(p.stop)
        self.calls = []

    def plan(self, r, fns):
        return [dict(name=n, fn=r.media_guard(f), needs=[], recover=True) for n, f in fns]

    def run_it(self, dev, fns):
        r = make_runner(dev, self.k)
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            r.execute(self.plan(r, fns))
        return r, out.getvalue()

    def composer_step(self, name):
        def fn():
            ns = dev_ref[0].nodes()
            self.calls.append(name)
            ok = mf._by_id(ns, ATTACH) is not None
            return ok, "-", "" if ok else "attach button not on screen"
        return fn

    def voice(self, dev):
        return lambda: mf.step_send_voice(make_runner(dev, self.k))

    # (a) voice fails with the recording left on: recovery stops it, the next step finds the composer
    def test_a_voice_recording_left_on_is_recovered(self):
        dev = FakeApp(self.tmp.name, self.k, stop_ignored=True)
        dev_ref[0] = dev
        with unittest.mock.patch.object(mf, "_grant_media_permissions", lambda d: None):
            r, out = self.run_it(dev, [("media_send_voice", self.voice(dev)),
                                       ("media_send_video_note", self.composer_step("video_note"))])
        self.assertEqual([x[:2] for x in r.rows], [("media_send_voice", False), ("media_send_video_note", True)])
        self.assertEqual(dev.state, "chat")
        self.assertEqual(self.calls, ["video_note"])
        rec = [l for l in out.splitlines() if l.startswith("RECOVER after media_send_voice")]
        self.assertEqual(len(rec), 1, out)
        self.assertIn("screen unreadable", rec[0])
        self.assertIn("BACK x3", rec[0])
        self.assertIn("composer readable", rec[0])
        self.assertEqual(dev.relaunches, 0)

    # (a2) the screen stays readable but the composer is gone: BACK, reopen, relaunch not needed
    def test_a2_recording_visible_is_stopped_by_semantics(self):
        dev = FakeApp(self.tmp.name, self.k, ticking=False, stop_ignored=False)
        dev_ref[0] = dev
        dev.state = "recording"

        def failing():
            return False, "-", "boom"
        r, out = self.run_it(dev, [("media_send_x", failing), ("media_send_y", self.composer_step("y"))])
        self.assertIn(STOP, dev.taps)
        self.assertIn("recording running", out)
        self.assertEqual(self.calls, ["y"])
        self.assertTrue(r.rows[1][1])

    # (b) a screen that never becomes readable: bounded time, later steps skipped with the reason
    def test_b_permanently_blind_is_bounded_and_skips_the_rest(self):
        dev = FakeApp(self.tmp.name, self.k, always_blind=True)
        dev_ref[0] = dev

        def blind_step():
            ns = dev.nodes()
            ns = dev.nodes()  # a second read: budget spent, must raise instead of dumping again
            return True, "-", "never reached %s" % ns
        steps = [("media_send_voice", blind_step)] + [
            ("media_send_s%d" % i, self.composer_step("s%d" % i)) for i in range(4)]
        r, out = self.run_it(dev, steps)
        notes = {n: (ok, note) for n, ok, _f, note in r.rows}
        self.assertFalse(notes["media_send_voice"][0])
        self.assertIn("(no readable screen)", notes["media_send_voice"][1])
        for i in range(4):
            ok, note = notes["media_send_s%d" % i]
            self.assertEqual((ok, note), (False, "skipped: chat not recoverable after media_send_voice"))
        self.assertEqual(self.calls, [])
        self.assertIn("chat not recoverable", out)
        self.assertEqual(dev.relaunches, 1)
        self.assertLessEqual(self.k.t, 6 * BLIND_COST_S + 40, "fake seconds spent")

    # (b2) one blind step on its own ends within the budget (old behaviour: dozens of dumps)
    def test_b2_blind_step_dump_count_is_capped(self):
        dev = FakeApp(self.tmp.name, self.k, always_blind=True)
        r = make_runner(dev, self.k)
        reads = []

        def many():
            for _ in range(40):
                reads.append(dev.nodes())
            return True, "-", ""
        ok, _n, note = r.media_guard(many)()
        self.assertFalse(ok)
        self.assertEqual(len(reads), 1)  # the first failed read spent the budget; the second raised
        self.assertIn("(no readable screen)", note)
        self.assertLessEqual(self.k.t, BLIND_COST_S * 1)

    # (c) a passing run does no recovery
    def test_c_passing_steps_do_no_recovery(self):
        dev = FakeApp(self.tmp.name, self.k, ticking=False)
        dev_ref[0] = dev
        r, out = self.run_it(dev, [("media_send_a", self.composer_step("a")),
                                   ("media_send_b", self.composer_step("b"))])
        self.assertEqual([x[1] for x in r.rows], [True, True])
        self.assertNotIn("RECOVER", out)
        self.assertFalse([a for a in dev.log if "keyevent" in a or "force-stop" in a])


dev_ref = [None]

if __name__ == "__main__":
    unittest.main()
