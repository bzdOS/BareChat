# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_TEST_PEER_LOGOUT
# purpose: A run ends the console peer and third sessions (no devices left on the stand): after
#   a good run and after a run whose middle step failed; a failing or raising logout never
#   changes the rows. Fake console, fake helper, temp dir only.
# input: none. output: unittest result. sideEffects: temp dir only.
# END_TEST_PEER_LOGOUT

import contextlib
import io
import os
import sys
import tempfile
import unittest
from unittest import mock

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import peer  # noqa: E402
import scenario  # noqa: E402
import scenario_lib as lib  # noqa: E402

PEER, THIRD, PHONE = (lib.full_name(n) for n in ("peer", "third", "phone"))


class FakeConsole:
    def __init__(self, result=None, raises=None):
        self.calls, self.result, self.raises = [], result or {"ok": True}, raises

    def __call__(self, user, pw, args, store):
        self.calls.append((user, args[0]))
        if self.raises:
            raise self.raises
        return self.result


def run_peer_logout(fake, stores=(PEER, THIRD)):
    d = tempfile.mkdtemp()
    for s in stores:
        os.makedirs(os.path.join(d, "peer-store", s))
    env = {"SCENARIO_DIR": d, "SCENARIO_PEER": "peer", "SCENARIO_THIRD": "third", "SCENARIO_PHONE": "phone"}
    acc = {PEER: "x", THIRD: "z", PHONE: "y"}
    with mock.patch.dict(os.environ, env), mock.patch.object(peer, "console", fake), \
            mock.patch.object(peer, "accounts", lambda: acc), contextlib.redirect_stdout(io.StringIO()) as out:
        rc = peer.main(["logout"])
    return rc, out.getvalue()


class PeerLogoutVerb(unittest.TestCase):
    def test_logs_out_peer_and_third_one_line_each(self):
        f = FakeConsole()
        rc, out = run_peer_logout(f)
        self.assertEqual(0, rc)
        self.assertEqual([(PEER, "revoke-check"), (THIRD, "revoke-check")], f.calls)
        self.assertEqual(["peer logout %s: ok" % PEER, "peer logout %s: ok" % THIRD], out.splitlines())

    def test_store_without_session_is_not_logged_in_anew(self):
        f = FakeConsole()
        rc, out = run_peer_logout(f, stores=(PEER,))
        self.assertEqual([(PEER, "revoke-check")], f.calls)
        self.assertIn("peer logout %s: ok (no session)" % THIRD, out)

    def test_server_refusing_old_token_counts_as_logged_out(self):
        rc, out = run_peer_logout(FakeConsole(result={"ok": False, "refused_unknown_token": True,
                                                      "core_reported_session_ended": False}))
        self.assertEqual(0, rc)
        self.assertIn("peer logout %s: ok (token refused)" % PEER, out)
        rc, out = run_peer_logout(FakeConsole(result={"ok": False, "refused_unknown_token": False}))
        self.assertIn("peer logout %s: not confirmed" % PEER, out)

    def test_error_and_exception_are_reported_and_rc_stays_0(self):
        rc, out = run_peer_logout(FakeConsole(result={"ok": False, "error": "boom"}))
        self.assertEqual(0, rc)
        self.assertIn("peer logout %s: boom" % PEER, out)
        rc, out = run_peer_logout(FakeConsole(raises=OSError("x")))
        self.assertEqual(0, rc)
        self.assertIn("peer logout %s: OSError" % PEER, out)


def make_runner(td, effect=None):
    d = scenario.Device("fake-serial", td)
    d.adb = lambda *a, binary=False: ""
    r = scenario.Runner(d, {"SCENARIO_DIR": td})
    r.helper_calls = []

    def peer_full(*args):
        r.helper_calls.append(args)
        if args == ("logout",) and effect:
            raise effect
        return True, "peer logout %s: ok\npeer logout %s: ok\n" % (PEER, THIRD)
    r.peer_full = peer_full
    return r


def steps(r, fail=None):
    plan = [dict(name=n, fn=(lambda n=n: n != fail), needs=[]) for n in ("login", "middle", "last")]
    lib.run_plan(plan, lambda name, fn: (r.record(name, fn(), []) or r.rows[-1][1]), r.skip)


class RunnerLogout(unittest.TestCase):
    def go(self, fail=None, effect=None, crash=False):
        r = make_runner(tempfile.mkdtemp(), effect)

        def body():
            steps(r, fail)
            if crash:
                raise RuntimeError("steps crashed")
        with contextlib.redirect_stdout(io.StringIO()) as out:
            try:
                scenario.run_with_peer_logout(r, body)
            except RuntimeError:
                pass
        return r, out.getvalue()

    def test_logout_after_successful_run(self):
        r, out = self.go()
        self.assertEqual([("logout",)], r.helper_calls)
        self.assertIn("peer logout %s: ok" % THIRD, out)
        self.assertEqual([True] * 3, [row[1] for row in r.rows])

    def test_logout_after_middle_step_failure(self):
        r, out = self.go(fail="middle")
        self.assertEqual([("logout",)], r.helper_calls)
        self.assertEqual([True, False, True], [row[1] for row in r.rows])

    def test_logout_after_exception_in_steps(self):
        r, out = self.go(crash=True)
        self.assertEqual([("logout",)], r.helper_calls)

    def test_raising_logout_does_not_change_the_result(self):
        good, _ = self.go()
        r, out = self.go(effect=OSError("down"))
        self.assertEqual(good.rows, r.rows)
        self.assertIn("peer logout: OSError", out)
        bad, _ = self.go(fail="middle", effect=OSError("down"))
        self.assertEqual([True, False, True], [row[1] for row in bad.rows])


if __name__ == "__main__":
    unittest.main()
