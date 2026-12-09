# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_TEST_PEER_SETUP_SYNC
# purpose: peer setup syncs the peer right after login (uploads its device keys) and
#   before creating the encrypted room; the bc_and rooms of past runs are pruned
#   first (kick the phone and third users, leave) — hygiene, never fatal; a queued
#   reply is flushed and confirmed.
# input: none. output: unittest result. sideEffects: temp dir only; console is faked.
# END_TEST_PEER_SETUP_SYNC

import contextlib
import io
import os
import sys
import tempfile
import unittest
from unittest import mock

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import peer  # noqa: E402
import peer_core  # noqa: E402
import scenario_lib as lib  # noqa: E402

PEER = lib.full_name("peer")
PHONE = lib.full_name("phone")


class Fake:
    def __init__(self, fail=(), replies=None):
        self.calls, self.fail, self.replies = [], set(fail), replies or {}

    def __call__(self, user, pw, args, store):
        self.calls.append(args[0])
        if args[0] in self.fail:
            return {"ok": False, "error": "boom"}
        if args[0] in self.replies:
            return self.replies[args[0]]
        return {"ok": True, "session": {"user_id": "@%s:srv" % PEER}, "room_id": "!r:srv"}


def run(fake, argv, prune=None):
    d = tempfile.mkdtemp()
    with mock.patch.dict(os.environ, {"SCENARIO_DIR": d}), \
            mock.patch.object(peer, "console", fake), \
            mock.patch.object(peer, "prune_created_rooms", prune if prune is not None else mock.Mock(return_value=(0, 0))), \
            mock.patch.object(peer, "accounts", lambda: {PEER: "x", PHONE: "y"}), \
            contextlib.redirect_stdout(io.StringIO()) as out:
        if argv[0] == "reply":
            with open(os.path.join(d, "rooms.json"), "w") as f:
                f.write('{"enc": "!r:srv"}')
        rc = peer.main(argv)
    return rc, out.getvalue()


class Setup(unittest.TestCase):
    def test_sync_between_login_and_create(self):
        f = Fake()
        rc, _ = run(f, ["setup"])
        self.assertEqual(0, rc)
        self.assertEqual(["login", "sync", "create-room", "invite"], f.calls)

    def test_sync_failure_fails_setup(self):
        f = Fake(fail=["sync"])
        rc, out = run(f, ["setup"])
        self.assertEqual(1, rc)
        self.assertIn("sync", out)
        self.assertNotIn("create-room", f.calls)

    def test_setup_reports_prune_summary(self):
        f = Fake()
        pr = mock.Mock(return_value=(3, 1))
        rc, out = run(f, ["setup"], prune=pr)
        self.assertEqual(0, rc)
        self.assertIn("peer setup prune rooms=3 failed=1", out)
        pr.assert_called_once_with(PEER, "x", "srv", [], (PHONE, ""))
        self.assertEqual(["login", "sync", "create-room", "invite"], f.calls)

    def test_prune_failure_does_not_fail_setup(self):
        f = Fake()
        rc, out = run(f, ["setup"],
                      prune=mock.Mock(side_effect=RuntimeError("prune failed: Boom")))
        self.assertEqual(0, rc)
        self.assertIn("peer setup prune failed:", out)
        self.assertIn("create-room", f.calls)


def fake_call(sync_rooms):
    calls = []

    def call(method, path, body=None, token=None):
        calls.append((method, path, body))
        if method == "POST" and path == "/login":
            return {"access_token": "t"}
        if method == "GET" and path == "/sync":
            return {"rooms": {"join": sync_rooms}}
        if method == "POST" and "/kick" in path:
            if body.get("user_id") == "@phone:srv" and "boom" in path:
                raise OSError("boom")
            return {}
        return {}

    return call, calls


class PruneRooms(unittest.TestCase):
    def test_kicks_targets_and_leaves_only_bc_and_rooms(self):
        call, calls = fake_call({
            "!a:srv": {"state": {"events": [{"type": "m.room.name", "content": {"name": "bc_and enc 010203"}}]}},
            "!b:srv": {"state": {"events": [{"type": "m.room.name", "content": {"name": "team room"}}]}},
            "!c:srv": {"state": {"events": [{"type": "m.room.name", "content": {"name": "bc_and new 010204"}}]}},
        })
        pruned, failed = peer.prune_created_rooms("peer", "pw", "srv", ["!c:srv"],
                                                  ("phone", "third"), call=call)
        self.assertEqual((1, 0), (pruned, failed))
        kicked = [b["user_id"] for (m, p, b) in calls if "/kick" in p]
        self.assertEqual(["@phone:srv", "@third:srv"], kicked)
        left = [p for (m, p, b) in calls if "/leave" in p]
        self.assertEqual(["/rooms/%21a%3Asrv/leave"], left)

    def test_kick_failure_counts_room_failed_but_still_leaves(self):
        call, calls = fake_call({
            "!boom:srv": {"state": {"events": [{"type": "m.room.name", "content": {"name": "bc_and enc 010203"}}]}},
        })
        pruned, failed = peer.prune_created_rooms("peer", "pw", "srv", [],
                                                  ("phone",), call=call)
        self.assertEqual((0, 1), (pruned, failed))
        self.assertTrue(any("/leave" in p for (m, p, b) in calls))


class Reply(unittest.TestCase):
    def test_queued_is_flushed_and_reports_real_id(self):
        f = Fake(replies={"send": {"ok": True, "queued": True, "local_id": "t"},
                          "timeline": {"ok": True, "events": [
                              {"sender": "@%s:srv" % PEER, "body": "hi", "event_id": "$e1"}]}})
        rc, out = run(f, ["reply", "enc", "hi"])
        self.assertEqual(0, rc)
        self.assertEqual(["send", "timeline"], f.calls)
        self.assertIn("event_id=$e1", out)

    def test_queued_unconfirmed_fails(self):
        with mock.patch.object(peer_core, "FLUSH_SECS", 0):
            self._queued_unconfirmed_fails()

    def _queued_unconfirmed_fails(self):
        f = Fake(replies={"send": {"ok": True, "queued": True}, "timeline": {"ok": True, "events": []}})
        rc, out = run(f, ["reply", "enc", "hi"])
        self.assertEqual(1, rc)
        self.assertIn("queued, not confirmed", out)

    def test_queued_flush_polls_until_event_id_appears(self):
        # The first timeline call (fresh encrypted room: key share, OTK claim) still shows
        # the message unsent; a later call shows it with its server id.
        mine = {"sender": "@%s:srv" % PEER, "body": "hi", "event_id": "$e1"}
        local = dict(mine, event_id="")
        tls = [{"ok": True, "events": [local]}, {"ok": True, "events": [local]}, {"ok": True, "events": [mine]}]
        calls = []

        def fake(user, pw, args, store):
            calls.append(args[0])
            if args[0] == "send":
                return {"ok": True, "queued": True, "local_id": "t"}
            return tls.pop(0)

        # t_send=0, flush start=1, two misses each check the deadline (2, 3), the hit does not, end=30
        clock = iter([0, 1, 2, 3, 30])
        with mock.patch.object(peer, "time") as tm:
            tm.time.side_effect = lambda: next(clock)
            rc, out = run(fake, ["reply", "enc", "hi"])
        self.assertEqual(0, rc)
        self.assertEqual(["send", "timeline", "timeline", "timeline"], calls)
        self.assertIn("peer reply ok room=enc event_id=$e1 queued=1 confirmed_after=30.0s flushes=3", out)

    def test_queued_flush_budget_is_bounded(self):
        calls = []

        def fake(user, pw, args, store):
            calls.append(args[0])
            return {"ok": True, "queued": True} if args[0] == "send" else {"ok": True, "events": []}

        # t_send=0, flush start=1, then expiry checks 2 (miss) and 100 (expired), end=101
        clock = iter([0, 1, 2, 100, 101])
        with mock.patch.object(peer, "time") as tm:
            tm.time.side_effect = lambda: next(clock)
            rc, out = run(fake, ["reply", "enc", "hi"])
        self.assertEqual(1, rc)
        self.assertIn("queued, not confirmed queued=1 waited=101.0s flushes=2", out)
        self.assertEqual(2, calls.count("timeline"))

    def test_sent_needs_no_flush(self):
        f = Fake(replies={"send": {"ok": True, "event_id": "$s"}})
        rc, out = run(f, ["reply", "enc", "hi"])
        self.assertEqual((0, ["send"]), (rc, f.calls))


if __name__ == "__main__":
    unittest.main()
