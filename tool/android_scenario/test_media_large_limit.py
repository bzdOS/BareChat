# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_TEST_MEDIA_LARGE_LIMIT
# purpose: the large file fixture is min(LARGE_SIZE, server m.upload.size). peer.upload_limit reads the
#   limit from a fake HTTP (login, GET /_matrix/media/v3/config, logout); media_fixtures.large_plan turns
#   the peer's answer into a size and a step reason; both large steps build the clamped fixture.
#   No stand, no console, no real 100 MiB file.
# END_TEST_MEDIA_LARGE_LIMIT

import json
import os
import sys
import tempfile
import unittest
from unittest import mock

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import media_fixtures as mf  # noqa: E402
import peer  # noqa: E402


def fake_http(cfg_status=200, cfg=None, login_status=200):
    calls = []

    def call(method, path, body=None, token=None):
        calls.append((method, path, token))
        if path.endswith("/login"):
            return login_status, ({"access_token": "tok"} if login_status == 200 else {})
        if path.endswith("/logout"):
            return 200, {}
        return cfg_status, cfg or {}
    return call, calls


class UploadLimit(unittest.TestCase):
    def test_reads_limit_with_own_token_and_logs_out(self):
        call, calls = fake_http(cfg={"m.upload.size": 52428800})
        self.assertEqual(peer.upload_limit("@p:x", "pw", call), {"ok": True, "limit": 52428800})
        self.assertEqual([c[1] for c in calls], ["/_matrix/client/v3/login", "/_matrix/media/v3/config",
                                                 "/_matrix/client/v3/logout"])
        self.assertEqual(calls[1][2], "tok")

    def test_no_limit_stated_is_none(self):
        call, _ = fake_http(cfg={})
        self.assertEqual(peer.upload_limit("@p:x", "pw", call), {"ok": True, "limit": None})

    def test_http_error_is_not_ok(self):
        call, _ = fake_http(cfg_status=500)
        r = peer.upload_limit("@p:x", "pw", call)
        self.assertFalse(r["ok"])
        self.assertIn("500", r["error"])

    def test_login_failure_is_not_ok(self):
        call, _ = fake_http(login_status=403)
        self.assertFalse(peer.upload_limit("@p:x", "pw", call)["ok"])


class Runner:
    def __init__(self, answer):
        self.answer, self.calls = answer, []

    def peer_full(self, *a, **kw):
        self.calls.append(a)
        return self.answer


def limit_runner(limit):
    return Runner((True, json.dumps({"ok": True, "limit": limit})))


class LargePlan(unittest.TestCase):
    def test_limit_below_large_size_clamps(self):
        size, why = mf.large_plan(limit_runner(52428800))
        self.assertEqual(size, 52428800)
        self.assertIn("size 52428800 = server limit 52428800", why)

    def test_limit_above_large_size_keeps_large_size(self):
        size, why = mf.large_plan(limit_runner(mf.LARGE_SIZE * 2))
        self.assertEqual(size, mf.LARGE_SIZE)
        self.assertIn(str(mf.LARGE_SIZE * 2), why)

    def test_no_limit_stated(self):
        size, why = mf.large_plan(limit_runner(None))
        self.assertEqual(size, mf.LARGE_SIZE)
        self.assertIn("no upload limit", why)

    def test_unreadable_limit_uses_large_size_and_says_unknown(self):
        for ans in ((False, json.dumps({"ok": False, "error": "media config http 500"})), (False, ""),
                    (True, "garbage")):
            size, why = mf.large_plan(Runner(ans))
            self.assertEqual(size, mf.LARGE_SIZE)
            self.assertIn("unknown", why)

    def test_asked_once_per_run(self):
        r = limit_runner(1000)
        mf.large_plan(r)
        mf.large_plan(r)
        self.assertEqual(r.calls, [("uploadlimit",)])


class FixtureSize(unittest.TestCase):
    def test_make_fixture_writes_requested_size(self):
        with tempfile.TemporaryDirectory() as d:
            fx = mf.make_fixture("file_large", d, size=2500)
            self.assertEqual(os.path.getsize(fx["path"]), 2500)

    def test_step_recv_sends_clamped_file_and_names_limit(self):
        sent = []

        class Dev:
            outdir = tempfile.mkdtemp()

            def nodes(self):
                return []

            def wait_for(self, pred, s):
                return []

            def evidence(self, n):
                return n, []

        class R(Runner):
            dev = Dev()
            peer_env = {"BC_CONSOLE_BIN": "/x"}

            def peer_full(self, *a, **kw):
                if a[0] == "uploadlimit":
                    return True, json.dumps({"ok": True, "limit": 3000})
                sent.append((a, os.path.getsize(a[2])))
                return True, json.dumps({"ok": True})
        r = R(None)
        with mock.patch.object(mf, "console_has_send_file", lambda b: True), \
                mock.patch.object(mf, "_marker_count", lambda n, k: 0):
            ok, _, why = mf.step_recv(r, "file_large")
        self.assertEqual([s[1] for s in sent], [3000])
        self.assertFalse(ok)  # the fake screen shows no bubble; the point here is the size sent

    def test_step_send_builds_clamped_file(self):
        made = []
        orig = mf.make_fixture

        def spy(k, outdir, name=None, size=None):
            f = orig(k, outdir, name, size)
            made.append(os.path.getsize(f["path"]))
            return f

        class Dev:
            outdir = tempfile.mkdtemp()
            calls = []

            def adb(self, *a, **kw):
                raise RuntimeError("stop after the fixture is built")

        class R(Runner):
            dev = Dev()
            stamp = "1"
            rooms = {"names": {"enc": "RoomX"}}
            peer_env = {"BC_CONSOLE_BIN": "/x"}

            def peer_full(self, *a, **kw):
                return True, json.dumps({"ok": True, "limit": 3000})
        with mock.patch.object(mf, "console_has_send_file", lambda b: True), \
                mock.patch.object(mf, "make_fixture", spy):
            try:
                mf.step_send(R(None), "file_large")
            except Exception:
                pass
        self.assertEqual(made, [3000])


if __name__ == "__main__":
    unittest.main()
