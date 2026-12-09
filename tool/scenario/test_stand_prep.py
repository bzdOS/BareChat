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
        self.assertEqual(seen[1][0][4:], ["--older-than-hours", "12", "--peer", "u2", "--logout-self"])
        self.assertEqual(seen[3][0][4:], ["--older-than-hours", "12", "--peer", "u1", "--logout-self"])
        for cmd, kw in seen:
            want = PW + ("2" if cmd[2] == "u2" else "")   # u1: the LAST line of the file; u2: its own
            self.assertEqual(kw["input"], want + "\n")    # on stdin
            self.assertNotIn(PW, " ".join(cmd))
            self.assertEqual(kw["env"]["BARECHAT_HS"], "http://hs.invalid")
        self.assertNotIn(PW, " ".join(lines))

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


if __name__ == "__main__":
    unittest.main()
