# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_TEST_NEW_DEVICE
# purpose: offline checks of the new-device driver with a fake console.
# input: none. output: unittest result. sideEffects: temp dir only; no network.
# END_TEST_NEW_DEVICE

import contextlib
import json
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

    def go(self, fake, variant, *extra):
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            rc = nd.main([self.out, "--variant", variant, *extra], call=fake)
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


KEY = "EsTc-recovery-KEY-0123"


class HistFake(Fake):
    """Console double for the history variant: m_hist is unreadable on the new
    store until recover-backup has run there (unless restore_works is False)."""

    def __init__(self, restore_works=True, state="created", leak_key_in_error=False, ens_error="", kw_reset_fails=False, **kw):
        Fake.__init__(self, **kw)
        self.ens_error = ens_error
        self.restore_works, self.state, self.leak = restore_works, state, leak_key_in_error
        self.restored = set()
        self.keyfile = None
        self.reset_fails = kw_reset_fails

    def __call__(self, ident, store, args):
        op = args[0]
        if op == "ensure-backup":
            self.calls.append((ident.label, store, op))
            if self.state == "created":
                with open(args[1], "w") as f:
                    f.write(KEY)
                os.chmod(args[1], 0o600)
                self.keyfile = args[1]
            r = {"ok": self.state in ("created", "enabled"), "state": self.state}
            if self.ens_error:
                r["error"] = self.ens_error
            return r
        if op == "reset-backup":
            self.calls.append((ident.label, store, op))
            if self.reset_fails:
                return {"ok": False, "state": "error", "error_kind": "delete_old_backup"}
            with open(args[1], "w") as f:
                f.write(KEY)
            os.chmod(args[1], 0o600)
            self.keyfile = args[1]
            self.state = "created"
            return {"ok": True, "state": "created", "key_written": True}
        if op == "recover-backup":
            self.calls.append((ident.label, store, op))
            assert args[1].startswith("@"), "key must be passed as @file"
            if not self.restore_works:
                return {"ok": False, "error": "bad key " + KEY if self.leak else "boom"}
            self.restored.add(store)
            return {"ok": True}
        if op == "timeline" and store.endswith("B2") and store not in self.restored:
            self.calls.append((ident.label, store, op))
            return {"ok": True, "events": [{"body": b, "event_id": e} for b, (e, _) in self.msgs.items()
                                           if not b.endswith("m_hist")]}
        if op == "timeline" and store.endswith("B2") and not self.restore_works:
            self.calls.append((ident.label, store, op))
            return {"ok": True, "events": []}
        return Fake.__call__(self, ident, store, args)


class H(T):
    def blob(self, out):
        for root, _, files in os.walk(self.out):
            for n in files:
                if "stores" not in root:
                    out += open(os.path.join(root, n)).read() if not n.startswith("recovery-key") else ""
        return out

    def test_history_passes_when_restore_decrypts(self):
        f = HistFake()
        rc, out = self.go(f, "history")
        self.assertEqual(rc, 0, out)
        rows = {r["direction"]: r for r in json.load(open(os.path.join(self.out, "results.json")))}
        base = rows["m_hist on B2 before restore (baseline)"]
        after = rows["m_hist on B2 after restore"]
        self.assertFalse(base["decrypted"]); self.assertFalse(base["required"])
        self.assertTrue(after["decrypted"]); self.assertTrue(after["required"])
        self.assertIn("PASS", out)

    def test_history_fails_when_restore_does_not_decrypt(self):
        class Silent(HistFake):
            def __call__(s, ident, store, args):
                if args[0] == "recover-backup":  # reports ok but changes nothing
                    s.calls.append((ident.label, store, "recover-backup"))
                    return {"ok": True}
                return HistFake.__call__(s, ident, store, args)
        rc, out = self.go(Silent(), "history")
        self.assertEqual(rc, 1)
        self.assertIn("FAIL", out)

    def test_history_fails_when_restore_errors(self):
        rc, out = self.go(HistFake(restore_works=False), "history")
        self.assertEqual(rc, 1)

    def test_history_fails_without_a_key(self):
        rc, _ = self.go(HistFake(state="enabled"), "history")
        self.assertEqual(rc, 1)

    def results_blob(self):
        blob = ""
        for n in ("log.txt", "results.tsv", "results.json"):
            blob += open(os.path.join(self.out, n)).read()
        return blob

    def test_ensure_backup_error_text_is_recorded_and_scrubbed(self):
        err = "BackupExistsOnServer for be_user_ab12 pw %s key %s" % (PW, KEY)
        f = HistFake(state="error", ens_error=err)
        kf = os.path.join(self.d, "kf")
        open(kf, "w").write(KEY)
        with mock.patch.dict(os.environ, {"E2EE_B_RECOVERY_KEY_FILE": kf}):
            rc, out = self.go(f, "history")
        self.assertEqual(rc, 1)
        for n in ("log.txt", "results.tsv", "results.json"):
            self.assertIn("BackupExistsOnServer", open(os.path.join(self.out, n)).read(), n)
        blob = self.results_blob()
        for s in (PW, KEY, "be_user_ab12", "alicelocal", "boblocal"):
            self.assertNotIn(s, blob)
        self.assertIn("<L>", blob)

    def test_needs_recovery_key_is_told_apart_from_an_error(self):
        rc, _ = self.go(HistFake(state="needs_recovery_key"), "history")
        self.assertEqual(rc, 1)
        blob = self.results_blob()
        self.assertIn("E2EE_B_RECOVERY_KEY_FILE", blob)
        self.assertNotIn("no recovery key", blob)

    def test_needs_recovery_key_with_key_file_restores_on_b1_first(self):
        kf = os.path.join(self.d, "kf")
        open(kf, "w").write(KEY)
        f = HistFake(state="needs_recovery_key")
        with mock.patch.dict(os.environ, {"E2EE_B_RECOVERY_KEY_FILE": kf}):
            rc, _ = self.go(f, "history")
        self.assertEqual(rc, 0)
        ops = [(c[1], c[2]) for c in f.calls]
        self.assertLess(ops.index(("history-B1", "recover-backup")), ops.index(("history-A", "send")))

    def test_lost_backup_flag_resets_then_runs_the_normal_flow(self):
        f = HistFake(state="needs_recovery_key")
        with mock.patch.dict(os.environ, {"E2EE_B_RECOVERY_KEY_FILE": ""}):
            rc, out = self.go(f, "history", "--reset-lost-backup")
        self.assertEqual(rc, 0, out)
        ops = [(c[1], c[2]) for c in f.calls]
        self.assertLess(ops.index(("history-B1", "ensure-backup")), ops.index(("history-B1", "reset-backup")))
        self.assertLess(ops.index(("history-B1", "reset-backup")), ops.index(("history-A", "send")))
        self.assertIn(("history-B2", "recover-backup"), ops)
        self.assertNotIn(("history-B1", "recover-backup"), ops)
        blob = self.results_blob()
        self.assertNotIn(KEY, blob)
        self.assertEqual(os.stat(f.keyfile).st_mode & 0o777, 0o600)

    def test_without_the_flag_nothing_is_reset(self):
        f = HistFake(state="needs_recovery_key")
        with mock.patch.dict(os.environ, {"E2EE_B_RECOVERY_KEY_FILE": ""}):
            rc, _ = self.go(f, "history")
        self.assertEqual(rc, 1)
        self.assertNotIn("reset-backup", [c[2] for c in f.calls])

    def test_flag_does_not_reset_when_a_key_file_is_given_or_backup_is_fine(self):
        kf = os.path.join(self.d, "kf")
        open(kf, "w").write(KEY)
        f = HistFake(state="needs_recovery_key")
        with mock.patch.dict(os.environ, {"E2EE_B_RECOVERY_KEY_FILE": kf}):
            self.assertEqual(self.go(f, "history", "--reset-lost-backup")[0], 0)
        self.assertNotIn("reset-backup", [c[2] for c in f.calls])
        f2 = HistFake(state="created")
        self.assertEqual(self.go(f2, "history", "--reset-lost-backup")[0], 0)
        self.assertNotIn("reset-backup", [c[2] for c in f2.calls])

    def test_failed_reset_is_a_setup_failure(self):
        f = HistFake(state="needs_recovery_key", kw_reset_fails=True)
        with mock.patch.dict(os.environ, {"E2EE_B_RECOVERY_KEY_FILE": ""}):
            rc, _ = self.go(f, "history", "--reset-lost-backup")
        self.assertEqual(rc, 1)
        self.assertIn("reset of the lost backup failed", self.results_blob())
        self.assertNotIn("send", [c[2] for c in f.calls if c[0] == "A"][1:])

    def test_history_existing_backup_uses_optional_key_file(self):
        kf = os.path.join(self.d, "kf")
        open(kf, "w").write(KEY)
        with mock.patch.dict(os.environ, {"E2EE_B_RECOVERY_KEY_FILE": kf}):
            rc, _ = self.go(HistFake(state="enabled"), "history")
        self.assertEqual(rc, 0)

    def test_history_step_order(self):
        f = HistFake()
        self.assertEqual(self.go(f, "history")[0], 0)
        ops = [(c[0], c[1], c[2]) for c in f.calls]
        idx = lambda x: ops.index(x)
        ens = idx(("B", "history-B1", "ensure-backup"))
        snd = idx(("A", "history-A", "send"))
        new = idx(("B", "history-B2", "login"))
        rd1 = ops.index(("B", "history-B2", "timeline"))
        rec = idx(("B", "history-B2", "recover-backup"))
        rd2 = len(ops) - 1 - ops[::-1].index(("B", "history-B2", "timeline"))
        self.assertTrue(ens < snd < new < rd1 < rec < rd2, ops)

    def test_history_key_never_in_outputs_and_file_is_600(self):
        for leak in (False, True):
            f = HistFake(restore_works=not leak, leak_key_in_error=leak)
            rc, out = self.go(f, "history")
            self.assertEqual(rc, 1 if leak else 0)
            blob = self.blob(out)
            self.assertNotIn(KEY, blob)
            self.assertNotIn(PW, blob)
            self.assertEqual(os.stat(f.keyfile).st_mode & 0o777, 0o600)
            self.assertTrue(f.keyfile.startswith(self.out))
        self.assertIn("restore failed", blob)

    def test_both_does_not_run_history(self):
        f = HistFake()
        self.go(f, "both")
        self.assertNotIn("ensure-backup", [c[2] for c in f.calls])


if __name__ == "__main__":
    unittest.main()
