#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_AI_HEADER
# purpose: The performance run: the verdict over a trace, the loopback-only seeding, the order of switches.
# END_AI_HEADER
import json
import os
import sys
import unittest

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "..", "tool", "scenario"))
import perf_switch  # noqa: E402
import perf_verdict  # noqa: E402
import seed_rooms  # noqa: E402

LIMITS = {"account_switch": 100, "room_open": 100}


def line(name, ms):
    return json.dumps({"src": "ui", "k": "app", "call": name + "_stall", "ms": ms})


class Verdict(unittest.TestCase):
    def test_within_limits(self):
        code, report = perf_verdict.verdict(
            [line("account_switch", 20), line("account_switch", 60), line("account_switch", 40),
             line("room_open", 10), "not json", json.dumps({"call": "account_switch_end", "ms": 9000})], 1, LIMITS)
        self.assertEqual(code, 0)
        self.assertIn("perf account_switch stall: n=3 median=40 ms max=60 ms limit=100 ms OK", report)
        self.assertEqual(report[-1], "PERF OK")

    def test_one_stall_over_the_limit_fails(self):
        code, report = perf_verdict.verdict([line("account_switch", 101), line("room_open", 10)], 1, LIMITS)
        self.assertEqual((code, report[-1]), (1, "PERF FAIL"))

    def test_missing_samples_are_not_a_pass(self):
        code, report = perf_verdict.verdict([line("account_switch", 5)], 1, LIMITS)
        self.assertEqual((code, report[-1]), (2, "PERF NOT MEASURED"))


class Seed(unittest.TestCase):
    def test_only_loopback(self):
        self.assertEqual(seed_rooms.require_loopback("http://127.0.0.1:8008/"), "http://127.0.0.1:8008")
        with self.assertRaises(SystemExit):
            seed_rooms.require_loopback("https://matrix.org")


class FakeApp:
    def __init__(self):
        self.taps, self.lines = [], []

    def tap(self, identifier, index=0):
        self.taps.append((identifier, index))
        if identifier == perf_switch.ACCOUNT_ROW:
            self.lines.append(line("account_switch", len(self.taps)))
        if identifier == perf_switch.ROOM_ROW:
            self.lines.append(line("room_open", len(self.taps)))

    def wait(self, identifier, secs=0):
        pass

    def trace(self):
        return self.lines


class Switches(unittest.TestCase):
    def test_rows_alternate_and_every_action_is_sampled(self):
        app = FakeApp()
        got = perf_switch.run_switches(app, 3, quiet=0)
        self.assertEqual([i for n, i in app.taps if n == perf_switch.ACCOUNT_ROW], [0, 1, 0])
        self.assertEqual(len(got), 6)


if __name__ == "__main__":
    unittest.main()
