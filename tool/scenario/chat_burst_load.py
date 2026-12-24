#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_AI_HEADER
# purpose: One command that loads the chat list of the running app with a message stream and holds limits on what
#   the window does meanwhile: slow frames, silence of the UI thread, row order changes, jumps of the list.
# intent: A list that flickers or stalls under a busy account is found by numbers, without people.
# context: The stream (rooms, messages per minute) is the value of the schema step `chat-burst`, the same one the
#   console scenario runs. Own matrix server on this machine, two seeded accounts in every room, the Linux release
#   app (built with --dart-define=BARECHAT_INSPECT=true) on a private X server signed in as the first account,
#   bc_console `burst` sending as the second. A loaded machine keeps threads waiting for a processor: that time,
#   from /proc schedstat, is taken off frames and silences before a limit is applied, and both figures are
#   printed. Every process started here is stopped by its pid.
# PUBLIC_API: verdict(events, samples, minutes, epoch_us), main(argv)
# END_AI_HEADER
"""Run: python3 tool/scenario/chat_burst_load.py [--minutes 10] [--self-test]
rc 0 within the limits, 1 over a limit, 2 not measured."""
import argparse
import datetime
import glob
import json
import os
import shutil
import signal
import subprocess
import sys
import tempfile
import threading
import time

import burst_core
import perf_frames

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
SCHEMA = os.path.join(ROOT, "schema", "barechat.xml")
SESSION = os.path.join(ROOT, "tool", "linux", "stand_session.sh")

# Two sources give limits. "freeze": the standing criterion of a window that does not freeze — no frame over
# perf_frames.FRAME_MS, no hold of the UI thread over perf_frames.BLOCKED_MS, start-up apart. "stream": the
# acceptance of this load — at most 5 such frames and one row order change a second. The stricter one judges.
MAX_SLOW_FRAMES = 0  # freeze; own-time frames over perf_frames.FRAME_MS in the whole run
STREAM_SLOW_FRAMES = 5  # stream; printed beside it
MAX_REORDERS_PER_S = 1.0  # changes of the row order
MAX_SILENCE_MS = perf_frames.BLOCKED_MS  # freeze; longest own silence or native call on the UI thread
RATE_BAND = (300, 600)  # messages per minute the run must really reach
MEASURE_SLICE = "measure.slice"  # a control group that gets the processor ahead of builds, where the machine has one


def group_of(tid, pid, name):
    if tid == pid or name.endswith(".ui"):
        return "ui"
    if name.endswith(".rast") or "raster" in name:
        return "raster"
    return "other"


class Sampler(threading.Thread):
    """Every 50 ms: how long each thread group of the app ran and waited for a processor."""

    def __init__(self, pid):
        super().__init__(daemon=True)
        self.pid, self.samples, self.done = pid, [], threading.Event()

    def run(self):
        groups = {}
        while not self.done.is_set():
            total = {"ui": [0, 0], "raster": [0, 0], "other": [0, 0]}
            try:
                tids = os.listdir("/proc/%d/task" % self.pid)
            except OSError:
                return
            for tid in tids:
                base = "/proc/%d/task/%s/" % (self.pid, tid)
                try:
                    if tid not in groups:
                        with open(base + "comm") as f:
                            groups[tid] = group_of(int(tid), self.pid, f.read().strip())
                    with open(base + "schedstat") as f:
                        run, wait = f.read().split()[:2]
                except OSError:
                    continue
                total[groups[tid]][0] += int(run)
                total[groups[tid]][1] += int(wait)
            self.samples.append((int(time.monotonic() * 1e6), {k: tuple(v) for k, v in total.items()}))
            time.sleep(0.05)


def _own(ms, start_us, samples, groups):
    """(own ms, waited ms) of a stretch of `ms` from `start_us`: the processor wait of `groups` taken off."""
    times = perf_frames.thread_times(samples, start_us, start_us + ms * 1000)
    waited = min(ms, sum(times.get(g, (0, 0))[1] for g in groups))
    return ms - waited, waited


def monotonic_epoch_us():
    """Monotonic microseconds less wall-clock ones: places a trace line's time on the samples' clock."""
    return time.monotonic() * 1e6 - time.time() * 1e6


def _gaps(events, epoch_us):
    """(ms, start us) of every silence of the UI thread: the app reports each heartbeat that came later than
    BARECHAT_PERF_STALL_MS, native calls included."""
    return [(e["ms"], start) for e, start, _ in perf_frames.silences(events, epoch_us)]


def cgroup_of(pid):
    try:
        with open("/proc/%s/cgroup" % pid) as f:
            return f.read().strip().rsplit("::", 1)[-1]
    except OSError:
        return "unknown"


def measure_prefix(run=subprocess.run):
    """argv to put in front of the app's start so that the app and its screen run in MEASURE_SLICE while the
    server and the generator stay where they are; [] when the run is in it already, the machine has none or this
    user may not start units there (start the whole command in it then)."""
    if MEASURE_SLICE in cgroup_of("self") or not os.path.isdir("/sys/fs/cgroup/" + MEASURE_SLICE):
        return []
    prefix = ["systemd-run", "--quiet", "--no-ask-password", "--scope", "--slice=" + MEASURE_SLICE, "--"]
    try:
        allowed = run(prefix + ["true"], capture_output=True, timeout=30).returncode == 0
    except (OSError, subprocess.TimeoutExpired):
        allowed = False
    return prefix if allowed else []


# START_VERDICT
# purpose: Judge the trace of one run.
# input: events (the app's trace lines of the loaded stretch), samples (Sampler), minutes (length of the stretch).
# output: (rc, figures, problems): rc 0 within the limits, 1 over one, 2 nothing to judge (the list never changed
#   its order, so the stream did not reach it, or the threads were not sampled).
# END_VERDICT
def verdict(events, samples, minutes, epoch_us):
    slow = perf_frames.slow_frames(events)
    frames = [_own(e["totalMs"], e["startUs"], samples, ("ui", "raster")) for e in slow]
    gaps = [(ms,) + _own(ms, start, samples, ("ui",)) for ms, start in _gaps(events, epoch_us)]
    moves = [e.get("n", 0) for e in events if e.get("call") == "chatlist-row-reorder"]
    jumps = [e.get("n", 0) for e in events if e.get("call") == "chatlist-scroll-jump"]
    own_slow = [own for own, _ in frames if own > perf_frames.FRAME_MS]
    figures = {
        "slow_frames_own": len(own_slow),
        "slow_frames_all": len(slow),
        "slow_frame_worst_own_ms": round(max(own_slow, default=0)),
        "slow_frame_worst_all_ms": max((e["totalMs"] for e in slow), default=0),
        "ui_silence_worst_own_ms": round(max((own for _, own, _ in gaps), default=0)),
        "ui_silence_worst_all_ms": max((ms for ms, _, _ in gaps), default=0),
        "ui_silences_over_100ms": len(gaps),
        "ffi_over_200ms": len(perf_frames.blocked(events)),
        "row_reorders": len(moves),
        "row_reorders_per_s": round(len(moves) / (minutes * 60), 3),
        "rows_moved": sum(moves),
        "scroll_jumps": len(jumps),
    }
    if not moves or not samples:
        return 2, figures, ["not measured: %s" % ("no row order change" if not moves else "no thread samples")]
    problems = []
    if len(own_slow) > MAX_SLOW_FRAMES:
        problems.append("%d frames over %d ms of the app's own time (limit %d; the stream's own limit is %d)"
                        % (len(own_slow), perf_frames.FRAME_MS, MAX_SLOW_FRAMES, STREAM_SLOW_FRAMES))
    for call, ms in sorted(perf_frames.blocked(events).items()):
        problems.append("native call %s held the UI thread %d ms (limit %d)" % (call, ms, MAX_SILENCE_MS))
    if figures["row_reorders_per_s"] > MAX_REORDERS_PER_S:
        problems.append("%.2f row order changes a second (limit %.0f)" % (figures["row_reorders_per_s"], MAX_REORDERS_PER_S))
    if figures["ui_silence_worst_own_ms"] > MAX_SILENCE_MS:
        problems.append("UI thread silent %d ms (limit %d)" % (figures["ui_silence_worst_own_ms"], MAX_SILENCE_MS))
    if jumps:
        problems.append("the list jumped under a still user %d times" % len(jumps))
    return (1 if problems else 0), figures, problems


def self_test():
    plan = burst_core.plan_from_schema(SCHEMA)
    low, high = RATE_BAND
    assert plan["rooms"] == 14 and low <= plan["per_minute"] <= high, plan
    ms = 10 ** 6  # one millisecond in the sampler's nanoseconds
    # the UI thread waited for a processor the whole second; the raster thread not at all
    samples = [(t * 1000, {"ui": (0, t * ms), "raster": (0, 0)}) for t in range(0, 1001, 50)]
    reorder = {"k": "app", "call": "chatlist-row-reorder", "n": 2}
    frame = {"k": "frame_slow", "totalMs": 300, "startUs": 100000}
    assert verdict([reorder], samples, 1, 0)[0] == 0
    assert verdict([], samples, 1, 0)[0] == 2
    rc, figures, _ = verdict([reorder] + [frame] * 6, samples, 1, 0)
    assert rc == 0 and figures["slow_frames_all"] == 6 and figures["slow_frames_own"] == 0, figures
    assert frame_lines([frame], samples) == [] and "slow frames worst 300 ms" in waited_line([frame], samples, 0)
    idle = [(t * 1000, {"ui": (t * ms, 0), "raster": (0, 0)}) for t in range(0, 1001, 50)]
    assert verdict([reorder, frame], idle, 1, 0)[0] == 1 and len(frame_lines([frame], idle)) == 1
    assert verdict([reorder] * 61, idle, 1, 0)[0] == 1
    assert verdict([reorder, {"k": "loop_late", "ms": 250, "t": "2026-01-01T00:00:00.350"}], idle, 1,
                   350000 - datetime.datetime(2026, 1, 1, 0, 0, 0, 350000).timestamp() * 1e6)[0] == 1
    assert verdict([reorder, {"k": "ffi_slow", "call": "x", "ms": 250}], idle, 1, 0)[0] == 1
    assert verdict([reorder, {"k": "app", "call": "chatlist-scroll-jump", "n": 40}], idle, 1, 0)[0] == 1
    print("self-test OK: %(rooms)d rooms, %(per_minute)d messages a minute" % plan)
    return 0


def _alive(pid):
    try:
        with open("/proc/%d/stat" % pid) as f:
            return f.read().rsplit(")", 1)[1].split()[0] != "Z"
    except OSError:
        return False


def stop_session(session):
    """End the app and then the rest of its session, each by the pid stand_session.sh printed."""
    for key in ("pid", "keyring", "drs", "dbus", "xvfb"):
        pid = session.get(key)
        if not pid:
            continue
        try:
            os.kill(pid, signal.SIGTERM)
        except (ProcessLookupError, PermissionError):
            continue
        end = time.monotonic() + 30
        while _alive(pid) and time.monotonic() < end:
            time.sleep(0.1)
        if _alive(pid):
            os.kill(pid, signal.SIGKILL)


def trace_lines(home):
    lines = []
    for path in sorted(glob.glob(home + "/**/perf-trace*.jsonl*", recursive=True), key=os.path.getmtime):
        with open(path, encoding="utf-8", errors="replace") as f:
            lines += f.readlines()
    return lines


def note(text):
    print("%s %s" % (time.strftime("%H:%M:%S"), text), flush=True)


def waited_line(events, samples, epoch_us):
    """What the machine added: the processor wait taken off the frames and silences, apart from the app's time."""
    frames = [_own(e["totalMs"], e["startUs"], samples, ("ui", "raster"))[1] for e in perf_frames.slow_frames(events)]
    gaps = [_own(ms, start, samples, ("ui",))[1] for ms, start in _gaps(events, epoch_us)]
    return ("processor wait taken off: slow frames worst %d ms total %d ms, UI silences worst %d ms total %d ms"
            % (max(frames, default=0), sum(frames), max(gaps, default=0), sum(gaps)))


def frame_lines(events, samples):
    """One line for every frame still over the limit after the wait is taken off: its phases, how long each
    thread group ran inside it and what the app reported there."""
    out = []
    for e in perf_frames.slow_frames(events):
        own, waited = _own(e["totalMs"], e["startUs"], samples, ("ui", "raster"))
        if own <= perf_frames.FRAME_MS:
            continue
        times = perf_frames.thread_times(samples, e["startUs"], e["startUs"] + e["totalMs"] * 1000)
        out.append("frame own %d of %d ms at %d: wait %d, build %d, queue %d, raster %d; ran %s"
                   % (own, e["totalMs"], e["startUs"], e.get("waitMs", 0), e.get("buildMs", 0),
                      e.get("queueMs", 0), e.get("rasterMs", 0),
                      ", ".join("%s %d" % (g, v[0]) for g, v in sorted(times.items()))))
    return out


# START_RUN
# purpose: Server, accounts and rooms, app, sign-in, scroll the list off its top, stream, verdict.
# input: parsed arguments. output: rc of verdict(), 2 when the stream did not reach its rate or rooms.
# sideEffects: files under --work (emptied first); own server, app and console processes, stopped at the end.
# END_RUN
def run(a):
    import perf_switch
    import seed_rooms
    from generated import ids_g, inspect_g

    plan = burst_core.plan_from_schema(SCHEMA)
    room_row = ids_g.SEMANTICS_IDS["chatlist"]["room-row"]
    for path in (a.bundle, a.console, a.hs_bin):
        if not os.path.exists(path):
            raise SystemExit("chat_burst_load: missing %s" % path)
    app = perf_switch.Inspect()
    if app.request(inspect_g.INSPECT_SEMANTICS, timeout=5)[0] != 0:
        raise SystemExit("chat_burst_load: something already answers at %s" % app.base)
    work = os.path.abspath(a.work)
    shutil.rmtree(work, ignore_errors=True)
    os.makedirs(work)
    home, accounts = os.path.join(work, "home"), os.path.join(work, "accounts")
    server, session, sampler = None, {}, None
    # A desktop session keeps its runtime directory in memory. Without one the app
    # writes its notification cache to the disk, and the run would measure that disk.
    runtime = tempfile.mkdtemp(prefix="chat-burst-", dir="/dev/shm")
    try:
        server, hs, token_file = perf_switch.start_server(a.hs_bin, work)
        seed_rooms.seed(hs, token_file, accounts, plan["rooms"], 2)
        with open(accounts) as f:
            (user, password), (peer, peer_password) = [line.rstrip("\n").split("=", 1) for line in f]
        started = subprocess.run(measure_prefix() + ["bash", SESSION, a.bundle, home, a.display],
                                 env=dict(os.environ, STAND_ALLOW_UNSTAMPED="1", XDG_RUNTIME_DIR=runtime,
                                          BARECHAT_PERF_STALL_MS=str(perf_frames.PAUSE_MS)),
                                 capture_output=True, text=True, timeout=300)
        if started.returncode:
            raise SystemExit("chat_burst_load: the app did not start: %s" % started.stderr.strip()[-400:])
        words = dict(w.split("=", 1) for w in started.stdout.split() if "=" in w)
        session = {k: int(words[k]) for k in ("pid", "drs", "dbus", "keyring", "xvfb")}
        end = time.monotonic() + 180
        while app.request(inspect_g.INSPECT_SEMANTICS, timeout=10)[0] != 200:
            if time.monotonic() > end:
                raise SystemExit("chat_burst_load: the inspect server never answered")
            time.sleep(1)
        app.wait(perf_switch.LOGIN_FIELD, 180)
        app.login(hs, user, password)
        app.wait(room_row, 300)
        time.sleep(15)  # the first sync and its recomputations are not part of the stream
        nodes = app.request(inspect_g.INSPECT_SEMANTICS)[1].get("nodes", [])
        lists = [n for n in nodes if "scrollUp" in n.get("actions", [])]
        if not lists:
            raise SystemExit("chat_burst_load: the chat list does not scroll, its position cannot be judged")
        app.request(inspect_g.INSPECT_SCROLL, {"id": lists[0]["id"], "action": "scrollUp"})
        time.sleep(5)
        rows = seed_rooms._call(hs, "POST", seed_rooms.peer_core.path("login"),
                                body=seed_rooms.peer_core.login_body(peer, peer_password))
        rooms = seed_rooms._call(hs, "GET", "/joined_rooms", rows["access_token"])["joined_rooms"]
        seen_before = len(trace_lines(home))
        sampler = Sampler(session["pid"])
        sampler.start()
        time.sleep(0.2)
        seconds = int(a.minutes * 60)
        note("stream: %d messages a minute into %d rooms for %d s" % (plan["per_minute"], len(rooms), seconds))
        env = {k: v for k, v in os.environ.items() if k.lower() not in ("http_proxy", "https_proxy", "all_proxy")}
        sent = subprocess.run([a.console, "burst", peer, "-", str(plan["per_minute"]), str(seconds)] + rooms,
                              env=dict(env, BARECHAT_HS=hs), input=peer_password + "\n",
                              capture_output=True, text=True, timeout=seconds * 2 + 300)
        time.sleep(3)
        sampler.done.set()
        sampler.join(5)
        app_group = cgroup_of(session["pid"])
        answer = next((json.loads(x) for x in reversed(sent.stdout.splitlines()) if x.startswith("{")), {})
        lines = trace_lines(home)[seen_before:]
        with open(os.path.join(work, "perf-trace.jsonl"), "w") as f:
            f.writelines(lines)
        events = list(perf_frames.parse(lines))
        with open(os.path.join(work, "samples.json"), "w") as f:
            json.dump(sampler.samples, f)
        epoch_us = monotonic_epoch_us()
        rc, figures, problems = verdict(events, sampler.samples, a.minutes, epoch_us)
        per_minute = answer.get("per_minute", 0)
        reached = sum(1 for n in (answer.get("rooms") or {}).values() if n)
        note("sent %s failed %s, %.0f a minute, rooms %d" %
             (answer.get("sent"), answer.get("failed"), per_minute, reached))
        if not RATE_BAND[0] <= per_minute <= RATE_BAND[1] or reached != plan["rooms"]:
            rc, problems = 2, problems + ["not measured: the stream was %.0f a minute into %d rooms %s"
                                          % (per_minute, reached, answer.get("error", ""))]
        if not _alive(session["pid"]):
            rc, problems = 1, problems + ["the app exited during the stream"]
        note("figures " + json.dumps(figures, sort_keys=True))
        note("load average %.1f %.1f %.1f" % os.getloadavg())
        note("group: app %s; server and generator %s" % (app_group, cgroup_of("self")))
        note(waited_line(events, sampler.samples, epoch_us))
        for line in frame_lines(events, sampler.samples):
            note(line)
        for p in problems:
            note("over: " + p)
        note("RESULT %s trace %s" % (("OK", "FAIL", "NOT MEASURED")[rc], os.path.join(work, "perf-trace.jsonl")))
        return rc
    finally:
        if sampler:
            sampler.done.set()
        stop_session(session)
        shutil.rmtree(runtime, ignore_errors=True)
        if server:
            perf_switch.stop(server)
        if os.path.exists(accounts):
            os.unlink(accounts)


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--self-test", action="store_true")
    ap.add_argument("--minutes", type=float, default=10)
    ap.add_argument("--bundle", default=os.path.join(ROOT, "build", "linux", "x64", "release", "bundle"))
    ap.add_argument("--console", default=os.path.join(ROOT, "native", "barechat_core", "target", "release", "bc_console"))
    ap.add_argument("--hs-bin", default=os.environ.get("MATRIX_HS_BIN") or "/var/lib/barechat-autobuild/bin/matrix-hs")
    ap.add_argument("--display", default=":86")
    ap.add_argument("--work", default=os.path.join(os.environ.get("TMPDIR", "/tmp"), "chat-burst-load"))
    a = ap.parse_args(argv)
    if a.self_test:
        return self_test()
    try:
        return run(a)
    except SystemExit as e:
        if isinstance(e.code, str):
            note(e.code)
            return 2
        raise


if __name__ == "__main__":
    sys.exit(main())
