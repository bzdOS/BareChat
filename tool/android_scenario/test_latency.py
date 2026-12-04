# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_TEST_LATENCY
# purpose: Offline tests of the measured reaction delay: limit from env, verdict
#   against the limit, late-arrival record and the LATENCY journal line.
# input: none (fake clock and fake screens; no device, no network).
# output: unittest/pytest result.
# sideEffects: none.
# END_TEST_LATENCY

import os
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import scenario_lib as lib  # noqa: E402


class Clock:
    """Fake time: sleep advances it, nothing really waits."""

    def __init__(self):
        self.t = 0.0

    def now(self):
        return self.t

    def sleep(self, s):
        self.t += s


def measure(appears_at_s, limit_s=10.0, late_s=20.0):
    c = Clock()
    return lib.measure_latency(lambda: c.t, lambda t: t >= appears_at_s,
                               c.now, c.sleep, 0.0, limit_s, late_s)[0]


class LatencyTest(unittest.TestCase):
    def test_ok_records_delay(self):
        d = measure(3.0)
        self.assertEqual(d, 3000)
        ok, note = lib.latency_verdict(d, 10000, "reaction on the phone")
        self.assertTrue(ok)
        self.assertIn("after 3000 ms (limit 10000 ms)", note)

    def test_over_limit_fails_but_records_late_delay(self):
        d = measure(14.0)
        self.assertEqual(d, 14000)
        ok, note = lib.latency_verdict(d, 10000, "reaction on the phone")
        self.assertFalse(ok)
        self.assertIn("not shown within 10000 ms", note)
        self.assertIn("14000 ms", note)

    def test_never_seen_is_dash(self):
        d = measure(1000.0)
        self.assertIsNone(d)
        ok, note = lib.latency_verdict(d, 10000, "own reaction", "gone")
        self.assertFalse(ok)
        self.assertIn("loss: not seen within 10000 ms", note)
        self.assertEqual(lib.latency_line("reaction_redact_app_alive", d, 10000, "0.50"),
                         "DELAY reaction_redact_app_alive - 10000 load=0.50")

    def test_line_format_with_delay(self):
        self.assertEqual(lib.latency_line("reaction_input_phone", 7300, 10000, "3.07"),
                         "DELAY reaction_input_phone 7300 10000 load=3.07")

    def test_load_parsed_from_fake_loadavg(self):
        import tempfile
        with tempfile.NamedTemporaryFile("w", suffix=".loadavg") as f:
            f.write("12.3456 8.00 4.00 2/900 12345\n")
            f.flush()
            self.assertEqual(lib.host_load(f.name), "12.35")
            self.assertEqual(lib.latency_line("s", 5, 10000, lib.host_load(f.name)),
                             "DELAY s 5 10000 load=12.35")

    def test_load_dash_when_unreadable(self):
        self.assertEqual(lib.host_load("/nonexistent/loadavg"), "-")
        self.assertEqual(lib.latency_line("s", None, 10000, lib.host_load("/nonexistent/loadavg")),
                         "DELAY s - 10000 load=-")

    def test_final_fail_line_has_step(self):
        line = lib.final_line([("a", True, [], ""), ("b", False, [], "x")], "release", "s")
        self.assertTrue(line.startswith("SCENARIO: FAIL step=b "))
        self.assertTrue(line.endswith("failed=b"))

    def test_limit_from_env(self):
        self.assertEqual(lib.latency_limit_ms({}, "X", 10000), 10000)
        self.assertEqual(lib.latency_limit_ms({"X": "2500"}, "X", 10000), 2500)
        for bad in ("", "abc", "0", "-5"):
            self.assertEqual(lib.latency_limit_ms({"X": bad}, "X", 10000), 10000)

    def test_env_limit_changes_verdict(self):
        d = measure(3.0)
        lim = lib.latency_limit_ms({"X": "2000"}, "X", 10000)
        self.assertFalse(lib.latency_verdict(d, lim, "r")[0])


class HostLoadValueAndSettle(unittest.TestCase):
    """host_load_value and wait_host_load: float parse, and the settle wait that
    returns as soon as the load drops under the threshold, capped at cap_s."""

    def write_loadavg(self, text):
        f = tempfile.NamedTemporaryFile("w", suffix="loadavg", delete=False)
        f.write(text)
        f.close()
        self.addCleanup(os.unlink, f.name)
        return f.name

    def test_value_parse_and_missing(self):
        self.assertEqual(lib.host_load_value(self.write_loadavg("5.97 3.1 2.0 4/9 1\n")), 5.97)
        self.assertIsNone(lib.host_load_value("/nonexistent/loadavg"))
        self.assertIsNone(lib.host_load_value(self.write_loadavg("garbage\n")))

    def test_settle_returns_when_already_low(self):
        c = Clock()
        path = self.write_loadavg("2.0 1.0 1.0 1/2 3\n")
        self.assertEqual(lib.wait_host_load(3.0, 120, sleep=c.sleep, now=c.now, path=path), 0.0)
        self.assertEqual(c.t, 0.0)

    def test_settle_waits_until_drop(self):
        path = self.write_loadavg("6.0 1.0 1.0 1/2 3\n")
        polls = {"n": 0}

        def sleep(s):
            polls["n"] += 1
            if polls["n"] == 2:
                with open(path, "w") as f:
                    f.write("2.5 1.0 1.0 1/2 3\n")

        waited = lib.wait_host_load(3.0, 120, sleep=sleep, now=lambda: polls["n"] * 5.0, path=path)
        self.assertEqual(waited, 10.0)

    def test_settle_caps_on_busy_host(self):
        c = Clock()
        path = self.write_loadavg("30.0 1.0 1.0 1/2 3\n")
        waited = lib.wait_host_load(3.0, 120, sleep=c.sleep, now=c.now, path=path)
        self.assertEqual(waited, 120.0)

    def test_settle_caps_on_malformed_file(self):
        c = Clock()
        path = self.write_loadavg("garbage\n")
        waited = lib.wait_host_load(3.0, 30, sleep=c.sleep, now=c.now, path=path)
        self.assertEqual(waited, 30.0)


if __name__ == "__main__":
    unittest.main()
