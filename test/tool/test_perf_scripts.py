#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_AI_HEADER
# purpose: The performance run: the verdict over a trace, the loopback-only seeding, the order of switches.
# END_AI_HEADER
import datetime
import json
import os
import socket
import sys
import threading
import time
import unittest

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "..", "tool", "scenario"))
import bad_net  # noqa: E402
import perf_frames  # noqa: E402
import perf_soak  # noqa: E402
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


class AppEnv(unittest.TestCase):
    def test_the_app_gets_a_runtime_directory_as_on_a_desktop(self):
        self.assertEqual(perf_soak.app_env("/dev/shm/run")["XDG_RUNTIME_DIR"], "/dev/shm/run")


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


class Soak(unittest.TestCase):
    def test_native_calls_over_200_ms_are_blocked(self):
        events = list(perf_frames.parse([
            "not json", json.dumps({"k": "ffi_blocked", "call": "a", "ms": 200}),
            json.dumps({"k": "ffi_blocked", "call": "a", "ms": 1000}), json.dumps({"k": "ffi_slow", "call": "a", "ms": 1900}),
            json.dumps({"k": "ffi_slow", "call": "b", "ms": 60}), json.dumps({"k": "ffi_blocked", "call": "c", "ms": 251})]))
        self.assertEqual(perf_frames.blocked(events), {"a": 1900, "c": 251})

    def test_a_wait_for_a_processor_is_not_the_call(self):
        events = [{"k": "ffi_blocked", "call": "a", "ms": 300}, {"k": "ffi_slow", "call": "a", "ms": 320, "waitMs": 200},
                  {"k": "ffi_slow", "call": "b", "ms": 420, "waitMs": 100}]
        self.assertEqual(perf_frames.blocked(events), {"b": 320})

    def test_a_blocked_call_says_whether_the_thread_ran_waited_or_slept(self):
        stamp = "2026-01-01T00:00:01.000000"
        end = int(datetime.datetime.fromisoformat(stamp).timestamp() * 1e6)
        samples = [(end - 300000, {"ui": (0, 0)}), (end, {"ui": (30e6, 60e6)})]
        event = {"k": "ffi_slow", "call": "x", "ms": 300, "t": stamp, "phase": "bad"}
        got = perf_frames.blocked_times([event], samples, 0)[0]
        self.assertEqual((got["uiRunMs"], got["uiWaitProcessorMs"], got["uiAsleepMs"]), (30, 60, 210))

    def test_a_silence_is_own_work_only_when_the_thread_ran(self):
        events = [{"k": "loop_late", "t": "2026-01-01T00:00:01", "ms": 1000, "phase": "bad"}]
        event, start, end = perf_frames.silences(events, 0)[0]
        self.assertEqual(end - start, 1000000)
        ran = perf_frames.explain_silence(event, {"ui": (700.0, 100.0)}, [[("work", "libapp.so")]], set())
        self.assertEqual((ran["kind"], ran["uiAsleepMs"], ran["stack"]), ("own work", 200, ["work"]))
        waited = perf_frames.explain_silence(event, {"ui": (50.0, 900.0)}, [], set())
        self.assertEqual(waited["kind"], "waiting for a processor")
        self.assertEqual(perf_frames.explain_silence(event, {"ui": (50.0, 10.0)}, [], set())["kind"], "asleep")

    def test_a_kernel_sample_is_named_kernel_whatever_the_file(self):
        for dso in ("[kernel.kallsyms]", "/tmp/perf/kcore"):
            self.assertEqual(perf_frames.classify([("memset", dso)], set()), "kernel")

    def test_thread_times_and_cause_of_a_waiting_frame(self):
        samples = [(0, {"ui": (0, 0)}), (100000, {"ui": (10e6, 60e6)}), (200000, {"ui": (20e6, 120e6)})]
        times = perf_frames.thread_times(samples, 50000, 150000)
        self.assertEqual(times, {"ui": (10.0, 60.0)})
        self.assertEqual(perf_frames.thread_times(samples, 50000, 250000), {})
        frame = {"totalMs": 100, "buildMs": 80, "rasterMs": 10, "waitMs": 5, "queueMs": 5}
        stack = [("RenderParagraph.performLayout", "/x/libapp.so"), ("ChatList.build", "/x/libapp.so")]
        got = perf_frames.explain(frame, times, [(1, stack)], {"ChatList"}, 1, 2)
        self.assertEqual(got["cause"], "build+layout+paint (UI thread); ui thread waiting for a processor; "
                         "layout (text included) under our ChatList.build")

    def test_perf_script_samples_fall_into_their_windows(self):
        lines = ["  7 1.000100:", "\t  abc RenderView.paint (/x/libapp.so)", "",
                 "  8 2.500000:", "\t  abc f (/x/libc.so)"]
        got = perf_frames.perf_samples(lines, [(1000000, 1100000), (1000050, 1000200), (3000000, 3100000)])
        self.assertEqual([len(w) for w in got], [1, 1, 0])
        self.assertEqual(got[0][0], (7, [("RenderView.paint", "/x/libapp.so")]))

    def test_the_verdict_counts_long_frames_and_names_software_drawing(self):
        build, raster, queue = "build+layout+paint (UI thread)", "raster", "waiting for the raster thread"
        gl = "GL drawing on the processor (no GPU)"

        def frame(total, phase, wait=0, run=0, label=gl, own=10):
            phases = {build: own, raster: 0, queue: 0}
            phases[phase] = total - own
            group = "raster" if phase == raster else "ui"
            cpu = {"raster": {"runMs": run, "waitMs": 0}}
            cpu.setdefault(group, {"runMs": 0, "waitMs": 0})["waitMs"] = wait
            return {"totalMs": total, "phase": phase, "phases": phases, "cpu": cpu,
                    "labels": {"raster": [(label, 9)]}, "cause": ""}

        lines, rc = perf_frames.verdict({}, [frame(150, build, own=140)])
        self.assertEqual((rc, lines[-1].startswith("SOAK FAIL")), (1, True))
        lines, rc = perf_frames.verdict({}, [
            frame(150, build, 60, own=140), frame(300, raster, run=290), frame(1251, queue, run=1229)])
        self.assertEqual(rc, 0)
        self.assertIn(": 2, of them drawn by the processor (no GPU) 2, longest 1251 ms; in the verdict 0", lines[0])
        for stays in (frame(800, raster, run=400), frame(300, queue, run=20), frame(300, raster, run=20),
                      frame(300, queue, run=290, label="libc.so.6"), frame(400, queue, run=290, own=180),
                      frame(238, build, run=200, own=230)):
            self.assertEqual(perf_frames.verdict({}, [stays])[1], 1, stays)
        self.assertEqual(perf_frames.verdict({"sync": 250}, [])[1], 1)

    def test_the_bad_network_delays_and_the_good_one_does_not(self):
        echo = socket.create_server(("127.0.0.1", 0))

        def serve():
            while True:
                try:
                    conn, _ = echo.accept()
                except OSError:
                    return
                conn.sendall(conn.recv(100))
                conn.close()

        threading.Thread(target=serve, daemon=True).start()
        net = bad_net.BadNet(echo.getsockname()[1], low=0.3, high=0.4, drop=0.0)
        net.start()

        def ask():
            start = time.monotonic()
            with socket.create_connection(("127.0.0.1", net.port), timeout=10) as c:
                c.sendall(b"ping")
                self.assertEqual(c.recv(100), b"ping")
            return time.monotonic() - start

        try:
            self.assertLess(ask(), 0.25)
            net.bad = True
            self.assertGreaterEqual(ask(), 0.55)
        finally:
            net.stop()
            echo.close()


if __name__ == "__main__":
    unittest.main()
