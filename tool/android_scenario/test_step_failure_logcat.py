# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_TEST_STEP_FAILURE_LOGCAT
# purpose: A failing step leaves `<nn>-<step>-logcat.txt` (phone log since the step began, user
#   names scrubbed) and `<nn>-<step>-peer.txt` (peer calls' stdout/stderr, passwords absent) in the
#   run dir; a passing step leaves neither. Fake adb and fake peer, temp dir only.
# input: none. output: unittest result. sideEffects: temp dir only.
# END_TEST_STEP_FAILURE_LOGCAT

import os
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import peer  # noqa: E402
import peer_core  # noqa: E402
import scenario  # noqa: E402

SECRET = "sentinel-pw-not-real-98765"
STAMP = "12-03 10:11:12.000"


def make(td):
    d = scenario.Device("fake-serial", td)
    d.adb = lambda *a, binary=False: STAMP + "\n" if "date" in a else ""
    d.evidence = lambda n: ("00-" + n, [])
    r = scenario.Runner(d, {"SCENARIO_PEER_PASSWORD": SECRET, "SCENARIO_DIR": td})
    return d, r


def fake_run(logcat_text):
    calls = []

    def run(cmd, **kw):
        calls.append(cmd)
        if cmd[0] == "adb":
            return subprocess.CompletedProcess(cmd, 0, stdout=logcat_text.encode(), stderr=b"")
        # the peer helper
        return subprocess.CompletedProcess(
            cmd, 3, stdout="peer failed\n", stderr="console send rc=1 token=%s\nboom bc_abc_123 gone\n" % SECRET)
    run.calls = calls
    return run


class StepFailureLogcat(unittest.TestCase):
    def test_failed_step_writes_logcat_and_peer_files(self):
        log = "I/flutter: send failed zero_recipient_devices bc_abc_123\nD/other: noise\n"
        with tempfile.TemporaryDirectory() as td:
            d, r = make(td)
            run = fake_run(log)

            def fn():
                r.peer("send", "room", "hi")
                return False, "", "no echo"
            with mock.patch.object(scenario.subprocess, "run", run):
                ok = r.step("first-send", fn)
            self.assertFalse(ok)
            names = sorted(os.listdir(td))
            logcat = [n for n in names if n.endswith("-first-send-logcat.txt")]
            peerf = [n for n in names if n.endswith("-first-send-peer.txt")]
            self.assertEqual(len(logcat), 1, names)
            self.assertEqual(len(peerf), 1, names)
            self.assertRegex(logcat[0], r"^\d\d-first-send-logcat\.txt$")
            text = open(os.path.join(td, logcat[0])).read()
            self.assertIn("since=" + STAMP, text)
            self.assertIn("zero_recipient_devices", text)
            self.assertNotIn("bc_abc_123", text)  # same user-name scrubbing as the accept dump
            # the adb call asked for the step's window
            adb = [c for c in run.calls if c[0] == "adb"]
            self.assertTrue(any("-T" in c and STAMP in c for c in adb), adb)
            ptext = open(os.path.join(td, peerf[0])).read()
            self.assertIn("rc=3", ptext)
            self.assertIn("peer failed", ptext)
            self.assertIn("boom", ptext)
            self.assertNotIn(SECRET, ptext)
            self.assertNotIn("bc_abc_123", ptext)
            row = r.rows[-1]
            self.assertIn(logcat[0], row[2])
            self.assertIn(peerf[0], row[2])

    def test_passing_step_writes_no_failure_files(self):
        with tempfile.TemporaryDirectory() as td:
            d, r = make(td)
            with mock.patch.object(scenario.subprocess, "run", fake_run("x\n")):
                ok = r.step("fine", lambda: (True, "", "ok"))
            self.assertTrue(ok)
            self.assertEqual([n for n in os.listdir(td) if "logcat" in n or "peer" in n], [])

    def test_bad_device_stamp_still_names_a_logcat_file(self):
        with tempfile.TemporaryDirectory() as td:
            d, r = make(td)
            d.adb = lambda *a, binary=False: "error: device offline"
            with mock.patch.object(scenario.subprocess, "run", fake_run("x\n")):
                r.step("s", lambda: (False, "", "bad"))
            f = [n for n in os.listdir(td) if n.endswith("-s-logcat.txt")]
            self.assertEqual(len(f), 1)
            self.assertIn("NOT taken", open(os.path.join(td, f[0])).read())


class PeerConsoleKeepsOutput(unittest.TestCase):
    def test_failed_console_call_prints_output_without_password(self):
        def run(cmd, **kw):
            return subprocess.CompletedProcess(cmd, 1, stdout="", stderr="login failed for %s\n" % SECRET)
        err = []
        with tempfile.TemporaryDirectory() as d, \
                mock.patch.dict(os.environ, {"SCENARIO_DIR": d, "BC_CONSOLE_BIN": "/bin/fake",
                                             "STAND_HOMESERVER": "http://hs.invalid"}), \
                mock.patch.object(peer_core.subprocess, "run", run), \
                mock.patch("builtins.print", side_effect=lambda *a, **k: err.append(" ".join(map(str, a)))):
            peer.console("alice", SECRET, ["send", "!r:hs", "hi"], "alice")
        text = "\n".join(err)
        self.assertIn("rc=1", text)
        self.assertIn("login failed", text)
        self.assertNotIn(SECRET, text)


if __name__ == "__main__":
    unittest.main()
