# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# purpose: stand_prep.prune_accounts with a stubbed console: the password comes from the accounts file and
#   goes only to stdin (never argv, never the output), one-shot stores, failures become notes and never raise.
import os
import subprocess
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import stand_prep  # noqa: E402

PW = "pw-Sekret-9f3k"


class R:
    def __init__(self, rc=0, out="", err=""):
        self.returncode, self.stdout, self.stderr = rc, out, err


class Prep(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.acc = os.path.join(self.tmp.name, "accounts.env")
        with open(self.acc, "w") as f:
            f.write("u1=old\nu1=%s\nu2=%s2\n" % (PW, PW))
        self.bin = os.path.join(self.tmp.name, "bc_console")
        with open(self.bin, "w") as f:
            f.write("#!/bin/sh\ncat >/dev/null\necho \x27{\"ok\":true,\"deleted\":1,\"listed\":2}\x27\n")
        os.chmod(self.bin, 0o755)
        self.env = {"BC_CONSOLE_BIN": self.bin, "STAND_ACCOUNTS_FILE": self.acc,
                    "STAND_HOMESERVER": "http://hs.invalid/", "STAND_DEVICE_STALE_HOURS": "12"}

    def tearDown(self):
        self.tmp.cleanup()

    def test_calls_and_lines(self):
        seen = []

        def run(cmd, **kw):
            seen.append((cmd, kw))
            if cmd[1] == "prune-rooms":
                return R(0, '{"ok":true,"joined":174,"invited":2,"left":170,"forgotten":170,"failed":0}\n')
            return R(0, '{"ok":true,"deleted":22,"listed":23}\n')

        lines = stand_prep.prune_accounts(["u1", "u2"], ["a", "b"], self.env, run)
        self.assertEqual(lines, ["peer prune a: deleted 22 of 23 listed",
                                 "peer prune-rooms a: left 170 of 174 joined, 2 invites, 0 failed",
                                 "peer prune b: deleted 22 of 23 listed",
                                 "peer prune-rooms b: left 170 of 174 joined, 2 invites, 0 failed"])
        # devices first, rooms second, each account with the other as peer
        self.assertEqual([c[1:3] for c, _ in seen], [["prune-devices", "u1"], ["prune-rooms", "u1"], ["prune-devices", "u2"], ["prune-rooms", "u2"]])
        self.assertEqual(seen[0][0][4:], ["--older-than-hours", "12", "--logout-self"])
        self.assertEqual(seen[1][0][4:], ["--older-than-hours", "2", "--peer", "u2", "--logout-self"])
        self.assertEqual(seen[3][0][4:], ["--older-than-hours", "2", "--peer", "u1", "--logout-self"])
        for cmd, kw in seen:
            want = PW + ("2" if cmd[2] == "u2" else "")   # u1: the LAST line of the file; u2: its own
            self.assertEqual(kw["input"], want + "\n")    # on stdin
            self.assertNotIn(PW, " ".join(cmd))
            self.assertEqual(kw["env"]["BARECHAT_HS"], "http://hs.invalid")
        self.assertNotIn(PW, " ".join(lines))

    def _ages(self, env):
        seen = {}

        def run(cmd, **kw):
            seen[cmd[1]] = cmd[cmd.index("--older-than-hours") + 1]
            return R(0, '{"ok":true,"deleted":0,"listed":0,"joined":0,"invited":0,"left":0,"failed":0}\n')
        stand_prep.prune_accounts(["u1"], ["a"], env, run)
        return seen["prune-devices"], seen["prune-rooms"]

    def test_default_ages_devices_0_rooms_2(self):
        # devices: 0 = every device but the current login (the console never deletes the running
        # session); rooms keep their own age. STAND_DEVICE_STALE_HOURS is only an override.
        env = {k: v for k, v in self.env.items() if k != "STAND_DEVICE_STALE_HOURS"}
        self.assertEqual(self._ages(env), ("0", "2"))

    def test_device_age_override_is_kept(self):
        self.assertEqual(self._ages(dict(self.env, STAND_DEVICE_STALE_HOURS="7")), ("7", "2"))

    def test_room_and_device_ages_are_independent(self):
        self.assertEqual(self._ages(dict(self.env, STAND_ROOM_STALE_HOURS="5")), ("12", "5"))
        self.assertEqual(self._ages(dict(self.env, STAND_DEVICE_STALE_HOURS="7", STAND_ROOM_STALE_HOURS="9")), ("7", "9"))

    def test_garbage_ages_fall_back_to_defaults(self):
        for bad in ("", "x", "0", "-3"):
            env = dict(self.env, STAND_DEVICE_STALE_HOURS=bad, STAND_ROOM_STALE_HOURS=bad)
            self.assertEqual(self._ages(env), ("0", "2"), bad)

    def test_every_account_is_pruned_and_only_its_own_devices(self):
        # The naryad's contract: prune runs on EVERY account of the pair, and account A's call never
        # names B (B's devices are B's own prune). The console lists and deletes by the logged-in
        # session, so one call per account with 0 hours is "all of this account's devices but the
        # current login" - the assertion here is that both accounts are called, each as itself.
        seen = []

        def run(cmd, **kw):
            seen.append(cmd)
            return R(0, '{"ok":true,"deleted":2,"listed":3,"joined":0,"invited":0,"left":0,"failed":0}\n')

        stand_prep.prune_accounts(["u1", "u2"], ["a", "b"],
                                  {k: v for k, v in self.env.items() if k != "STAND_DEVICE_STALE_HOURS"}, run)
        dev = [c for c in seen if c[1] == "prune-devices"]
        self.assertEqual([c[2] for c in dev], ["u1", "u2"])  # both accounts, each its own call
        for c in dev:
            self.assertEqual(c[c.index("--older-than-hours") + 1], "0")
            self.assertIn("--logout-self", c)

    def test_failing_devices_do_not_stop_the_rooms_prune(self):
        def run(cmd, **kw):
            if cmd[1] == "prune-devices":
                return R(1, "", "uia refused for %s\n" % PW)
            return R(0, '{"ok":true,"joined":3,"invited":0,"left":1,"forgotten":1,"failed":0}\n')
        lines = stand_prep.prune_accounts(["u1"], None, self.env, run)
        self.assertEqual(len(lines), 2)
        self.assertIn("failed rc=1", lines[0])
        self.assertIn("left 1 of 3 joined", lines[1])
        self.assertNotIn(PW, " ".join(lines))

    def test_failing_rooms_is_a_note(self):
        def run(cmd, **kw):
            if cmd[1] == "prune-rooms":
                return R(2, "", "boom %s\n" % PW)
            return R(0, '{"ok":true,"deleted":0,"listed":1}\n')
        lines = stand_prep.prune_accounts(["u1"], ["a"], self.env, run)
        self.assertEqual(lines[0], "peer prune a: deleted 0 of 1 listed")
        self.assertIn("peer prune-rooms a: failed rc=2", lines[1])
        self.assertNotIn(PW, " ".join(lines))

    def test_raise_and_missing_pieces_never_propagate(self):
        def boom(c, **k):
            raise subprocess.TimeoutExpired("x", 1)
        self.assertEqual(stand_prep.prune_accounts(["u1"], ["a"], self.env, boom), ["peer prune a: TimeoutExpired", "peer prune-rooms a: TimeoutExpired"])
        self.assertIn("no password", stand_prep.prune_accounts(["nobody"], ["n"], self.env, boom)[0])
        self.assertIn("skipped", stand_prep.prune_accounts(["u1"], None, {}, boom)[0])

    def test_cli_labels_by_position_and_exits_zero(self):
        env = dict(os.environ, **self.env)
        r = subprocess.run([sys.executable, stand_prep.__file__, "prune", "u1", "u2"], env=env,
                           capture_output=True, text=True)
        self.assertEqual(r.returncode, 0)
        self.assertIn("peer prune account1: deleted 1 of 2 listed", r.stdout)
        self.assertNotIn("u1", r.stdout)
        self.assertNotIn(PW, r.stdout + r.stderr)


class PruneCli(Prep):
    # the CLI `prune` also ensures the key backup of the same accounts (12.12): no blocking recovery-key dialog at login

    def _run(self, calls):
        def run(cmd, **kw):
            calls.append(cmd[1])
            return R(0, '{"ok":true,"deleted":1,"listed":2,"joined":1,"invited":0,"left":1,"failed":0}\n')
        return run

    def test_prune_then_ensure_backup_for_every_account(self):
        calls = []
        lines = stand_prep.prune_cli_lines(["u1", "u2"], self.env, self._run(calls))
        self.assertEqual(calls.count("ensure-backup"), 2)
        self.assertLess(max(i for i, c in enumerate(calls) if c == "prune-rooms"), calls.index("ensure-backup"))
        self.assertIn("ensure-backup account1: ok", lines)
        self.assertIn("ensure-backup account2: ok", lines)
        self.assertTrue(any(l.startswith("peer prune account1") for l in lines))
        self.assertNotIn(PW, " ".join(lines))

    def test_switch_off_keeps_the_old_prune_only(self):
        calls = []
        stand_prep.prune_cli_lines(["u1"], dict(self.env, STAND_ENSURE_BACKUP="0"), self._run(calls))
        self.assertNotIn("ensure-backup", calls)
        self.assertIn("prune-devices", calls)

    def test_failed_backup_is_a_note_and_never_stops_the_prune(self):
        def run(cmd, **kw):
            if cmd[1] == "ensure-backup":
                return R(3, '{"ok":false,"error":"no"}\n')
            return R(0, '{"ok":true,"deleted":1,"listed":2}\n')
        lines = stand_prep.prune_cli_lines(["u1"], self.env, run)
        self.assertIn("ensure-backup account1: failed rc=3 no", lines)
        self.assertTrue(any(l.startswith("peer prune account1") for l in lines))

    def test_existing_backup_without_the_key_is_not_called_a_failure(self):
        def run(cmd, **kw):
            if cmd[1] == "ensure-backup":
                return R(0, '{"ok":false,"error":"needs_recovery_key"}\n')
            return R(0, '{"ok":true,"deleted":1,"listed":2}\n')
        lines = stand_prep.prune_cli_lines(["u1"], self.env, run)
        self.assertIn("ensure-backup account1: ok, a backup exists and the console holds no key", lines)
        self.assertFalse(any(l.startswith("ensure-backup") and "failed" in l for l in lines))

    def test_no_console_means_one_skip_note_and_no_backup_try(self):
        lines = stand_prep.prune_cli_lines(["u1"], {"STAND_ACCOUNTS_FILE": self.acc}, self._run([]))
        self.assertEqual(len(lines), 1)
        self.assertIn("skipped", lines[0])

    def test_raise_inside_ensure_never_propagates(self):
        def run(cmd, **kw):
            if cmd[1] == "ensure-backup":
                raise RuntimeError("boom")
            return R(0, '{"ok":true,"deleted":1,"listed":2}\n')
        lines = stand_prep.prune_cli_lines(["u1"], self.env, run)
        self.assertTrue(any(l.startswith("peer prune account1") for l in lines))

    def test_cli_runs_the_backup_too_and_exits_zero(self):
        env = dict(os.environ, **self.env)
        r = subprocess.run([sys.executable, stand_prep.__file__, "prune", "u1"], env=env, capture_output=True, text=True)
        self.assertEqual(r.returncode, 0)
        self.assertIn("ensure-backup account1: ok", r.stdout)
        self.assertNotIn(PW, r.stdout + r.stderr)


class EnsureBackup(Prep):
    def _run(self, rc=0, out='{"ok":true,"state":"created","key_written":true}\n', err="", leak=False):
        self.seen, self.keyfiles = [], []

        def run(cmd, **kw):
            self.seen.append((cmd, kw))
            if cmd[1] == "ensure-backup":
                kf = cmd[4]
                with open(kf, "w") as f:
                    f.write("EsTn-SECRET-KEY")
                os.chmod(kf, 0o600)
                self.keyfiles.append(kf)
                return R(rc, out.replace("@PW@", kw["input"].strip()), err)
            return R(0, '{"ok":true,"deleted":0,"listed":1}\n')
        return stand_prep.ensure_backup_accounts(["u1", "u2"], ["a", "b"], self.env, run)

    def test_ok(self):
        good, lines = self._run()
        self.assertTrue(good)
        self.assertEqual(lines, ["ensure-backup a: ok", "ensure-backup b: ok"])
        eb = [(c, kw) for c, kw in self.seen if c[1] == "ensure-backup"]
        self.assertEqual([c[2:4] for c, _ in eb], [["u1", "-"], ["u2", "-"]])
        for c, kw in eb:
            self.assertEqual(len(c), 5)
            self.assertNotIn(PW, " ".join(c))
            self.assertEqual(kw["input"], (PW if c[2] == "u1" else PW + "2") + "\n")
        for kf in self.keyfiles:
            self.assertFalse(os.path.exists(kf))
            self.assertFalse(os.path.exists(os.path.dirname(kf)))
        self.assertNotIn("EsTn-SECRET-KEY", "\n".join(lines))
        # the console's own device is cleaned with the usual prune after each account
        self.assertEqual([c[1] for c, _ in self.seen], ["ensure-backup", "prune-devices"] * 2)
        self.assertIn("--logout-self", self.seen[1][0])

    def test_failure(self):
        good, lines = self._run(rc=1, out='{"ok":false,"state":"error","error":"boom @PW@"}\n', err="x")
        self.assertFalse(good)
        self.assertEqual(lines[0], "ensure-backup a: failed rc=1 boom <pw>")
        for kf in self.keyfiles:
            self.assertFalse(os.path.exists(os.path.dirname(kf)))
        self.assertNotIn(PW, "\n".join(lines))
        self.assertNotIn("EsTn-SECRET-KEY", "\n".join(lines))

    def test_cli_exit_code(self):
        saved = dict(os.environ)
        os.environ.update(self.env)
        os.environ["BC_CONSOLE_BIN"] = self.bin  # stub prints ok:true without a state
        try:
            self.assertEqual(stand_prep.main(["stand_prep.py", "ensure-backup", "u1"]), 0)
            with open(self.bin, "w") as f:
                f.write("#!/bin/sh\ncat >/dev/null\necho '{\"ok\":false,\"error\":\"no\"}'; exit 3\n")
            self.assertEqual(stand_prep.main(["stand_prep.py", "ensure-backup", "u1"]), 1)
        finally:
            os.environ.clear(); os.environ.update(saved)


class ServerCheck(unittest.TestCase):
    """SKIP register_accounts class: server state, not the local file, decides SKIP vs register."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.acc = os.path.join(self.tmp.name, "accounts.env")
        with open(self.acc, "w") as f:
            f.write("u1=%s\nu2=%s2\n" % (PW, PW))  # u1=PW, u2=PW+"2", last line per user

    def tearDown(self):
        self.tmp.cleanup()

    def _accounts(self):
        accounts, err = stand_prep.read_accounts(self.acc)
        self.assertEqual(err, "")
        return accounts

    def test_present_login_ok_skips_register(self):
        calls = []

        def transport(base, path, payload):
            calls.append((path, payload))
            self.assertEqual(path, stand_prep.LOGIN_PATH)
            return 200, {"access_token": "tok"}

        res = stand_prep.ensure_accounts("http://hs", self._accounts(), transport)
        self.assertEqual(res["statuses"], {"u1": "present", "u2": "present"})
        self.assertEqual(res["registered"], [])
        self.assertTrue(res["all_present"])
        self.assertTrue(res["skip_registration"])
        self.assertEqual([p for p, _ in calls], [stand_prep.LOGIN_PATH, stand_prep.LOGIN_PATH])
        self.assertNotIn(PW, str(res))

    def test_present_invalid_password_403_is_existing_user(self):
        def transport(base, path, payload):
            return 403, {"errcode": "M_FORBIDDEN", "error": "Invalid password"}

        res = stand_prep.ensure_accounts("http://hs", self._accounts(), transport)
        self.assertEqual(set(res["present"]), {"u1", "u2"})
        self.assertEqual(res["registered"], [])
        self.assertEqual(res["errors"], [])
        self.assertTrue(res["skip_registration"])

    def test_absent_unknown_user_registers_with_dummy_auth(self):
        calls = []

        def transport(base, path, payload):
            calls.append((path, payload))
            if path == stand_prep.LOGIN_PATH:
                return 403, {"errcode": "M_FORBIDDEN", "error": "Unknown user"}
            self.assertEqual(path, stand_prep.REGISTER_PATH)
            self.assertEqual(payload["auth"], {"type": "m.login.dummy"})
            self.assertIn("username", payload)
            self.assertIn("password", payload)
            return 200, {"user_id": payload["username"], "access_token": "reg-tok"}

        res = stand_prep.ensure_accounts("http://hs", self._accounts(), transport)
        self.assertEqual(sorted(res["registered"]), ["u1", "u2"])
        self.assertEqual(res["statuses"], {"u1": "registered", "u2": "registered"})
        self.assertTrue(res["all_present"])
        self.assertFalse(res["skip_registration"])  # it registered: the old 'nothing registered' SKIP was wrong
        paths = [p for p, _ in calls]
        self.assertEqual(paths.count(stand_prep.LOGIN_PATH), 2)
        self.assertEqual(paths.count(stand_prep.REGISTER_PATH), 2)
        bodies = [b for p, b in calls if p == stand_prep.REGISTER_PATH]
        self.assertEqual({b["username"] for b in bodies}, {"u1", "u2"})
        self.assertEqual({b["password"] for b in bodies}, {PW, PW + "2"})
        self.assertNotIn(PW, str(res))  # passwords travel in the POST body only, never the result

    def test_absent_then_register_in_use_is_present(self):
        def transport(base, path, payload):
            if path == stand_prep.LOGIN_PATH:
                return 403, {"error": "Unknown user"}
            return 400, {"errcode": "M_USER_IN_USE", "error": "User ID taken"}

        res = stand_prep.ensure_accounts("http://hs", self._accounts(), transport)
        self.assertEqual(res["statuses"], {"u1": "present", "u2": "present"})
        self.assertEqual(res["errors"], [])
        self.assertTrue(res["all_present"])

    def test_probe_error_does_not_register_or_false_skip(self):
        reg_calls = []

        def transport(base, path, payload):
            if path == stand_prep.REGISTER_PATH:
                reg_calls.append(payload)
            return 503, {}

        res = stand_prep.ensure_accounts("http://hs", self._accounts(), transport)
        self.assertEqual(reg_calls, [])  # outage is not 'absent': never register blindly
        self.assertFalse(res["all_present"])
        self.assertFalse(res["skip_registration"])
        self.assertTrue(res["errors"])
        self.assertEqual(set(res["statuses"].values()), {"error"})

    def test_invalid_accounts_file_is_prep_error_without_calls(self):
        calls = []

        def transport(base, path, payload):
            calls.append(path)
            return 200, {}

        missing = os.path.join(self.tmp.name, "does-not-exist.env")
        res = stand_prep.ensure_accounts_file("http://hs", missing, transport)
        self.assertFalse(res["ok"])
        self.assertTrue(res["load_error"])
        self.assertEqual(calls, [])
        self.assertFalse(res["skip_registration"])

        empty = os.path.join(self.tmp.name, "empty.env")
        with open(empty, "w") as f:
            f.write("# only a comment\n\n")
        res2 = stand_prep.ensure_accounts_file("http://hs", empty, transport)
        self.assertFalse(res2["ok"])
        self.assertEqual(calls, [])
        self.assertIn("accounts", res2["errors"][0])


if __name__ == "__main__":
    unittest.main()
