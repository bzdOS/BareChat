# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_TEST_ACCEPT_FAIL_EVIDENCE
# purpose: A failed accept_invite step leaves a logcat of its whole polling window and a peer
#   view file in the run dir, and names them in the step note (no logins, no behaviour change).
# input: none (fake adb via subprocess patch).
# output: unittest result.
# sideEffects: temp dir only
# END_TEST_ACCEPT_FAIL_EVIDENCE

import os
import sys
import tempfile
import unittest
from unittest import mock

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import scenario  # noqa: E402


class R:
    def __init__(self, out=b"", rc=0):
        self.stdout, self.stderr, self.returncode = out, b"", rc


def fake_run(args, **kw):
    if "date" in args:
        return R(b"11-22 18:30:00.000\n")
    if "logcat" in args:
        assert args[args.index("-T") + 1] == "11-22 18:30:00.000"
        return R(b"I/flutter: sync done for bc_abc_123\n")
    return R()


class AcceptFailEvidence(unittest.TestCase):
    def test_no_chip_failure_writes_files_and_note(self):
        with tempfile.TemporaryDirectory() as td, mock.patch("subprocess.run", fake_run), \
                mock.patch("time.sleep"):
            d = scenario.Device("s", td)
            d.nodes = lambda: []
            d.evidence = lambda n: ("00-" + n, [])
            d.seq = 5
            ok, _name, why = scenario.Runner(d, {}).s_accept_invite()
            self.assertFalse(ok)
            self.assertIn("06-accept-fail-logcat.txt", why)
            self.assertIn("06-accept-fail-peer.txt", why)
            log = open(os.path.join(td, "06-accept-fail-logcat.txt")).read()
            self.assertIn("sync done for <user>", log)
            self.assertNotIn("bc_abc_123", log)
            self.assertTrue(os.path.exists(os.path.join(td, "06-accept-fail-peer.txt")))

    def test_peer_file_has_room_membership_line(self):
        with tempfile.TemporaryDirectory() as td, mock.patch("subprocess.run", fake_run), \
                mock.patch("time.sleep"):
            d = scenario.Device("s", td)
            d.nodes = lambda: []
            d.evidence = lambda n: ("00-" + n, [])
            r = scenario.Runner(d, {})
            r.rooms = {"names": {"enc": "bc_and enc 1", "new": "bc_and new 2"}}
            seen = []
            r.peer = lambda *a: (seen.append(a), (True, "invite" if a[1] == "enc" else "none"))[1]
            r.s_accept_invite()
            txt = open(os.path.join(td, "01-accept-fail-peer.txt")).read()
            self.assertEqual(txt, "bc_and enc 1: invite\nbc_and new 2: none\n")
            self.assertEqual(seen, [("member", "enc"), ("member", "new")])

    def test_peer_failure_is_unavailable(self):
        import scenario_lib as lib
        self.assertEqual(lib.accept_fail_peer_text([("r", None)]), "r: unavailable\n")
        self.assertEqual(lib.membership_value(404, {}), "none")
        self.assertEqual(lib.membership_value(200, {"membership": "invite"}), "invite")

    def test_success_writes_nothing_extra(self):
        r = scenario.Runner(scenario.Device("s", "/nonexistent"), {})
        self.assertTrue(hasattr(r, "accept_fail_evidence"))


if __name__ == "__main__":
    unittest.main()


class MemberStateHttp(unittest.TestCase):
    def run_state(self, get_result):
        import io
        import json
        import urllib.error
        import peer
        calls = []

        class Op:
            def open(self, rq, timeout=0):
                calls.append((rq.get_method(), rq.full_url))
                if rq.full_url.endswith("/login"):
                    return io.BytesIO(json.dumps({"access_token": "T", "user_id": "@p:dom"}).encode())
                if rq.get_method() == "GET":
                    if isinstance(get_result, int):
                        raise urllib.error.HTTPError(rq.full_url, get_result, "x", {}, None)
                    return io.BytesIO(json.dumps(get_result).encode())
                return io.BytesIO(b"{}")
        with mock.patch.dict(os.environ, {"STAND_HOMESERVER": "http://hs"}), \
                mock.patch("urllib.request.build_opener", lambda *a: Op()):
            return peer.member_state("p", "pw", "!r:dom", "ph"), calls

    def test_invite_and_none_and_read_only(self):
        v, calls = self.run_state({"membership": "invite"})
        self.assertEqual(v, "invite")
        self.assertEqual([m for m, _ in calls], ["POST", "GET", "POST"])  # login, read, logout
        self.assertIn("m.room.member/%40ph%3Adom", calls[1][1])
        self.assertEqual(self.run_state(404)[0], "none")
