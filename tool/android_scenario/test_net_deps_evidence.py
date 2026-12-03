# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_TEST_NET_DEPS_EVIDENCE
# purpose: The net step after the restore is skipped when the encrypted message in the same
#   direction already failed (the network is not the cause); a failing net step saves the app
#   log from its start (kind net-<step>) and names the file; a passing one saves nothing.
# input: none (fake device). output: unittest result. sideEffects: temp dir only
# END_TEST_NET_DEPS_EVIDENCE

import os
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import scenario  # noqa: E402
import scenario_lib as lib  # noqa: E402

NET_STEPS = ["net_cut", "net_offline_peer_message", "net_restore",
             "net_peer_message_after_restore", "net_phone_message_after_restore"]


class FakeDev:
    def __init__(self, outdir="."):
        self.outdir, self.seq, self.made, self.saved = outdir, 0, [], []

    def adb(self, *args):
        return "12-01 10:00:00.000\n" if "date" in args else ""

    def save_accept_logcat(self, since, kind="accept"):
        self.seq += 1
        self.saved.append((since, kind))
        self.made.append("%02d-%s-logcat.txt" % (self.seq, kind))


def run_table(failed):
    r = scenario.Runner(FakeDev(), {})
    ran, rows = [], []
    lib.run_plan(r.plan(), lambda name, fn: (ran.append(name), name not in failed)[1],
                 lambda name, why: rows.append((name, why)))
    return ran, dict(rows)


class NetDependsOnEncrypted(unittest.TestCase):
    def test_step_names_exist(self):
        names = [e["name"] for e in scenario.Runner(FakeDev(), {}).plan()]
        for n in NET_STEPS + ["encrypted_peer_to_phone", "encrypted_phone_to_peer"]:
            self.assertIn(n, names)

    def test_peer_direction_failed_skips_peer_net_step_only(self):
        ran, skipped = run_table({"encrypted_peer_to_phone"})
        self.assertNotIn("net_peer_message_after_restore", ran)
        self.assertEqual(skipped["net_peer_message_after_restore"],
                         "needs encrypted_peer_to_phone failed")
        self.assertIn("net_phone_message_after_restore", ran)
        self.assertIn("net_restore", ran)

    def test_peer_direction_passed_runs_peer_net_step(self):
        ran, skipped = run_table(set())
        self.assertIn("net_peer_message_after_restore", ran)
        self.assertNotIn("net_peer_message_after_restore", skipped)

    def test_phone_direction_failed_skips_phone_net_step_only(self):
        ran, skipped = run_table({"encrypted_phone_to_peer"})
        self.assertNotIn("net_phone_message_after_restore", ran)
        self.assertEqual(skipped["net_phone_message_after_restore"],
                         "needs encrypted_phone_to_peer failed")
        self.assertIn("net_peer_message_after_restore", ran)

    def test_phone_direction_passed_runs_phone_net_step(self):
        ran, skipped = run_table(set())
        self.assertIn("net_phone_message_after_restore", ran)
        self.assertNotIn("net_phone_message_after_restore", skipped)

    def test_net_restore_dependency_kept(self):
        ran, skipped = run_table({"net_restore"})
        self.assertEqual(skipped["net_peer_message_after_restore"], "needs net_restore failed")
        self.assertEqual(skipped["net_phone_message_after_restore"], "needs net_restore failed")


class NetFailSavesLogcat(unittest.TestCase):
    def wrapped(self, step, result):
        d = FakeDev()
        r = scenario.Runner(d, {})
        return d, r.logcat_on_fail(step, lambda: result)

    def test_failing_step_saves_with_kind_and_names_file(self):
        d, fn = self.wrapped("net_peer_message_after_restore", (False, "shot", "text not visible"))
        ok, name, note = fn()
        self.assertFalse(ok)
        self.assertEqual(name, "shot")
        self.assertEqual(d.saved, [("12-01 10:00:00.000", "net-peer_message_after_restore")])
        self.assertIn("01-net-peer_message_after_restore-logcat.txt", note)
        self.assertTrue(note.startswith("text not visible"))

    def test_passing_step_saves_nothing(self):
        d, fn = self.wrapped("net_cut", (True, "shot", "chain3=True"))
        self.assertEqual(fn(), (True, "shot", "chain3=True"))
        self.assertEqual(d.saved, [])

    def test_raising_step_saves_and_reraises(self):
        d = FakeDev()

        def boom():
            raise RuntimeError("x")
        with self.assertRaises(RuntimeError):
            scenario.Runner(d, {}).logcat_on_fail("net_restore", boom)()
        self.assertEqual([k for _, k in d.saved], ["net-restore"])

    def test_all_net_steps_in_table_are_wrapped(self):
        d = FakeDev()
        r = scenario.Runner(d, {})
        for e in r.plan():
            if e["name"] in NET_STEPS:
                for attr in ("s_net_cut", "s_net_offline_peer_message", "s_net_restore",
                             "s_net_peer_after", "s_net_phone_after"):
                    setattr(r, attr, lambda: (False, "n", "bad"))
                break
        r.dev = d
        for e in r.plan():
            if e["name"] in NET_STEPS:
                before = len(d.saved)
                e["fn"]()
                self.assertEqual(len(d.saved), before + 1, e["name"])


if __name__ == "__main__":
    unittest.main()
