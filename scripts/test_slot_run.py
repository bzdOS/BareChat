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
        self.meminfo = t / "meminfo"
        self.write_meminfo(20, 50)
        self.gradlelog = t / "gradle.log"
        self.log = t / "cmd.log"
        self.marker = t / "ran"
        self.env = dict(os.environ)
        self.env.update(
            PATH=f"{self.bin}:{os.environ['PATH']}",
            FAKE_HUB_LOG=str(self.hublog),
            FAKE_GRADLE_LOG=str(self.gradlelog),
            FAKE_SLOT="free",
            SLOT_MEMINFO=str(self.meminfo),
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

    def write_meminfo(self, avail_gb, swap_gb):
        self.meminfo.write_text(f"MemTotal: 99999999 kB\nMemAvailable: {avail_gb * 1048576} kB\n"
                                f"SwapFree: {swap_gb * 1048576} kB\n")

    # START_TEST_SLOT_RUN_MEMGATE
    # purpose: Tests of the memory gate: refuse below either threshold, wait
    #   until both are above, thresholds as parameters, runs in parallel.
    # intent: Meminfo is a file the test writes (SLOT_MEMINFO), never the host's.
    # context: Without the gate (the pre-gate script) these tests are red.
    # END_TEST_SLOT_RUN_MEMGATE
    def test_low_memory_wait_zero_exits_75_without_running(self):
        self.write_meminfo(4, 60)
        r = self.run_script("sh", "-c", f"touch {self.marker}", wait="0")
        self.assertEqual(r.returncode, 75, r.stdout + r.stderr)
        self.assertRegex(r.stdout.strip(), r"^low-memory: MemAvailable 4 GB \(min 8\)")
        self.assertFalse(self.marker.exists())

    def test_low_swap_wait_zero_exits_75_without_running(self):
        self.write_meminfo(40, 10)
        r = self.run_script("sh", "-c", f"touch {self.marker}", wait="0")
        self.assertEqual(r.returncode, 75, r.stdout + r.stderr)
        self.assertIn("free swap 10 GB (min 30)", r.stdout)
        self.assertFalse(self.marker.exists())

    def test_enough_memory_runs(self):
        self.write_meminfo(8, 30)
        r = self.run_script("sh", "-c", f"touch {self.marker}")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertTrue(self.marker.exists())

    def test_thresholds_are_parameters(self):
        self.write_meminfo(4, 10)
        r = subprocess.run(["bash", str(SCRIPT), "--min-mem-gb", "2", "--min-swap-gb", "5", "--log",
                            str(self.log), "--", "sh", "-c", f"touch {self.marker}"],
                           env=self.env, capture_output=True, text=True, timeout=60)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertTrue(self.marker.exists())
        self.marker.unlink()
        self.env["SLOT_MIN_MEM_GB"] = "5"
        r = self.run_script("sh", "-c", f"touch {self.marker}")
        self.assertEqual(r.returncode, 75)
        self.assertFalse(self.marker.exists())

    def test_wait_starts_once_memory_rises(self):
        self.write_meminfo(1, 1)
        p = subprocess.Popen(self.args("sh", "-c", f"touch {self.marker}", wait="1"), env=self.env,
                             stdout=subprocess.PIPE, text=True)
        time.sleep(2.5)
        self.assertFalse(self.marker.exists(), "must wait while memory is short")
        self.write_meminfo(20, 50)
        out, _ = p.communicate(timeout=30)
        self.assertEqual(p.returncode, 0, out)
        self.assertTrue(self.marker.exists())

    def test_two_runs_go_in_parallel(self):
        self.write_meminfo(20, 50)
        a, b = self.marker.with_name("a"), self.marker.with_name("b")
        def cmd(mine, other):
            return ["sh", "-c", f"touch {mine}; i=0; while [ ! -e {other} ] && [ $i -lt 100 ]; do sleep 0.1; i=$((i+1)); done; [ -e {other} ]"]
        ea = dict(self.env); eb = dict(self.env)
        pa = subprocess.Popen(["bash", str(SCRIPT), "--log", str(self.log) + "a", "--", *cmd(a, b)], env=ea, stdout=subprocess.PIPE, text=True)
        pb = subprocess.Popen(["bash", str(SCRIPT), "--log", str(self.log) + "b", "--", *cmd(b, a)], env=eb, stdout=subprocess.PIPE, text=True)
        pa.communicate(timeout=30); pb.communicate(timeout=30)
        self.assertEqual((pa.returncode, pb.returncode), (0, 0), "each saw the other running")

    def test_sigterm_stops_the_command(self):
        self.write_meminfo(20, 50)
        p = subprocess.Popen(self.args("sh", "-c", f"touch {self.marker}; sleep 30"), env=self.env,
                             stdout=subprocess.PIPE, text=True)
        for _ in range(100):
            if self.marker.exists():
                break
            time.sleep(0.1)
        t0 = time.time()
        p.send_signal(signal.SIGTERM)
        out, _ = p.communicate(timeout=20)
        self.assertLess(time.time() - t0, 10)
        self.assertEqual(p.returncode, 143)
        self.assertEqual(len(out.splitlines()), 1, out)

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
