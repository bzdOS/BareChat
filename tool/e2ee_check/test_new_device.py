# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_TEST_NEW_DEVICE
# purpose: offline checks of the new-device driver with a fake console.
# input: none. output: unittest result. sideEffects: temp dir only; no network.
# END_TEST_NEW_DEVICE

import contextlib
import io
import os
import sys
import tempfile
import unittest
from unittest import mock

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import new_device as nd  # noqa: E402

USER_A, USER_B, PW = "@alicelocal:srv", "@boblocal:srv", "hunter2-secret"


class Fake:
    def __init__(self, blind=(), same_device=False):
        self.calls, self.blind, self.same = [], set(blind), same_device
        self.msgs = {}
        self.n = 0

    def __call__(self, ident, store, args):
        self.calls.append((ident.label, store, args[0]))
        op = args[0]
        if op == "login":
            dev = "DEV1" if (self.same or store.endswith("B1")) else "DEV2"
            return {"ok": True, "session": {"user_id": USER_B if ident.label == "B" else USER_A,
                                            "device_id": dev if ident.label == "B" else "DA"}}
        if op == "create-room":
            return {"ok": True, "room_id": "!r:srv"}
        if op == "send":
            self.n += 1
            self.msgs[args[2]] = ("$e%d" % self.n, ident.label)
            return {"ok": True, "event_id": "$e%d" % self.n}
        if op == "timeline":
            evs = [{"body": b, "event_id": e} for b, (e, s) in self.msgs.items()
                   if (ident.label, store.split("-", 1)[1]) not in self.blind
                   and not (store.endswith("B2") and b.endswith("m1"))]
            return {"ok": True, "events": evs}
        return {"ok": True}


class T(unittest.TestCase):
    def setUp(self):
        self.d = tempfile.mkdtemp()
        pw = os.path.join(self.d, "pw")
        open(pw, "w").write(PW)
        self.env = mock.patch.dict(os.environ, {
            "E2EE_A_USER": USER_A, "E2EE_A_PASSWORD_FILE": pw, "E2EE_B_USER": USER_B,
            "E2EE_B_PASSWORD_FILE": pw, "BARECHAT_HS": "http://hs.invalid", "BC_CONSOLE_BIN": "x"})
        self.env.start()
        self.addCleanup(self.env.stop)
        self.out = os.path.join(self.d, "out")

    def go(self, fake, variant):
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            rc = nd.main([self.out, "--variant", variant], call=fake)
        return rc, buf.getvalue()

    def test_order_sync(self):
        f = Fake()
        self.assertEqual(self.go(f, "sync")[0], 0)
        login2 = f.calls.index(("B", "sync-B2", "login"))
        after = f.calls[login2:]
        self.assertEqual([c[2] for c in after][:4], ["login", "sync", "sync", "send"])
        self.assertEqual(after[2][0], "A")  # A syncs before m2

    def test_order_nosync(self):
        f = Fake()
        self.assertEqual(self.go(f, "nosync")[0], 0)
        after = f.calls[f.calls.index(("B", "nosync-B2", "login")):]
        self.assertEqual([c[2] for c in after][:3], ["login", "sync", "send"])
        self.assertEqual(after[2][:2], ("A", "nosync-A"))

    def test_fresh_store_for_new_device(self):
        f = Fake()
        self.go(f, "sync")
        b = {c[1] for c in f.calls if c[0] == "B"}
        self.assertEqual(b, {"sync-B1", "sync-B2"})

    def test_refuses_without_env(self):
        with mock.patch.dict(os.environ):
            del os.environ["E2EE_B_USER"]
            f = Fake()
            rc, _ = self.go(f, "both")
        self.assertEqual(rc, 2)
        self.assertEqual(f.calls, [])

    def test_required_failure_nonzero(self):
        rc, out = self.go(Fake(blind=[("B", "B2")]), "sync")
        self.assertEqual(rc, 1)
        self.assertIn("FAIL", out)

    def test_same_device_is_failure(self):
        self.assertEqual(self.go(Fake(same_device=True), "sync")[0], 1)

    def test_history_probe_does_not_fail(self):
        f = Fake()
        rc, _ = self.go(f, "sync")
        self.assertEqual(rc, 0)
        rows = open(os.path.join(self.out, "results.tsv")).read()
        self.assertIn("history m1", rows)
        # and when B2 does read history, still passes
        class Open(Fake):
            def __call__(s, ident, store, args):
                if args[0] == "timeline":
                    return {"ok": True, "events": [{"body": b, "event_id": e} for b, (e, _) in s.msgs.items()]}
                return Fake.__call__(s, ident, store, args)
        self.assertEqual(self.go(Open(), "sync")[0], 0)

    def test_no_secret_in_outputs(self):
        rc, out = self.go(Fake(), "both")
        blob = out
        for root, _, files in os.walk(self.out):
            for n in files:
                blob += open(os.path.join(root, n)).read()
        for s in (PW, "alicelocal", "boblocal"):
            self.assertNotIn(s, blob)


if __name__ == "__main__":
    unittest.main()
