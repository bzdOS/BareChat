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


class BlindPolls(unittest.TestCase):
    """Blind polls (the dump failed, the fetch returned []) are no answer from the app: a delay
    over the limit is late only when a READ poll without the change proves it."""

    LIMIT, LATE = 10.0, 60.0

    def run_script(self, script, check=lambda d: d == "label"):
        """script: (time_s, kind) with kind readable-no-label 'none', 'blind', or 'label'."""
        c = Clock()
        it = iter(script)
        last = [None]

        def fetch():
            t, kind = next(it, last[0])
            last[0] = (t, kind)
            c.t = max(c.t, t)
            return [] if kind == "blind" else kind

        info = {}
        delay, _ = lib.measure_latency(fetch, check, c.now, c.sleep, 0.0, self.LIMIT, self.LATE,
                                       error=lambda: "rc=0 ERROR: could not get idle state", info=info)
        return delay, info

    def test_blind_run_then_label_is_inconclusive_not_late(self):
        script = [(0.5, "none")] + [(1.0 + 5.0 * i, "blind") for i in range(10)] + [(51.5, "label")]
        delay, info = self.run_script(script)
        self.assertEqual(info["status"], "inconclusive")
        self.assertIsNone(delay)
        self.assertGreaterEqual(info["blind_polls"], 9)
        ok, note = lib.delete_verdict(True, "", True, delay, 10000, blind_info=info, load="13.39")
        self.assertFalse(ok)
        self.assertIn("blind poll(s)", note)
        self.assertIn("could not get idle state", note)
        self.assertIn("host load 13.39", note)
        self.assertNotIn("shown late", note)

    def test_read_poll_without_label_after_limit_is_really_late(self):
        delay, info = self.run_script([(0.5, "none"), (12.0, "none"), (15.0, "label")])
        self.assertEqual(info["status"], "seen")
        self.assertEqual(delay, 15000)
        ok, note = lib.latency_verdict(delay, 10000, "x")
        self.assertFalse(ok)
        self.assertIn("late after 15000 ms", note)

    def test_label_at_first_read_poll_is_ok(self):
        delay, info = self.run_script([(0.8, "label")])
        self.assertEqual((delay, info["status"], info["blind_polls"]), (800, "seen", 0))
        self.assertTrue(lib.latency_verdict(delay, 10000, "x")[0])

    def test_all_blind_is_unreadable_with_last_error(self):
        delay, info = self.run_script([(float(i * 6), "blind") for i in range(20)])
        self.assertEqual(info["status"], "unreadable")
        self.assertIsNone(delay)
        note = lib.blind_note(info, 10000, "own reaction", "4.00")
        self.assertIn("screen unreadable: %d blind poll(s)" % info["blind_polls"], note)
        self.assertIn("could not get idle state", note)
        self.assertNotIn("loss", note)
        self.assertNotIn("late after", note)

    def test_blind_then_never_seen_after_limit_read_is_loss(self):
        delay, info = self.run_script([(0.5, "none"), (3.0, "blind"), (11.0, "none"), (40.0, "none"),
                                       (70.0, "none")])
        self.assertEqual(info["status"], "never")
        self.assertIsNone(delay)

    def test_blind_at_end_with_no_read_after_limit_is_inconclusive(self):
        delay, info = self.run_script([(0.5, "none")] + [(float(5 + 6 * i), "blind") for i in range(20)])
        self.assertEqual(info["status"], "inconclusive")

    def test_gone_check_is_not_fooled_by_blind_dump(self):
        # "gone" check: an empty dump would pass it by itself; a blind poll must not count.
        delay, info = self.run_script([(0.5, "chip"), (1.5, "blind"), (3.0, "chip")] + [(4.0, "chip")] * 3,
                                      check=lambda d: d == [] or d == "gone")
        self.assertNotEqual(info["status"], "seen")


def _xml_nodes(*rows):
    from xml.sax.saxutils import quoteattr
    body = "".join('<node class="android.widget.%s" text="" content-desc=%s bounds="%s"/>'
                   % (cls, quoteattr(desc), b) for cls, desc, b in rows)
    return lib.parse_dump("<hierarchy>" + body + "</hierarchy>")


class BlindCallers(unittest.TestCase):
    """The reaction-shown and own-reaction-gone steps use the same blind-aware rule: an unreadable
    deciding window FAILs with the blind-poll text, never as a late show or a loss, no retry."""

    CHIP = _xml_nodes(("Button", "You and x reacted \U0001F44D — tap to toggle", "[27,400][87,441]"))
    MENU = _xml_nodes(("Button", "\U0001F44D", "[10,10][60,60]"))

    def runner(self, script, fails):
        """script: per-poll list of 'blind' or a node list; Dev serves it in order, then repeats the last."""
        import scenario
        clock = [0.0]
        it = iter(script)
        last = [None]

        class Dev:
            made = []
            dump_failures = []

            def adb(self, *a):
                return "10\n" if "pidof" in a else ""

            def nodes(self):
                v = next(it, last[0])
                last[0] = v
                clock[0] += 5.0     # one dump cycle costs 5 s on a loaded host
                if v == "blind":
                    self.dump_failures = list(fails)
                    return []
                self.dump_failures = []
                return v

            def evidence(self, label):
                return label, last[0] if last[0] != "blind" else []

            def tap_node(self, n):
                pass

        real = (scenario.time.monotonic, scenario.time.sleep)
        scenario.time.monotonic = lambda: clock[0]
        scenario.time.sleep = lambda s: clock.__setitem__(0, clock[0] + s)
        self.addCleanup(lambda: (setattr(scenario.time, "monotonic", real[0]),
                                 setattr(scenario.time, "sleep", real[1])))
        return scenario, scenario.Runner(Dev(), {})

    def test_redact_gone_unreadable_window_is_inconclusive_not_loss(self):
        sc, r = self.runner([self.CHIP] + ["blind"] * 40, ["rc=0 ERROR: could not get idle state."])
        ok, _, why = r.s_reaction_redact_app_alive()
        self.assertFalse(ok)
        self.assertIn("blind poll(s)", why)
        self.assertIn("could not get idle state", why)
        self.assertNotIn("loss", why)
        self.assertEqual(r.latency, [("reaction_redact_app_alive", None, 10000)])

    def test_reaction_shown_unreadable_window_is_inconclusive_not_late(self):
        import os as _os
        sc, r = self.runner([self.MENU, self.MENU] + ["blind"] * 40, ["rc=0 ERROR: could not get idle state."])
        r.raw_before = None
        r.peer_text = "peer-enc 1"
        r.peer = lambda *a: (True, "peer raw ok room=enc plain_reactions=0 encrypted_from_sender=0")
        r.open_menu_for = lambda text: self.MENU
        old = _os.environ.get("SCENARIO_PHONE")
        _os.environ["SCENARIO_PHONE"] = "x"
        try:
            ok, _, why = r.s_reaction_input()
        finally:
            if old is None:
                _os.environ.pop("SCENARIO_PHONE", None)
            else:
                _os.environ["SCENARIO_PHONE"] = old
        self.assertFalse(ok)
        self.assertIn("screen unreadable", why)
        self.assertNotIn("shown late", why)
        self.assertNotIn("loss", why)
