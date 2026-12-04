# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_TEST_STAND_REACH
# purpose: before the peer setup the run asks the homeserver once; a refused, timed out or
#   erroring stand is its own "stand_reach" row with an "env:" reason and the peer is never
#   started, so a stand outage never reads as a failed peer setup.
# input: none. output: unittest result. sideEffects: none (opener and peer are faked).
# END_TEST_STAND_REACH

import contextlib
import io
import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import scenario  # noqa: E402
import scenario_lib as lib  # noqa: E402

BASE = "http://hs.invalid:1"


def ticks(*values):
    it = iter(values)
    return lambda: next(it)


class LibStandReach(unittest.TestCase):
    def test_ok_on_200(self):
        seen = []
        ok, note = lib.stand_reach(BASE + "/", 5, lambda u, t: seen.append((u, t)) or 200,
                                   clock=ticks(1.0, 1.25))
        self.assertTrue(ok)
        self.assertEqual(note, "http 200 0.25s")
        self.assertEqual(seen, [(BASE + "/_matrix/client/versions", 5)])

    def test_refused_is_env(self):
        def refused(u, t):
            raise ConnectionRefusedError(111, "refused")
        ok, note = lib.stand_reach(BASE, 5, refused)
        self.assertFalse(ok)
        self.assertTrue(note.startswith("env: stand unreachable (http 000 ConnectionRefusedError)"), note)

    def test_timeout_is_env(self):
        def slow(u, t):
            raise TimeoutError("timed out")
        ok, note = lib.stand_reach(BASE, 5, slow)
        self.assertFalse(ok)
        self.assertIn("http 000 TimeoutError", note)

    def test_error_status_is_env(self):
        ok, note = lib.stand_reach(BASE, 5, lambda u, t: 502, clock=ticks(0.0, 0.5))
        self.assertFalse(ok)
        self.assertTrue(note.startswith("env: stand answered http 502 in 0.50s"), note)

    def test_empty_base(self):
        ok, note = lib.stand_reach("", 5, lambda u, t: 200)
        self.assertEqual((ok, note), (False, "env: STAND_HOMESERVER is empty"))


class RunnerStandReach(unittest.TestCase):
    def runner(self, status):
        r = scenario.Runner(object(), {"STAND_HOMESERVER": BASE})
        r.reach = lambda base: lib.stand_reach(base, 5, lambda u, t: status(u))
        r.peer_args = []
        r.peer = lambda *a: r.peer_args.append(a) or (False, "FAIL setup stopped by test")
        return r

    def quiet(self, fn):
        with contextlib.redirect_stdout(io.StringIO()):
            fn()

    def test_unreachable_stops_before_peer(self):
        def refused(u):
            raise ConnectionRefusedError(111, "refused")
        for go in ("run", "run_repeat"):
            r = self.runner(refused)
            self.quiet(lambda: r.run() if go == "run" else r.run_repeat(2))
            self.assertEqual([x[0] for x in r.rows], ["stand_reach"], go)
            name, ok, _files, note = r.rows[0]
            self.assertFalse(ok)
            self.assertTrue(note.startswith("env: stand unreachable"), note)
            self.assertEqual(r.peer_args, [], go)

    def test_reachable_goes_on_to_peer_setup(self):
        for go in ("run", "run_repeat"):
            r = self.runner(lambda u: 200)
            self.quiet(lambda: r.run() if go == "run" else r.run_repeat(2))
            self.assertEqual([(x[0], x[1]) for x in r.rows],
                             [("stand_reach", True), ("peer_setup", False)], go)
            self.assertEqual(r.peer_args, [("setup",)], go)


if __name__ == "__main__":
    unittest.main()
