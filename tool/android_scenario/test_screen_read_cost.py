# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_TEST_SCREEN_READ_COST
# purpose: What the Android lane spends on reading the screen, counted on a simulated device:
#   adb calls per dump (one, not three), no second dump right behind a first one with no input
#   between (menu_item, wait_for, evidence of a read), and no fixed 4 s pause after the share-page
#   room tap. Each saving is paired with the check that the step did not get weaker: a changed
#   screen is still read fresh, a failed dump is still no screen, the same wait bound and the same
#   failure text remain. The dump script is also run in a real local shell against a fake
#   uiautomator, with a stale file present, to prove the old file is never read as the new screen.
# input: none. output: unittest result. sideEffects: temp dirs only.
# END_TEST_SCREEN_READ_COST

import os
import re
import subprocess
import sys
import tempfile
import types
import unittest
import unittest.mock
from xml.sax.saxutils import quoteattr

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import scenario  # noqa: E402
import scenario_lib as lib  # noqa: E402
import media_fixtures as mf  # noqa: E402

FILE = "/sdcard/scn.xml"


def screen(*texts):
    rows = "".join('<node class="android.widget.Button" text="" content-desc=%s resource-id="" '
                   'bounds="[0,%d][400,%d]"/>' % (quoteattr(t), 100 * i, 100 * i + 90) for i, t in enumerate(texts))
    return "<hierarchy>" + rows + "</hierarchy>"


class SimPhone:
    """The device behind adb_run. Serves the one-line dump script AND the older rm / dump / cat calls, so the
    same test can count calls on either. `screens` is a list of xml (or None for a failing dump); the last one
    repeats. Counts every adb call."""

    def __init__(self, screens, clock=None):
        self.screens, self.file, self.calls, self.dumps = list(screens), None, [], 0
        self.clock, self.tap_at = clock, None

    def next_xml(self):
        """The next screen; a callable entry is a screen that changes with time: it gets the seconds since the last tap."""
        self.dumps += 1
        x = self.screens.pop(0) if len(self.screens) > 1 else self.screens[0]
        return x(self.clock() - self.tap_at if self.tap_at is not None else -1) if callable(x) else x

    def run(self, argv, timeout, input=None):
        a = [w for w in argv[1:] if w != "-s"][1:] if argv[1:2] == ["-s"] else argv[1:]
        self.calls.append(tuple(a))
        if a[:3] == ["shell", "input", "tap"]:
            self.tap_at = self.clock()
        out, err, rc = b"", b"", 0
        if a[:1] == ["shell"] and len(a) == 2 and "uiautomator dump" in a[1]:
            xml = self.next_xml()
            if xml is None:
                out = ("%s1@@\n" % scenario.DUMP_RC_MARK).encode()
                err = b"ERROR: could not get idle state."
            else:
                out = ("UI hierchary dumped to: /sdcard/scn.xml\n%s0@@\n%s" % (scenario.DUMP_RC_MARK, xml)).encode()
        elif a[:4] == ["shell", "rm", "-f", FILE]:
            self.file = None
        elif a[:4] == ["shell", "uiautomator", "dump", FILE]:
            xml = self.next_xml()
            if xml is None:
                rc, err = 1, b"ERROR: could not get idle state."
            else:
                self.file, out = xml, b"UI hierchary dumped to: /sdcard/scn.xml\n"
        elif a[:3] == ["exec-out", "cat", FILE]:
            out = (self.file or "").encode()
        return types.SimpleNamespace(returncode=rc, stdout=out, stderr=err)


class Case(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.now = [0.0]
        self.sleeps = []
        self.meter = scenario.METER   # Runner() installs its own; put the old one back
        env = unittest.mock.patch.dict(os.environ)
        env.start()
        self.addCleanup(env.stop)

        def sleep(t):
            self.sleeps.append(t)
            self.now[0] += t
        p = unittest.mock.patch.object
        self.patches = [p(scenario.time, "sleep", sleep), p(scenario.time, "monotonic", lambda: self.now[0]),
                        p(scenario.time, "time", lambda: self.now[0])]
        for x in self.patches:
            x.start()

    def tearDown(self):
        for x in reversed(self.patches):  # nested patches of one name must be undone newest first
            x.stop()
        scenario.METER = self.meter
        self.tmp.cleanup()

    def phone(self, *screens):
        self.sim = SimPhone(screens, lambda: self.now[0])
        self.patches.append(unittest.mock.patch.object(scenario, "adb_run", self.sim.run))
        self.patches[-1].start()
        dev = scenario.Device("fake", self.tmp.name)
        dev.clock = lambda: self.now[0]
        return dev


class CallsPerDump(Case):
    def test_one_adb_call_per_dump(self):
        dev = self.phone(screen("A"))
        self.assertTrue(dev.nodes())
        self.assertEqual(len(self.sim.calls), 1, self.sim.calls)

    def test_failed_dump_is_still_no_screen_and_names_the_error(self):
        dev = self.phone(screen("A"), None, None, None)
        self.assertTrue(dev.nodes())
        self.now[0] += 5
        self.assertEqual(dev.nodes(), [])
        self.assertEqual(dev.last_xml, "")
        self.assertEqual(len(dev.dump_failures), 3)
        self.assertIn("rc=1", dev.dump_failures[0])
        self.assertIn("could not get idle state", dev.dump_failures[0])

    def test_dump_script_in_a_real_shell_never_returns_a_stale_file(self):
        fake_bin = os.path.join(self.tmp.name, "bin")
        os.mkdir(fake_bin)
        path = os.path.join(self.tmp.name, "scn.xml")
        mode = os.path.join(self.tmp.name, "mode")
        with open(os.path.join(fake_bin, "uiautomator"), "w") as f:
            f.write('#!/bin/sh\nif [ "$(cat %s)" = ok ]; then echo "<hierarchy>NEW</hierarchy>" > "$2"; '
                    'echo "UI hierchary dumped to: $2"; else echo "ERROR: could not get idle state." >&2; exit 1; fi\n' % mode)
        os.chmod(os.path.join(fake_bin, "uiautomator"), 0o755)
        env = dict(os.environ, PATH=fake_bin + ":" + os.environ["PATH"])

        def run(script, how):
            open(mode, "w").write(how)
            open(path, "w").write("<hierarchy>STALE</hierarchy>")  # left by an earlier dump
            p = subprocess.run(["sh", "-c", script.replace(FILE, path)], capture_output=True, text=True, env=env)
            return scenario.split_dump_output(p.stdout)
        rc, text, xml = run(scenario.DUMP_SCRIPT, "ok")
        self.assertEqual((rc, " dumped to" in text, xml.strip()), (0, True, "<hierarchy>NEW</hierarchy>"))
        rc, text, xml = run(scenario.DUMP_SCRIPT, "fail")
        self.assertEqual(rc, 1)
        self.assertNotIn("STALE", xml)
        # The instrument bites: the same line without its rm hands back the stale file.
        no_rm = scenario.DUMP_SCRIPT.replace("rm -f %s; " % FILE, "")
        rc, text, xml = run(no_rm, "fail")
        self.assertIn("STALE", xml)

    def test_missing_exit_marker_is_a_failed_dump(self):
        self.assertEqual(scenario.split_dump_output("garbage"), (None, "garbage", ""))
        dev = self.phone(screen("A"))
        with unittest.mock.patch.object(dev, "adb_full", lambda *a: (0, "UI hierchary dumped to: x\n<hierarchy/>", "")):
            self.assertEqual(dev.nodes(), [])
        self.assertIn("no-exit-code-marker", dev.dump_failures[0])

    def test_meter_counts_the_one_call_as_a_uia_read(self):
        self.assertEqual(scenario.adb_kind(["adb", "-s", "x", "shell", scenario.DUMP_SCRIPT]), "uia")


class NoSecondDump(Case):
    def test_menu_item_right_after_a_read_takes_no_dump(self):
        dev = self.phone(screen("A", "Delete"))
        r = scenario.Runner(dev, {})
        dev.nodes()
        found = r.menu_item(pick=lambda ns: lib.find(ns, "Delete", cls="Button"))
        self.assertIsNotNone(found)
        self.assertEqual(self.sim.dumps, 1)

    def test_menu_item_still_reads_fresh_after_a_swipe_and_gives_up_on_a_menu_without_the_item(self):
        dev = self.phone(screen("A"))
        r = scenario.Runner(dev, {})
        dev.nodes()
        self.assertIsNone(r.menu_item(pick=lambda ns: lib.find(ns, "Delete", cls="Button"), max_swipes=2))
        self.assertEqual(self.sim.dumps, 3)   # the first read reused, then one fresh read per swipe
        self.assertEqual(sum(1 for c in self.sim.calls if c[:2] == ("shell", "input")), 3)

    def test_wait_for_first_read_is_the_one_just_taken(self):
        dev = self.phone(screen("A", "Hello"))
        dev.nodes()
        ns = dev.wait_for(lambda n: lib.find(n, "Hello") is not None, 5)
        self.assertTrue(lib.find(ns, "Hello"))
        self.assertEqual(self.sim.dumps, 1)

    def test_wait_for_keeps_its_bound_and_its_last_read_when_the_state_never_comes(self):
        dev = self.phone(screen("A"))
        dev.nodes()
        t0 = self.now[0]
        ns = dev.wait_for(lambda n: lib.find(n, "Never") is not None, 3)
        self.assertEqual([n["desc"] for n in ns], ["A"])
        self.assertGreaterEqual(self.now[0] - t0, 3)
        self.assertGreater(self.sim.dumps, 2)  # it polled, it did not give up after the reused read

    def test_evidence_of_a_read_takes_no_second_dump(self):
        dev = self.phone(screen("A"))
        dev.nodes()
        name, ns = lib.evidence_of_read(dev, "lbl")
        self.assertTrue(ns)
        self.assertEqual(self.sim.dumps, 1)
        self.assertIn("<hierarchy>", open(os.path.join(self.tmp.name, name)).read())

    def test_evidence_dumps_fresh_after_a_tap_after_age_and_when_not_asked(self):
        for how in ("tap", "age", "plain"):
            dev = self.phone(screen("A"))
            dev.nodes()
            if how == "tap":
                dev.adb("shell", "input", "tap", "1", "1")
            if how == "age":
                self.now[0] += scenario.RECENT_READ_MAX_AGE_S + 0.1
            (dev.evidence("lbl") if how == "plain" else lib.evidence_of_read(dev, "lbl"))
            self.assertEqual(self.sim.dumps, 2, how)

    def test_a_read_only_adb_call_does_not_drop_the_read_but_an_unknown_one_does(self):
        dev = self.phone(screen("A"))
        dev.nodes()
        dev.adb("shell", "pidof", "im.barechat")
        self.assertIsNotNone(dev.recent_nodes())
        dev.adb("shell", "am", "force-stop", "im.barechat")
        self.assertIsNone(dev.recent_nodes())

    def test_evidence_after_a_failed_dump_is_not_the_old_screen(self):
        dev = self.phone(screen("A"), None)
        dev.nodes()
        self.now[0] += 2
        name, ns = lib.evidence_of_read(dev, "lbl")
        self.assertEqual(ns, [])
        self.assertTrue(os.path.exists(os.path.join(self.tmp.name, "01-lbl-dump-failed.txt")))

    def test_reaction_input_reads_the_bubbles_twice_on_one_dump(self):
        dev = self.phone(screen("A"))
        r = scenario.Runner(dev, {})
        r.peer = lambda *a: (True, "peer raw ok room=enc plain_reactions=0 encrypted_from_sender=0")
        os.environ["SCENARIO_PHONE"] = "phone"
        seen = []
        r.open_menu_for = lambda text: seen.append(self.sim.dumps)  # dumps taken before the menu is opened
        r.s_reaction_input()
        self.assertEqual(seen, [1])


class ShareTapSettle(Case):
    TITLE = lib.arb_strings(["shareTargetPageTitle"])[0]
    HEAD = lib.arb_strings(["shareTargetFailedToShare"])[0].split("{error}")[0]

    def share_run(self, after_tap):
        """_share_into_room on a phone showing the share page until the room is tapped; then `after_tap(seconds
        since the tap)` gives the screen. Returns (reason, total sleep seconds)."""
        page = screen(self.TITLE, "Room")
        dev = self.phone(lambda t: page if t < 0 else after_tap(t))
        r = types.SimpleNamespace(dev=dev, rooms={"names": {"enc": "Room"}})
        with unittest.mock.patch.object(mf, "share_to_app", lambda d, fx: None), \
                unittest.mock.patch.object(mf.lib, "ensure_chat_list", lambda *a, **k: ""):
            why = mf._share_into_room(r, {"name": "f"}, "enc")
        return why, sum(self.sleeps)

    def test_share_taken_returns_without_the_fixed_pause(self):
        why, slept = self.share_run(lambda t: screen("chat") if t >= 1 else screen(self.TITLE, "Room"))
        self.assertEqual(why, "")
        self.assertLess(slept, 4)   # was a fixed 4 s

    def test_page_that_stays_open_without_an_error_waits_the_same_bound_and_returns_no_error(self):
        why, slept = self.share_run(lambda t: screen(self.TITLE, "Room"))
        self.assertEqual(why, "")
        self.assertAlmostEqual(slept, mf.SHARE_TAP_SETTLE_S, delta=0.5)
        self.assertEqual(mf.SHARE_TAP_SETTLE_S, 4)

    def test_refused_share_keeps_the_same_failure_text(self):
        why, _slept = self.share_run(lambda t: screen(self.TITLE, "Room", self.HEAD + "boom") if t >= 2 else screen(self.TITLE, "Room"))
        self.assertEqual(why, "app refused the share into 'Room' and stayed on the share page: %s" % (self.HEAD + "boom"))


if __name__ == "__main__":
    unittest.main()
