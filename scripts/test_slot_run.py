#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Tests for scripts/slot_run.sh with a fake `hub` and a fake `gradle` in PATH.

Run: python3 scripts/test_slot_run.py
"""
from __future__ import annotations

# START_TEST_SLOT_RUN
# purpose: Tests of scripts/slot_run.sh against a fake hub and a fake gradle.
# intent: The fake hub models the real one: with --agent the caller's own
#   claim is not reported, without it every live claim is.
# context: SLOT_RUN_SCRIPT points the tests at another copy of the script.
# END_TEST_SLOT_RUN

import os
import re
import signal
import subprocess
import tempfile
import time
import unittest
from pathlib import Path

SCRIPT = Path(os.environ.get("SLOT_RUN_SCRIPT") or Path(__file__).resolve().parent / "slot_run.sh")

FAKE_HUB = r"""#!/bin/sh
echo "$@" >> "$FAKE_HUB_LOG"
case "$1 $2" in
  "claim check")
    n=0; [ -f "$FAKE_HUB_LOG.n" ] && n=$(cat "$FAKE_HUB_LOG.n"); n=$((n + 1)); echo $n > "$FAKE_HUB_LOG.n"
    case " $* " in *" --agent "*) with_agent=1 ;; *) with_agent=0 ;; esac
    if [ "$FAKE_SLOT" = own ] && [ "$with_agent" = 0 ] && [ "$n" -le "${FAKE_OWN_CHECKS:-1000}" ]; then
      echo "heavy-build-slot — tester since 2026-11-15 06:00 (same role)"
    elif [ "$FAKE_SLOT" = busy ]; then
      echo "heavy-build-slot — other-role since 2026-11-15 06:00 (something)"
    else
      echo "free — heavy-build-slot"
    fi ;;
  claim\ *) echo "Lock: LOCK-42" ;;
  release\ *) ;;
esac
"""

FAKE_GRADLE = "#!/bin/sh\necho \"$@\" >> \"$FAKE_GRADLE_LOG\"\n"

SUMMARY = re.compile(r'^slot_run: rc=(\d+) dur=\d+s log=(\S+) last="(.*)"$')


class SlotRun(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        t = Path(self.tmp.name)
        self.bin = t / "bin"
        self.bin.mkdir()
        for name, body in (("hub", FAKE_HUB), ("gradle", FAKE_GRADLE)):
            p = self.bin / name
            p.write_text(body)
            p.chmod(0o755)
        self.hublog = t / "hub.log"
        self.gradlelog = t / "gradle.log"
        self.log = t / "cmd.log"
        self.marker = t / "ran"
        self.env = dict(os.environ)
        self.env.update(
            PATH=f"{self.bin}:{os.environ['PATH']}",
            FAKE_HUB_LOG=str(self.hublog),
            FAKE_GRADLE_LOG=str(self.gradlelog),
            FAKE_SLOT="free",
            SLOT_POLL="1",
        )

    def tearDown(self):
        self.tmp.cleanup()

    def args(self, *cmd, wait="0"):
        return ["bash", str(SCRIPT), "--as", "tester", "--note", "t", "--wait", wait,
                "--log", str(self.log), "--", *cmd]

    def run_script(self, *cmd, wait="0"):
        return subprocess.run(self.args(*cmd, wait=wait), env=self.env,
                              capture_output=True, text=True, timeout=60)

    def hub_calls(self):
        return self.hublog.read_text().splitlines() if self.hublog.exists() else []

    def released(self):
        return [c for c in self.hub_calls() if c.startswith("release LOCK-42")]

    def test_claim_released_when_command_fails(self):
        r = self.run_script("false")
        self.assertEqual(r.returncode, 1, r.stderr)
        self.assertTrue(any(c.startswith("claim barechat heavy-build-slot") for c in self.hub_calls()))
        self.assertEqual(len(self.released()), 1, self.hub_calls())

    def test_claim_released_on_sigterm(self):
        p = subprocess.Popen(self.args("sleep", "30"), env=self.env,
                             stdout=subprocess.PIPE, text=True)
        for _ in range(100):  # wait until the command really runs
            if any(c.startswith("claim barechat") for c in self.hub_calls()):
                break
            time.sleep(0.1)
        time.sleep(0.5)
        t0 = time.time()
        p.send_signal(signal.SIGTERM)
        out, _ = p.communicate(timeout=20)
        self.assertLess(time.time() - t0, 10)
        self.assertEqual(len(self.released()), 1, self.hub_calls())
        self.assertEqual(p.returncode, 143)
        self.assertEqual(len(out.splitlines()), 1, out)

    def test_busy_with_wait_zero_exits_75_without_running(self):
        self.env["FAKE_SLOT"] = "busy"
        r = self.run_script("sh", "-c", f"touch {self.marker}", wait="0")
        self.assertEqual(r.returncode, 75, r.stderr)
        lines = r.stdout.splitlines()
        self.assertEqual(len(lines), 1, r.stdout)
        self.assertRegex(lines[0], r"^busy: other-role since 2026-11-15 06:00$")
        self.assertFalse(self.marker.exists())
        self.assertFalse(any(c.startswith("claim barechat") for c in self.hub_calls()))

    def test_busy_when_own_role_holds_slot_exits_75_without_running(self):
        self.env["FAKE_SLOT"] = "own"
        r = self.run_script("sh", "-c", f"touch {self.marker}", wait="0")
        self.assertEqual(r.returncode, 75, r.stdout + r.stderr)
        self.assertRegex(r.stdout.strip(), r"^busy: tester since 2026-11-15 06:00$")
        self.assertFalse(self.marker.exists())
        self.assertFalse(any(c.startswith("claim barechat") for c in self.hub_calls()))

    def test_wait_keeps_waiting_while_own_role_holds_slot(self):
        self.env["FAKE_SLOT"] = "own"
        self.env["FAKE_OWN_CHECKS"] = "2"  # held for two checks, then free
        r = self.run_script("sh", "-c", f"touch {self.marker}", wait="1")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertTrue(self.marker.exists())
        checks = [c for c in self.hub_calls() if c.startswith("claim check")]
        self.assertGreaterEqual(len(checks), 3, checks)

    def test_summary_is_one_line_and_takes_flutter_result(self):
        script = r"printf '00:01 +1: a\r00:02 +3 -1: Some tests failed.\nlog tail line\n'"
        r = self.run_script("sh", "-c", script)
        self.assertEqual(r.returncode, 0, r.stderr)
        lines = r.stdout.splitlines()
        self.assertEqual(len(lines), 1, r.stdout)
        m = SUMMARY.match(lines[0])
        self.assertIsNotNone(m, lines[0])
        self.assertEqual(m.group(1), "0")
        self.assertEqual(m.group(2), str(self.log))
        self.assertEqual(m.group(3), "00:02 +3 -1: Some tests failed.")

    def test_summary_falls_back_to_last_nonempty_line(self):
        r = self.run_script("sh", "-c", "printf 'one\\ntwo\\n\\n'; exit 3")
        self.assertEqual(r.returncode, 3)
        m = SUMMARY.match(r.stdout.strip())
        self.assertIsNotNone(m, r.stdout)
        self.assertEqual((m.group(1), m.group(3)), ("3", "two"))

    def test_gradle_daemons_stopped_after_gradle_command(self):
        r = self.run_script("gradle", "assembleRelease")
        self.assertEqual(r.returncode, 0, r.stderr)
        calls = self.gradlelog.read_text().splitlines()
        self.assertEqual(calls, ["assembleRelease", "--stop"])

    def test_no_gradle_stop_for_other_commands(self):
        self.run_script("true")
        self.assertFalse(self.gradlelog.exists())


if __name__ == "__main__":
    unittest.main()
