#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_TEST_LEFTOVER_CHECK_MODULE
# MODULE: test_leftover_check.py
# purpose: Falsifiable test of leftover_check.py with dummy processes only,
#   no stand: an old matching process gives exit 1, only fresh ones exit 0,
#   a foreign process is never reported and never touched.
# intent: Dummies are copies of sleep run under a matching argv0 (exec -a).
#   "Old" and "fresh" are made by the start argument, not by waiting.
# input: none
# output: unittest summary
# sideEffects: starts and terminates its own sleep processes
# usedBy: [operators]
# END_TEST_LEFTOVER_CHECK_MODULE
import os
import subprocess
import sys
import time
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
TOOL = os.path.join(HERE, "leftover_check.py")


def spawn(argv0):
    p = subprocess.Popen(["bash", "-c", 'exec -a "$0" sleep 60', argv0])
    time.sleep(0.3)
    return p


def run(start, *extra):
    r = subprocess.run([sys.executable, TOOL, str(start), "--within", str(os.getpid()), *extra],
                       capture_output=True, text=True)
    return r.returncode, r.stdout.strip()


class LeftoverCheck(unittest.TestCase):
    def setUp(self):
        self.procs = []

    def tearDown(self):
        for p in self.procs:
            p.kill()
            p.wait()

    def mk(self, argv0):
        p = spawn(argv0)
        self.procs.append(p)
        return p

    def test_old_matching_is_reported(self):
        p = self.mk("/x/bundle/barechat")
        code, out = run(time.time() + 5)
        self.assertEqual(code, 1, out)
        self.assertIn(f"{p.pid}", out)
        self.assertTrue(out.startswith("LEFTOVER: n="), out)
        self.assertIn("age=", out)

    def test_fresh_only_is_none(self):
        self.mk("Xvfb")
        code, out = run(time.time() - 100)
        self.assertEqual((code, out), (0, "LEFTOVER: none"))

    def test_foreign_not_reported_not_touched(self):
        p = self.mk("claude")
        q = self.mk("screen")
        code, out = run(time.time() + 5)
        self.assertNotIn(f"{p.pid}", out)
        self.assertNotIn(f"{q.pid}", out)
        self.assertIsNone(p.poll())
        self.assertIsNone(q.poll())

    def test_kill_own_only_listed(self):
        mine = self.mk("barechat")
        other = self.mk("barechat")
        pf = os.path.join(os.environ.get("TMPDIR", "/tmp"), f"lc_{os.getpid()}.pid")
        with open(pf, "w") as f:
            f.write(f"{mine.pid}\n")
        try:
            code, out = run(time.time() + 5, "--kill-own", pf)
        finally:
            os.unlink(pf)
        self.assertEqual(mine.wait(timeout=5) != 0, True)
        self.assertIsNone(other.poll())
        self.assertIn(f"{other.pid}", out)
        self.assertNotIn(f"{mine.pid}", out.split("cmd=")[0].replace(f"{other.pid}", ""))


def tool(*args):
    r = subprocess.run([sys.executable, TOOL, *args, "--within", str(os.getpid())],
                       capture_output=True, text=True)
    return r.returncode, r.stdout.strip()


class RunScoped(unittest.TestCase):
    def setUp(self):
        self.procs = []
        self.snap = os.path.join(os.environ.get("TMPDIR", "/tmp"), f"lcs_{os.getpid()}.snap")

    def tearDown(self):
        for p in self.procs:
            p.kill()
            p.wait()
        if os.path.exists(self.snap):
            os.unlink(self.snap)

    def mk(self, argv0="Xvfb"):
        p = spawn(argv0)
        self.procs.append(p)
        return p

    def snapshot(self):
        r = subprocess.run([sys.executable, TOOL, "snapshot", self.snap], capture_output=True)
        self.assertEqual(r.returncode, 0)

    def test_old_process_before_snapshot_is_green(self):
        self.mk()
        self.snapshot()
        self.assertEqual(tool("check", "--since", self.snap), (0, "LEFTOVER: none"))

    def test_new_unkilled_process_is_red_with_pid(self):
        self.snapshot()
        p = self.mk()
        code, out = tool("check", "--since", self.snap)
        self.assertEqual(code, 1, out)
        self.assertIn(str(p.pid), out)

    def test_new_killed_process_is_green(self):
        self.snapshot()
        p = self.mk()
        p.kill()
        p.wait()
        self.assertEqual(tool("check", "--since", self.snap), (0, "LEFTOVER: none"))

    def test_reused_pid_counts_as_new(self):
        p = self.mk()
        self.snapshot()
        # same pid, different start time: rewrite the snapshot entry
        with open(self.snap) as f:
            rows = [l.split() for l in f]
        with open(self.snap, "w") as f:
            for pid, ticks in rows:
                f.write(f"{pid} {int(ticks) - 1 if int(pid) == p.pid else ticks}\n")
        code, out = tool("check", "--since", self.snap)
        self.assertEqual(code, 1, out)
        self.assertIn(str(p.pid), out)

    def test_since_epoch_fallback(self):
        self.mk()
        t0 = time.time() + 5
        self.assertEqual(tool("check", "--since-epoch", str(t0)), (0, "LEFTOVER: none"))
        code, out = tool("check", "--since-epoch", str(time.time() - 100))
        self.assertEqual(code, 1, out)


if __name__ == "__main__":
    unittest.main()
