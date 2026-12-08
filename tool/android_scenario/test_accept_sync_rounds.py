# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_TEST_ACCEPT_SYNC_ROUNDS
# purpose: The failed accept_invite evidence carries a numbers-only summary of the core's
#   /sync rounds (invited rooms per round) parsed from the app logcat.
# input: none (real-shaped logcat text, fake device).
# output: unittest result.
# sideEffects: temp dir only
# END_TEST_ACCEPT_SYNC_ROUNDS

import os
import re
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import scenario  # noqa: E402
import scenario_lib as lib  # noqa: E402

PFX = "12-07 05:35:%02d.123  1234  1250 I barechat_core::sync_loop: "


def rnd(i, first, inv, echo=0, outcome="ok"):
    return (PFX % (i % 60)) + (
        "sync round end first=%s round=%d outcome=%s ms=312 shape=join=3 inv=%d left=0 tl=4 "
        "eph=m.typing:1 room_acct=0 todev=0 acct=2 pres=1 echo=%d pace_ms=0"
        % (str(first).lower(), i, outcome, inv, echo))


NOISE = [
    "12-07 05:35:00.001  1234  1250 I flutter: invite !abc:server from @bc_x:server at 10.0.2.2",
    "12-07 05:35:00.002  1234  1250 D barechat_core: connect 192.168.1.20:8448 !room:server",
]


def text(rounds):
    return "\n".join(NOISE + rounds + NOISE) + "\n"


class SyncRoundsSummary(unittest.TestCase):
    def test_counts_and_first(self):
        rs = [rnd(1, True, 21, 0), rnd(2, False, 0, 0), rnd(3, False, 0, 1), rnd(4, False, 1, 0)]
        s = lib.sync_rounds_summary(text(rs))
        self.assertEqual(s, " sync_rounds=4 first_inv=21 inv_per_round=21,0,0,1 echo_per_round=0,0,1,0 errors=0")

    def test_first_absent_is_na(self):
        s = lib.sync_rounds_summary(text([rnd(5, False, 2), rnd(6, False, 0)]))
        self.assertIn("first_inv=n/a", s)
        self.assertIn("inv_per_round=2,0", s)

    def test_failed_rounds_counted(self):
        bad = [PFX % 7 + "sync round end first=false round=7 outcome=error ms=5 network",
               PFX % 8 + "sync round end first=false round=8 outcome=session_ended ms=5"]
        s = lib.sync_rounds_summary(text([rnd(6, False, 3)] + bad))
        self.assertIn("sync_rounds=1", s)
        self.assertIn("errors=2", s)

    def test_cap_last_30(self):
        rs = [rnd(i, i == 1, i) for i in range(1, 41)]
        s = lib.sync_rounds_summary(text(rs))
        self.assertIn("sync_rounds=40 (last 30 of 40)", s)
        self.assertIn("first_inv=1 ", s)
        lst = re.search(r"inv_per_round=([\d,]+)", s).group(1).split(",")
        self.assertEqual(lst, [str(i) for i in range(11, 41)])

    def test_no_round_line(self):
        self.assertEqual(lib.sync_rounds_summary(text([])), " sync_rounds=0 (no core round line in logcat)")
        self.assertEqual(lib.sync_rounds_summary(""), " sync_rounds=0 (no core round line in logcat)")

    def test_duplicate_lines_count_once(self):
        r = [rnd(1, True, 4), rnd(2, False, 0)]
        self.assertIn("sync_rounds=2 ", lib.sync_rounds_summary(text(r) + text(r)))

    def test_no_ids_or_ips(self):
        s = lib.sync_rounds_summary(text([rnd(1, True, 21), rnd(2, False, 0)]))
        for ch in "!@:":
            self.assertNotIn(ch, s)
        self.assertIsNone(re.search(r"\d+\.\d+\.\d+\.\d+", s))
        self.assertNotIn("server", s)


class ThroughRunner(unittest.TestCase):
    def test_reason_carries_summary(self):
        with tempfile.TemporaryDirectory() as td:
            d = scenario.Device("s", td)
            d.seq = 2

            def save(since, kind="accept"):
                d.seq += 1
                base = "%02d-%s-logcat.txt" % (d.seq, kind)
                body = lib.accept_log_file(0, "", text([rnd(1, True, 21), rnd(2, False, 1, 1)]), since)
                with open(os.path.join(td, base), "w") as f:
                    f.write(body)
                d.made.append(base)
            d.save_accept_logcat = save
            r = scenario.Runner(d, {})
            r.peer_membership = lambda: []
            why = r.accept_fail_evidence("12-07 05:30:00.000")
            self.assertIn("03-accept-fail-logcat.txt", why)
            # the evidence file lists keyword lines twice; each round still counts once
            self.assertIn(" sync_rounds=2 first_inv=21 inv_per_round=21,1 echo_per_round=0,1 errors=0", why)

    def test_login_stamp_used_only_when_valid(self):
        r = scenario.Runner(scenario.Device("s", "/nonexistent"), {})
        self.assertEqual(r.evidence_window("12-07 06:00:00.000"), "12-07 06:00:00.000")
        r.login_device_stamp = "12-07 05:00:00.000"
        self.assertEqual(r.evidence_window("12-07 06:00:00.000"), "12-07 05:00:00.000")
        r.login_device_stamp = "error: closed"
        self.assertEqual(r.evidence_window("12-07 06:00:00.000"), "12-07 06:00:00.000")


if __name__ == "__main__":
    unittest.main()
