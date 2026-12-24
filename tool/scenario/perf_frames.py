#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_AI_HEADER
# purpose: Judge a long performance run: how long the UI isolate stood inside native calls, and for every frame
#   over 100 ms what took it (which phase; whether the thread ran, waited for a processor or slept; which code the
#   samples of that stretch were in).
# intent: A count of slow frames says nothing on a loaded machine without a GPU; each one has to be named.
# context: Frames come from the app's `frame_slow` lines (startUs on the monotonic clock), threads from samples of
#   /proc/PID/task/TID/schedstat and code from `perf script` of a recording on the same clock. Used by perf_soak.py.
# PUBLIC_API: blocked(events), blocked_times(events, samples, epoch_us), stalled(events), slow_frames(events), silences(events, epoch_us),
#   explain_silence(event, times, stacks, ours), thread_times(samples, start, end),
#   app_symbols(lines), perf_samples(lines, windows, app), classify(stack, ours), explain(frame, times, stacks, ours)
# END_AI_HEADER
"""Analysis of a soak run's trace, thread samples and perf samples."""
import bisect
import collections
import datetime
import json
import re

FRAME_MS = 100
BLOCKED_MS = 200
# The window may stand still this long at most; every stall over PAUSE_MS gets its cause named.
PAUSE_LIMIT_MS = 500
PAUSE_MS = 100

# What a sample was doing, by the first rule that matches anywhere in its stack; order matters.
_RULES = (
    ("inspect server of the measurement", re.compile(r"DevInspect|_dumpSemantics")),
    ("garbage collection", re.compile(r"Scavenge|GCMarker|GCSweep|GCCompact|Heap::Collect|MarkingVisitor")),
    ("semantics tree", re.compile(r"[Ss]emantics")),
    ("layout (text included)", re.compile(r"performLayout|flushLayout|TextPainter|Paragraph|computeDryLayout|getDryLayout")),
    ("widget build", re.compile(r"buildScope|performRebuild|inflateWidget|updateChild")),
    ("painting widgets", re.compile(r"flushPaint|paintChild|\.paint\b|_paint\b|flushCompositingBits|compositeFrame")),
)
_NO_GPU = "GL drawing on the processor (no GPU)"
_GL = re.compile(r"swrast|llvmpipe|lavapipe|gallium|libLLVM|_dri\.so|libGLX_mesa|libEGL_mesa")


def parse(lines):
    for line in lines:
        try:
            e = json.loads(line)
        except ValueError:
            continue
        if isinstance(e, dict) and "k" in e:
            yield e


def own_ms(event):
    """The call's time less what it stood waiting for a processor (waitMs, counted by the app)."""
    return event.get("ms", 0) - event.get("waitMs", 0)


# START_BLOCKED
# purpose: The native calls that held the UI isolate over BLOCKED_MS, a wait for a processor not counted: that is
#   the machine's load, not the call.
# input: events in time order. output: {call: worst ms of the call's own time}. A finished call (ffi_slow)
#   replaces the watchdog's reports about it (ffi_blocked); a call that never returned is taken whole.
# END_BLOCKED
def blocked(events):
    out, running = {}, {}

    def count(call, ms):
        if ms > BLOCKED_MS:
            out[call] = max(out.get(call, 0), ms)

    for e in events:
        if e["k"] == "ffi_blocked":
            call = str(e.get("call", "?"))
            running[call] = max(running.get(call, 0), e.get("ms", 0))
        elif e["k"] == "ffi_slow":
            call = str(e.get("call", "?"))
            running.pop(call, None)
            count(call, own_ms(e))
    for call, ms in running.items():
        count(call, ms)
    return out


# START_BLOCKED_TIMES
# purpose: Say what the UI thread did during every native call over BLOCKED_MS: ran, waited for a processor or
#   slept (a lock, disk or network). input: events; samples as for thread_times; epoch_us — monotonic us minus
#   wall-clock us. output: one dict per finished call; run/wait/asleep are None when the samples miss its window.
# END_BLOCKED_TIMES
def blocked_times(events, samples, epoch_us):
    out = []
    for e in events:
        if e["k"] != "ffi_slow" or e.get("ms", 0) <= BLOCKED_MS:
            continue
        end = int(datetime.datetime.fromisoformat(e["t"]).timestamp() * 1e6 + epoch_us)
        got = thread_times(samples, end - e["ms"] * 1000, end).get("ui")
        run, wait = got if got else (None, None)
        # The app's own count of the wait is exact for the call; the samples only interpolate it.
        wait = e.get("waitMs", wait)
        out.append({"call": e.get("call"), "ms": e["ms"], "msWithoutProcessorWait": None if wait is None else
                    round(e["ms"] - wait), "net": e.get("phase"), "during": e.get("during"),
                    "uiRunMs": None if run is None else round(run),
                    "uiWaitProcessorMs": None if wait is None else round(wait),
                    "uiAsleepMs": None if run is None or wait is None else
                    round(max(0.0, e["ms"] - run - wait))})
    return out


def stalled(events):
    """Longest silence of the UI isolate outside native calls, ms, from the watchdog; 0 when there was none."""
    return max((e.get("ms", 0) for e in events if e["k"] in ("ui_stalled", "loop_late")), default=0)


def slow_frames(events):
    return [e for e in events if e["k"] == "frame_slow" and e.get("totalMs", 0) > FRAME_MS and "startUs" in e]


# START_SILENCES
# purpose: The stretches the UI isolate did not turn over (the watchdog's `loop_late`, written when it is over).
# input: events; epoch_us — monotonic us minus wall-clock us. output: (event, start_us, end_us) over PAUSE_MS.
# END_SILENCES
def silences(events, epoch_us):
    out = []
    for e in events:
        if e["k"] == "loop_late" and e.get("ms", 0) > PAUSE_MS:
            end = int(datetime.datetime.fromisoformat(e["t"]).timestamp() * 1e6 + epoch_us)
            out.append((e, end - e["ms"] * 1000, end))
    return out


# START_EXPLAIN_SILENCE
# purpose: Tell a silence the app is to blame for (its own work) from one the machine caused.
# input: event; times — thread_times of its window; stacks — UI thread stacks sampled in it; ours as for classify.
# output: dict: ms, run/wait/asleep of the UI thread, kind, and for own work the labels and the commonest stack.
# END_EXPLAIN_SILENCE
def explain_silence(event, times, stacks, ours):
    got = times.get("ui")
    out = {"t": event.get("t"), "ms": event["ms"], "during": event.get("during"), "net": event.get("phase")}
    if not got:
        return dict(out, kind="thread not sampled")
    run, wait = got
    asleep = max(0.0, event["ms"] - run - wait)
    out.update(uiRunMs=round(run), uiWaitProcessorMs=round(wait), uiAsleepMs=round(asleep))
    if run < PAUSE_MS:
        return dict(out, kind="waiting for a processor" if wait >= asleep else "asleep")
    out["kind"] = "own work"
    out["labels"] = collections.Counter(classify(s, ours) for s in stacks).most_common(4)
    if stacks:
        top = collections.Counter(tuple(f[0] for f in s[:12]) for s in stacks).most_common(1)[0][0]
        out["stack"] = list(top)
    return out


# START_THREAD_TIMES
# purpose: Time each thread group ran and waited for a processor inside a window.
# input: samples — list of (time_us, {group: (run_ns, wait_ns)}) in time order, cumulative counters; the window in
#   us. output: {group: (run_ms, wait_ms)}, interpolated between the samples around the window's ends; {} when
#   the samples do not cover it.
# END_THREAD_TIMES
def thread_times(samples, start, end):
    times = [s[0] for s in samples]
    if not samples or start < times[0] or end > times[-1]:
        return {}

    def at(t):
        i = bisect.bisect_left(times, t)
        if times[i] == t or i == 0:
            return samples[i][1]
        (t0, a), (t1, b) = samples[i - 1], samples[i]
        f = (t - t0) / (t1 - t0)
        return {g: (a.get(g, v)[0] + (v[0] - a.get(g, v)[0]) * f, a.get(g, v)[1] + (v[1] - a.get(g, v)[1]) * f)
                for g, v in b.items()}

    lo, hi = at(start), at(end)
    # Threads come and go: a group whose counter fell lost a thread, not time.
    return {g: (max(0.0, v[0] - lo.get(g, v)[0]) / 1e6, max(0.0, v[1] - lo.get(g, v)[1]) / 1e6)
            for g, v in hi.items()}


# START_APP_SYMBOLS
# purpose: Name addresses of the stripped Dart library from the symbol file of the same build.
# input: `nm -n` lines of app.linux-x64.symbols. output: offset -> symbol name, or None before the first one.
# END_APP_SYMBOLS
def app_symbols(lines):
    starts, names = [], []
    for line in lines:
        parts = line.rstrip("\n").split(" ", 2)
        if len(parts) == 3 and parts[1] in ("t", "T") and parts[0]:
            starts.append(int(parts[0], 16))
            names.append(parts[2])

    def name(offset):
        i = bisect.bisect_right(starts, offset) - 1
        return names[i] if i >= 0 else None

    return name


# START_PERF_SAMPLES
# purpose: Pick from `perf script -F tid,time,ip,sym,dso,dsoff` output the samples that fall into any window.
# input: lines; windows — sorted, possibly overlapping (start_us, end_us); app — app_symbols() or None. output:
#   one list per window of (tid, [(symbol, dso), ...] leaf first).
# END_PERF_SAMPLES
def perf_samples(lines, windows, app=None):
    out = [[] for _ in windows]
    starts = [w[0] for w in windows]
    longest = max((w[1] - w[0] for w in windows), default=0)
    head = re.compile(r"^\s*(\d+)\s+(\d+)\.(\d+):")
    frame = re.compile(r"^\s+[0-9a-f]+ (.*) \(([^()]*?)(?:\+0x([0-9a-f]+))?\)\s*$")
    hits, tid, stack = [], 0, []

    def flush():
        for i in hits:
            out[i].append((tid, stack))

    for line in lines:
        m = head.match(line)
        if m:
            flush()
            tid, stack = int(m.group(1)), []
            t = int(m.group(2)) * 1000000 + int(m.group(3)[:6].ljust(6, "0"))
            hits = []
            i = bisect.bisect_right(starts, t) - 1
            while i >= 0 and t - starts[i] <= longest:
                if t <= windows[i][1]:
                    hits.append(i)
                i -= 1
            continue
        if hits:
            f = frame.match(line)
            if f:
                symbol, dso, offset = f.groups()
                if app and offset and dso.endswith("/libapp.so"):
                    symbol = app(int(offset, 16)) or symbol
                stack.append((symbol, dso))
    flush()
    return out


# START_CLASSIFY
# purpose: Name what one sample was doing. input: stack leaf first; ours — class names of this app.
# output: a short label.
# END_CLASSIFY
def classify(stack, ours):
    if not stack:
        return "unknown"
    for label, rule in _RULES[:2]:
        if any(rule.search(s) for s, _ in stack):
            return label
    if any(_GL.search(d) for _, d in stack[:4]):
        return _NO_GPU
    if any("libbarechat_core" in d for _, d in stack[:8]):
        return "our code: Rust core"
    mine = None
    for s, d in stack:
        if "libapp.so" in d:
            cls = re.split(r"[.]", s.replace("new ", ""), maxsplit=1)[0]
            if cls in ours:
                mine = s
                break
    for label, rule in _RULES[2:]:
        if any(rule.search(s) for s, _ in stack):
            return label + (" under our %s" % mine if mine else "")
    if mine:
        return "our code: %s" % mine
    leaf, dso = stack[0]
    # root perf names kernel code either "[kernel.kallsyms]" or ".../kcore".
    if "kernel" in dso or dso.endswith("kcore"):
        return "kernel"
    return "%s" % dso.rsplit("/", 1)[-1]


# START_VERDICT
# purpose: The verdict of a run by the whole criterion: no native call over BLOCKED_MS and no frame over FRAME_MS
#   outside the start, the wait for a processor not counted.
# input: calls — blocked(); frames — explain() results outside the start. output: (lines to print, rc 0 or 1).
#   A frame loses the processor wait of the thread of its longest phase, nothing when that thread was not sampled.
#   Frames drawn by the processor for want of a GPU are a property of the stand, not the verdict (software_drawn);
#   the count before and after taking them out is printed.
# END_VERDICT
def verdict(calls, frames):
    long, drawn = [], []
    for f in frames:
        group = "raster" if f["phase"] == "raster" else "ui"
        own = f["totalMs"] - f["cpu"].get(group, {}).get("waitMs", 0)
        if own > FRAME_MS:
            (drawn if software_drawn(f) else long).append(own)
    lines = ["frames over %d ms: %d, of them drawn by the processor (no GPU) %d, longest %d ms; in the verdict %d" % (
        FRAME_MS, len(long) + len(drawn), len(drawn), max(drawn, default=0), len(long))]
    failed = []
    if calls:
        failed.append("native calls over %d ms: %s" % (BLOCKED_MS, json.dumps(calls)))
    if long:
        failed.append("frames over %d ms: %d, longest %d ms" % (FRAME_MS, len(long), max(long)))
    if failed:
        lines.append("SOAK FAIL, processor wait not counted: " + "; ".join(failed))
    else:
        lines.append("SOAK PASS: no native call over %d ms and no frame over %d ms outside the start, "
                     "processor wait not counted" % (BLOCKED_MS, FRAME_MS))
    return lines, 1 if failed else 0


# START_SOFTWARE_DRAWN
# purpose: Whether a slow frame is slow because the processor drew it: the raster thread is measured computing GL
#   on the processor. A raster thread that slept or waited leaves the frame in the verdict, whatever its phase.
# input: frame — explain() result. output: bool.
#   Both the frame's own raster and the wait for the previous frame's one are time of the raster thread; it must
#   have run for half of them, and what is left of the frame must be within FRAME_MS by itself.
# END_SOFTWARE_DRAWN
def software_drawn(frame):
    raster = frame["phases"]["raster"] + frame["phases"]["waiting for the raster thread"]
    if frame["phase"] not in ("raster", "waiting for the raster thread"):
        return False
    run = frame["cpu"].get("raster", {}).get("runMs", 0)
    top = frame["labels"].get("raster") or [("", 0)]
    return top[0][0] == _NO_GPU and run >= 0.5 * raster and frame["totalMs"] - raster <= FRAME_MS


# START_EXPLAIN
# purpose: Say what one slow frame was spent on.
# input: frame — its trace line; times — thread_times of its window; stacks — its perf samples; ui, raster — tids.
# output: dict: phase (the longest), ms per phase, cpu per thread group, top labels per group, cause (one line).
# END_EXPLAIN
def explain(frame, times, stacks, ours, ui, raster):
    phases = {"waiting before build": frame.get("waitMs", 0), "build+layout+paint (UI thread)": frame.get("buildMs", 0),
              "waiting for the raster thread": frame.get("queueMs", 0), "raster": frame.get("rasterMs", 0)}
    phase = max(phases, key=phases.get)
    group = "raster" if phase == "raster" else "ui"
    labels = collections.defaultdict(collections.Counter)
    for tid, stack in stacks:
        labels["ui" if tid == ui else "raster" if tid == raster else "other"][classify(stack, ours)] += 1
    total = max(1, frame.get("totalMs", 1))
    run, wait = times.get(group, (0.0, 0.0))
    others = times.get("other", (0.0, 0.0))
    if not times:
        state = "thread not sampled"
    elif wait >= run and wait >= 0.3 * total:
        state = "waiting for a processor"
    elif run >= 0.5 * total:
        state = "running"
    elif group == "raster" and others[0] + others[1] >= 0.5 * total:
        state = "waiting for GL worker threads"
    else:
        state = "running %d%%, waiting for a processor %d%%, asleep the rest" % (100 * run / total, 100 * wait / total)
    pick = labels.get(group) or (labels.get("other") if group == "raster" else None)
    what = pick.most_common(1)[0][0] if pick else "no samples"
    return {
        "totalMs": frame.get("totalMs"), "phase": phase, "phases": phases,
        "cpu": {g: {"runMs": round(v[0]), "waitMs": round(v[1])} for g, v in times.items()},
        "labels": {g: c.most_common(4) for g, c in labels.items()},
        "cause": "%s; %s thread %s; %s" % (phase, group, state, what),
    }
