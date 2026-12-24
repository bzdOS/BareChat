#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_AI_HEADER
# purpose: One command that proves (or disproves) that a chat does not hang the window on a bad network: own matrix
#   server with a large account, a bad-network proxy in front of it, the Linux release app on a private X server,
#   and a long run of opening rooms, scrolling, sending, switching accounts, closing and reopening.
# intent: The goal's condition is checked without people and without any machine but this one.
# context: The bundle must be built with --dart-define=BARECHAT_INSPECT=true (add --split-debug-info=build/symbols
#   to have the Dart code named). perf needs the right to watch the process (perf_event_paranoid); without it the
#   frames keep their phase and processor account, only the code is not named. The app is started by
#   tool/linux/stand_session.sh and driven by the schema's semantics ids through its inspect server. PASS is no
#   native call over 200 ms on the UI isolate and no frame over 100 ms outside the start, the processor wait not
#   counted; frames drawn by the processor for want of a GPU are counted on their own line. Every process started
#   here is stopped by its pid.
# PUBLIC_API: Run, main(argv)
# END_AI_HEADER
"""Run: python3 tool/scenario/perf_soak.py   (builds the release app, seeds the account, measures for 70 min;
the matrix server is matrix-hs from PATH or MATRIX_HS_BIN)"""
import argparse
import collections
import glob
import hashlib
import json
import os
import random
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import threading
import time
import urllib.parse

import bad_net
import peer_core
import perf_frames
import perf_switch
import screen_gpu
import seed_rooms
import x_input
from generated import ids_g, inspect_g

IDS = ids_g.SEMANTICS_IDS
MESSAGE_LIST = IDS["chat"]["message-list"]
COMPOSER = IDS["chat"]["chat-composer-field"]
SEND = IDS["chat"]["chat-send-button"]
ROOM_ROW = perf_switch.ROOM_ROW
HERE = os.path.dirname(os.path.abspath(__file__))
SESSION = os.path.join(HERE, "..", "linux", "stand_session.sh")
ROOM_NAME = re.compile(r"perf room \d+")


def _alive(pid):
    try:
        with open("/proc/%d/stat" % pid) as f:
            return f.read().rsplit(")", 1)[1].split()[0] != "Z"
    except OSError:
        return False


def _kill(pid, sig=signal.SIGTERM):
    try:
        os.kill(pid, sig)
    except (ProcessLookupError, PermissionError):
        pass


# START_APP_ENV
# purpose: The environment the app runs in, as on a user's desktop.
# input: runtime — this run's own directory in memory. output: the environment of stand_session.sh. A desktop has
#   XDG_RUNTIME_DIR in memory; without it the notification plugin keeps the file it rewrites under TMPDIR, and the
#   window waits for the stand's disk, which no user's window does.
# END_APP_ENV
def app_env(runtime):
    return dict(os.environ, STAND_ALLOW_UNSTAMPED="1", BARECHAT_PERF_STALL_MS=str(perf_frames.PAUSE_MS),
                XDG_RUNTIME_DIR=runtime)


def _wait_thread(pid, suffix, secs):
    """Until the process has a thread whose name ends in `suffix`."""
    end = time.monotonic() + secs
    while time.monotonic() < end:
        for comm in glob.glob("/proc/%d/task/*/comm" % pid):
            try:
                with open(comm) as f:
                    if f.read().strip().endswith(suffix):
                        return
            except OSError:
                continue
        time.sleep(0.05)
    raise SystemExit("perf_soak: the app started no %s thread" % suffix)


# START_MAKE_RUNTIME
# purpose: The run's own directory in memory, in which the session bus may not start the document portal.
# output: its path. The portal mounts runtime/doc; a run killed with its session leaves that mount dead in
#   /dev/shm until a reboot, and programs that walk the mount table fail on it. The bus reads
#   runtime/dbus-1/services before the system's service files, so the portal is never started here.
# END_MAKE_RUNTIME
def make_runtime():
    runtime = tempfile.mkdtemp(prefix="bc-soak-run-", dir="/dev/shm")
    services = os.path.join(runtime, "dbus-1", "services")
    os.makedirs(services, mode=0o700)
    with open(os.path.join(services, "org.freedesktop.portal.Documents.service"), "w") as f:
        f.write("[D-BUS Service]\nName=org.freedesktop.portal.Documents\nExec=/bin/false\n")
    return runtime


class Run:
    def __init__(self, a, work):
        self.a, self.work = a, work
        self.home = os.path.join(work, "home")
        self.runtime = make_runtime()
        self.app = perf_switch.Inspect()
        self.ui = x_input.XInput(self.app, a.display)
        self.session = {}
        self.events = []
        self.tails = {}
        self.samples = []
        self.windows = []
        self.counts = collections.Counter()
        self.failures = collections.Counter()
        self.done = {}  # phase -> (counts, failures) of that phase alone
        self.opened = set()
        self.down = True
        self.launches = 0
        self.semantics = False
        self.sampling = threading.Event()
        self.ui_seen = None
        self.idle = []
        self.recorder = None

    def note(self, text):
        print("%s %s" % (time.strftime("%H:%M:%S"), text), flush=True)

    # START_APP
    # purpose: Start the bundle on a private X server with its own home and keyring, and record it with perf.
    # output: self.session holds the pids to stop.
    # END_APP
    def start_app(self):
        self.launches += 1
        env = app_env(self.runtime)
        out = subprocess.run(["bash", SESSION, self.a.bundle, self.home, self.a.display], env=env,
                             capture_output=True, text=True, timeout=300)
        if out.returncode:
            raise SystemExit("perf_soak: the app did not start: %s" % out.stderr.strip()[-400:])
        line = dict(w.split("=", 1) for w in out.stdout.split() if "=" in w)
        self.session = {k: int(line[k]) for k in ("pid", "drs", "dbus", "keyring", "xvfb")}
        if self.a.perf:
            # A recorder attached while the engine is still making its threads can miss one, and all it starts.
            _wait_thread(self.session["pid"], ".rast", 120)
            data = os.path.join(self.work, "perf.%d.data" % self.launches)
            self.recorder = subprocess.Popen(
                [self.a.perf, "record", "-q", "-k", "CLOCK_MONOTONIC", "-F", "99", "-g", "-p",
                 str(self.session["pid"]), "-o", data], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        self.ui.reset()
        self.sampling.set()
        self.ui_seen = None
        self.sampler = threading.Thread(target=self._sample, args=(self.session["pid"],), daemon=True)
        self.sampler.start()

    # START_STOP_APP
    # purpose: Close the app as a user would end it, then the rest of its session. output: ms the app took to
    #   exit; a kill after 30 s is counted as a failure.
    # END_STOP_APP
    def stop_app(self):
        if not self.session:
            return 0
        self.sampling.clear()
        self.collect()
        self.semantics = self.semantics or bool(self.ui.view.get("semantics"))
        pid = self.session["pid"]
        started = time.monotonic()
        _kill(pid)
        while _alive(pid) and time.monotonic() - started < 30:
            time.sleep(0.05)
        took = int((time.monotonic() - started) * 1000)
        if _alive(pid):
            self.failures["app did not exit in 30 s"] += 1
            _kill(pid, signal.SIGKILL)
        if self.recorder:
            self.recorder.send_signal(signal.SIGINT)
            self.recorder.wait(120)
            self.recorder = None
        for path in glob.glob(os.path.join(self.work, "perf.%d.data" % self.launches)):
            if not os.path.getsize(path):
                os.unlink(path)
        for key in ("keyring", "drs", "dbus", "xvfb"):
            if self.session[key]:
                _kill(self.session[key])
        for key in ("xvfb", "drs"):
            end = time.monotonic() + 20
            while _alive(self.session[key]) and time.monotonic() < end:
                time.sleep(0.1)
        self.session = {}
        return took

    # START_SAMPLE
    # purpose: Every 50 ms note how long each thread group of the app ran and waited for a processor.
    # END_SAMPLE
    def _sample(self, pid):
        kinds = {}
        while self.sampling.is_set():
            total = {"ui": [0, 0], "raster": [0, 0], "other": [0, 0]}
            try:
                tids = os.listdir("/proc/%d/task" % pid)
            except OSError:
                return
            for tid in tids:
                base = "/proc/%d/task/%s/" % (pid, tid)
                try:
                    if tid not in kinds:
                        with open(base + "comm") as f:
                            name = f.read().strip()
                        kind = "ui" if int(tid) == pid or name.endswith(".ui") else \
                            "raster" if name.endswith(".rast") or "raster" in name else "other"
                        kinds[tid] = (kind, name)
                        self.threads[int(tid)] = (kind, name)
                    with open(base + "schedstat") as f:
                        run, wait = f.read().split()[:2]
                except OSError:
                    continue
                t = total[kinds[tid][0]]
                t[0] += int(run)
                t[1] += int(wait)
            now = int(time.monotonic() * 1e6)
            self.samples.append((now, {k: tuple(v) for k, v in total.items()}))
            self._watch_ui(pid, now)
            time.sleep(0.05)

    threads = {}

    # START_WATCH_UI
    # purpose: The app beats ten times a second on its UI thread; when that thread has not been scheduled for a
    #   second, note where the kernel holds it (state and wait channel). self.ui_seen: (time, timeslices).
    # END_WATCH_UI
    def _watch_ui(self, pid, now):
        base = "/proc/%d/task/%d/" % (pid, pid)
        try:
            with open(base + "schedstat") as f:
                slices = f.read().split()[2]
            if not self.ui_seen or self.ui_seen[1] != slices:
                self.ui_seen = (now, slices)
                return
            if now - self.ui_seen[0] < 1000000:
                return
            with open(base + "stat") as f:
                state = f.read().rsplit(")", 1)[1].split()[0]
            with open(base + "wchan") as f:
                wchan = f.read()
        except (OSError, IndexError):
            return
        last = self.idle[-1] if self.idle else None
        if last and last["sinceUs"] == self.ui_seen[0]:
            last["ms"] = (now - self.ui_seen[0]) // 1000
            last["where"][state + " " + wchan] += 1
        else:
            self.idle.append({"sinceUs": self.ui_seen[0], "ms": (now - self.ui_seen[0]) // 1000, "launch": self.launches,
                              "net": self.phase, "during": self.doing, "where": collections.Counter([state + " " + wchan])})

    # START_COLLECT
    # purpose: Read what the app's trace files gained since the last look, across their rotation.
    # END_COLLECT
    def collect(self):
        for path in glob.glob(self.home + "/**/perf-trace*.jsonl*", recursive=True):
            try:
                with open(path, "rb") as f:
                    inode = os.fstat(f.fileno()).st_ino
                    f.seek(self.tails.get(inode, 0))
                    data = f.read()
            except OSError:
                continue
            end = data.rfind(b"\n") + 1
            self.tails[inode] = self.tails.get(inode, 0) + end
            for e in perf_frames.parse(data[:end].decode("utf-8", "replace").splitlines()):
                e["phase"] = self.phase
                e["launch"] = self.launches
                e["during"] = self.doing
                self.events.append(e)

    phase = "setup"
    doing = "start"

    def nodes(self):
        return self.ui.nodes()

    def wait_for(self, identifier, secs):
        return self.ui.wait(identifier, secs)

    def tap(self, identifier, index=0):
        if not self.ui.tap(identifier, index):
            self.failures["tap %s: not on screen" % identifier] += 1
            return False
        return True

    # START_SCROLL
    # purpose: Wheel over the list that holds (or is) the element `identifier`. forward — towards later rows.
    #   output: False when the list did not move: it is at that end, and the caller turns round.
    # END_SCROLL
    def scroll(self, identifier, forward, times=1):
        moved = self.ui.scroll(identifier, forward, times)
        if moved:
            self.counts["scrolls"] += times
        return moved

    def rows(self, nodes):
        """[(index among room rows, room name)] of the rows on screen."""
        out = []
        for i, row in enumerate(n for n in nodes if n["identifier"] == ROOM_ROW):
            m = ROOM_NAME.search(row["text"])
            out.append((i, m.group(0) if m else None))
        return out

    # START_OPEN_ROOM
    # purpose: Open a room this cycle has not opened yet, scrolling the list on when all on screen are done.
    # END_OPEN_ROOM
    def open_room(self, seen):
        for attempt in range(80):
            nodes = self.wait_for(ROOM_ROW, 120)
            if nodes is None:
                self.failures["no room rows in 120 s"] += 1
                return False
            fresh = [(i, name) for i, name in self.rows(nodes) if name and name not in seen]
            if fresh:
                i, name = random.choice(fresh)
                self.doing = "open " + name
                if not self.tap(ROOM_ROW, i):
                    return False
                seen.add(name)
                self.opened.add(name)
                self.counts["rooms opened"] += 1
                return True
            if not self.scroll(ROOM_ROW, self.down):
                self.down = not self.down
        self.failures["no unopened room found"] += 1
        return False

    def send(self):
        if self.wait_for(COMPOSER, 60) is None:
            self.failures["no composer in 60 s"] += 1
            return
        self.doing = "send"
        if not self.ui.type_into(COMPOSER, "soak %d" % self.counts["sent"]):
            self.failures["no composer to type into"] += 1
            return
        # The button comes with the frame after the text.
        if self.wait_for(SEND, 10) is not None and self.tap(SEND):
            self.counts["sent"] += 1

    def switch(self, row):
        self.doing = "switch account"
        if not self.tap(perf_switch.SWITCH_BUTTON):
            return
        if self.wait_for(perf_switch.ACCOUNT_ROW, 60) is None:
            self.failures["no account sheet in 60 s"] += 1
            return
        if self.tap(perf_switch.ACCOUNT_ROW, row):
            self.counts["account switches"] += 1
        time.sleep(3)

    # START_CYCLE
    # purpose: One pass of the scenario: 50 different rooms with scrolling and sending, the other account and back,
    #   close and reopen. Stops early when the phase's time is over.
    # END_CYCLE
    def cycle(self, deadline):
        seen = set()
        for n in range(50):
            if time.monotonic() > deadline:
                return
            if self.open_room(seen):
                time.sleep(random.uniform(0.5, 2.0))
                if n % 3 == 0:
                    self.doing = "scroll messages"
                    if not self.scroll(MESSAGE_LIST, False, times=2):
                        self.scroll(MESSAGE_LIST, True, times=2)
                if n % 4 == 0:
                    self.send()
            if n % 10 == 9:
                self.doing = "scroll room list"
                self.scroll(ROOM_ROW, self.down, times=4)
            self.collect()
        self.switch(self.counts["account switches"] % 2)
        for _ in range(3):
            if self.open_room(set()):
                time.sleep(1)
        self.switch(self.counts["account switches"] % 2)
        self.collect()
        self.doing = "close"
        took = self.stop_app()
        self.counts["closes"] += 1
        self.counts["close ms max"] = max(self.counts["close ms max"], took)
        self.doing = "reopen"
        self.start_app()
        started = time.monotonic()
        if self.wait_for(ROOM_ROW, 600) is None:
            raise SystemExit("perf_soak: no room list 600 s after reopening")
        self.counts["reopen ms max"] = max(self.counts["reopen ms max"], int((time.monotonic() - started) * 1000))

    # START_SWITCH_SCENE
    # purpose: The other account, then five of its rooms one after another. Nothing else: no sending, no restart.
    # END_SWITCH_SCENE
    def switch_scene(self, deadline):
        self.switch(self.counts["account switches"] % 2)
        seen = set()
        for _ in range(5):
            if time.monotonic() > deadline:
                break
            if self.open_room(seen):
                time.sleep(random.uniform(1.0, 2.0))
            self.collect()

    def run_phase(self, name, secs, net):
        if not secs:
            return
        net.bad = name == "bad"
        self.phase = name
        self.counts, self.failures = collections.Counter(), collections.Counter()
        self.done[name] = (self.counts, self.failures)
        self.note("phase %s network, %d s" % (name, secs))
        deadline = time.monotonic() + secs
        report_at = time.monotonic() + min(secs, 600)
        while time.monotonic() < deadline:
            (self.switch_scene if self.a.scene == "switch" else self.cycle)(min(deadline, report_at))
            if time.monotonic() >= report_at:
                self.collect()
                self.note("interim: " + json.dumps(self.summary(name), ensure_ascii=False))
                report_at = time.monotonic() + 600
        self.collect()

    def summary(self, phase):
        events = [e for e in self.events if e.get("phase") == phase]
        frames = perf_frames.slow_frames(events)
        counts, failures = self.done.get(phase, ({}, {}))
        return {"ffi over 200 ms": perf_frames.blocked(events), "ui silent ms max": perf_frames.stalled(events),
                "frames over 100 ms": len(frames), "frame ms max": max((f["totalMs"] for f in frames), default=0),
                "done": dict(counts), "failed steps": dict(failures)}


def our_classes(tree):
    out = set()
    for path in glob.glob(os.path.join(tree, "lib", "**", "*.dart"), recursive=True):
        with open(path, encoding="utf-8", errors="replace") as f:
            out.update(re.findall(r"^(?:abstract |final |sealed |base )*(?:class|mixin|extension) (\w+)", f.read(), re.M))
    return out


# START_ATTRIBUTE
# purpose: Name the cause of every slow frame and every silence of the UI isolate, from the thread samples and the
#   perf recordings.
# input: run; perf — the perf binary or None. output: (explain() results with phase of the run,
#   explain_silence() results).
# END_ATTRIBUTE
# START_PROVENANCE
# purpose: Which code a run measured. input: bundle directory, commit (None: the SHA file the autobuild keeps
#   beside its bundle, or the bundle's BASE.txt). output: {"commit", "core sha256"}; SystemExit when either is
#   unknown: numbers of an unknown build are not a measurement.
# END_PROVENANCE
def provenance(bundle, commit=None):
    for path, pattern in ((os.path.join(bundle, "..", "SHA"), r"^([0-9a-f]{40})$"),
                          (os.path.join(bundle, "BASE.txt"), r"^commit:\s*([0-9a-f]{40})")):
        if not commit and os.path.isfile(path):
            with open(path) as f:
                found = re.search(pattern, f.read(), re.M)
            commit = found and found.group(1)
    core = os.path.join(bundle, "lib", "libbarechat_core.so")
    if not commit or not os.path.isfile(core):
        raise SystemExit("perf_soak: unknown build: give --commit and a bundle with lib/libbarechat_core.so")
    digest = hashlib.sha256()
    with open(core, "rb") as f:
        for block in iter(lambda: f.read(1 << 20), b""):
            digest.update(block)
    return {"commit": commit, "core sha256": digest.hexdigest()}


def attribute(run, perf, symbols):
    frames = sorted((e for e in perf_frames.slow_frames(run.events) if e["phase"] != "setup"),
                    key=lambda f: f["startUs"])
    quiet = [q for q in perf_frames.silences(run.events, time.monotonic() * 1e6 - time.time() * 1e6)
             if q[0]["phase"] != "setup"]
    spans = [(f["startUs"], f["startUs"] + f["totalMs"] * 1000) for f in frames] + [(a, b) for _, a, b in quiet]
    order = sorted(range(len(spans)), key=spans.__getitem__)
    windows = [spans[i] for i in order]
    stacks = [[] for _ in spans]
    if perf:
        app = None
        if symbols and os.path.isfile(symbols):
            out = subprocess.run(["nm", "-n", symbols], capture_output=True, text=True, check=True).stdout
            app = perf_frames.app_symbols(out.splitlines())
        # A recorder outside this script (a user allowed to use perf) writes *.tmp and renames when done.
        end = time.monotonic() + 180
        while glob.glob(os.path.join(run.work, "perf.*.tmp")) and time.monotonic() < end:
            time.sleep(1)
        for data in glob.glob(os.path.join(run.work, "perf.*.data")):
            proc = subprocess.Popen([perf, "script", "-i", data, "-F", "tid,time,ip,sym,dso,dsoff"],
                                    stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True, errors="replace")
            for i, got in enumerate(perf_frames.perf_samples(proc.stdout, windows, app)):
                stacks[order[i]].extend(got)
            proc.wait()
    ours = our_classes(os.path.join(HERE, "..", ".."))
    ui = {t for t, (kind, _) in run.threads.items() if kind == "ui"}
    raster = {t for t, (kind, _) in run.threads.items() if kind == "raster"}
    out = []
    for frame, window, got in zip(frames, spans, stacks):
        got = [("ui" if t in ui else "raster" if t in raster else t, s) for t, s in got]
        e = perf_frames.explain(frame, perf_frames.thread_times(run.samples, *window), got, ours, "ui", "raster")
        e.update(net=frame["phase"], during=frame.get("during"), launch=frame["launch"])
        out.append(e)
    silent = [perf_frames.explain_silence(q, perf_frames.thread_times(run.samples, a, b),
                                          [s for t, s in got if t in ui], ours)
              for (q, a, b), got in zip(quiet, stacks[len(frames):])]
    return out, silent


def chatter(hs, tokens, rooms, stop):
    n = 0
    while not stop.wait(1.0):
        n += 1
        peer_core.http_call(hs, "PUT", peer_core.API + peer_core.path("send", random.choice(rooms), "chat%d" % n),
                            random.choice(tokens), {"msgtype": "m.text", "body": "chatter %d" % n})


# START_MAIN
# purpose: Server, seed, proxy, app, sign-ins, the good and the bad phase, report.
# input: argv. output: report.json and the verdict lines; rc 0 PASS, 1 FAIL, 2 not measured.
# END_MAIN
def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--bundle", help="release bundle built with BARECHAT_INSPECT=true (default: build it from this tree)")
    ap.add_argument("--server-bin", default=os.environ.get("MATRIX_HS_BIN") or shutil.which("matrix-hs"))
    ap.add_argument("--rooms", type=int, default=220)
    ap.add_argument("--members", type=int, default=20)
    ap.add_argument("--history", type=int, default=30)
    ap.add_argument("--spaces", type=int, default=6)
    ap.add_argument("--good", type=int, default=600, help="seconds on a good network")
    ap.add_argument("--bad", type=int, default=3600, help="seconds on a bad network")
    ap.add_argument("--scene", choices=("full", "switch"), default="full",
                    help="switch: only account switching and opening rooms")
    ap.add_argument("--commit", help="full sha the --bundle was built from (default: read beside the bundle)")
    ap.add_argument("--display", default=":93")
    ap.add_argument("--screen", choices=("xvfb", "gpu"), default="xvfb",
                    help="gpu: draw on the graphics card (screen_gpu.py; needs the render group)")
    ap.add_argument("--perf", default=next(iter(sorted(glob.glob("/usr/lib/linux-tools-*/perf"))), shutil.which("perf")))
    ap.add_argument("--symbols", default="build/symbols/app.linux-x64.symbols", help="Dart symbols of the bundle")
    ap.add_argument("--out", help="directory for the report, traces and logs (default: a new temporary one)")
    a = ap.parse_args(argv)
    if not a.bundle:
        root = os.path.join(HERE, "..", "..")
        # The core from these sources: a prebuilt one would not carry the change being measured.
        subprocess.run(["flutter", "build", "linux", "--release", "--dart-define=BARECHAT_INSPECT=true",
                        "--split-debug-info=build/symbols"], cwd=root, check=True,
                       env=dict(os.environ, BARECHAT_CORE_BUILD_FROM_SOURCE="1"))
        a.bundle = os.path.join(root, "build", "linux", "x64", "release", "bundle")
        a.symbols = os.path.join(root, "build", "symbols", "app.linux-x64.symbols")
        git = lambda *args: subprocess.run(["git", "-C", root] + list(args), check=True, capture_output=True,
                                           text=True).stdout.strip()
        a.commit = git("rev-parse", "HEAD") + ("+dirty" if git("status", "--porcelain", "-uno") else "")
    if not a.server_bin:
        ap.error("no matrix-hs binary: give --server-bin or MATRIX_HS_BIN")
    measured = provenance(a.bundle, a.commit)
    print("measuring commit %s, core %s" % (measured["commit"], measured["core sha256"]))
    work = a.out or tempfile.mkdtemp(prefix="bc-soak-")
    os.makedirs(work, exist_ok=True)
    screen = None
    if a.screen == "gpu":
        screen = screen_gpu.GpuScreen(a.display, work).start()
        os.environ["PATH"] = screen_gpu.path_entry() + os.pathsep + os.environ["PATH"]
    run = Run(a, work)
    if run.app.request(inspect_g.INSPECT_STATE, timeout=5)[0]:
        raise SystemExit("perf_soak: port %d is already taken by another app" % inspect_g.INSPECT_PORT)
    server = net = None
    quiet = threading.Event()
    # A run that is stopped from outside still closes its app and removes what it made.
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(143))
    try:
        server, hs, token_file = perf_switch.start_server(a.server_bin, work)
        accounts = os.path.join(work, "accounts")
        tokens, rooms = seed_rooms.seed(hs, token_file, accounts, a.rooms, a.members, history=a.history,
                                        spaces=a.spaces)
        run.note("seeded rooms=%d members=%d messages/room=%d spaces=%d" % (a.rooms, a.members, a.history, a.spaces))
        net = bad_net.BadNet(urllib.parse.urlsplit(hs).port, seed=1)
        front = net.start()
        threading.Thread(target=chatter, args=(hs, tokens, rooms, quiet), daemon=True).start()
        with open(accounts) as f:
            pairs = [line.rstrip("\n").split("=", 1) for line in f]
        run.start_app()
        run.wait_for(perf_switch.LOGIN_FIELD, 180)
        run.ui.login(front, *pairs[0])
        run.wait_for(ROOM_ROW, 900)
        run.tap(perf_switch.SWITCH_BUTTON)
        run.wait_for(perf_switch.LOGIN_FIELD, 60)
        run.ui.login(front, *pairs[1])
        run.wait_for(ROOM_ROW, 900)
        run.collect()
        try:
            run.run_phase("good", a.good, net)
            run.run_phase("bad", a.bad, net)
        finally:
            run.stop_app()
            # Before the attribution: a run cut short there keeps what it measured.
            with open(os.path.join(work, "events.jsonl"), "w") as f:
                f.writelines(json.dumps(e) + "\n" for e in run.events)
            frames, silent = attribute(run, a.perf, a.symbols)
            report = {"phases": {p: run.summary(p) for p in ("setup", "good", "bad")},
                      **measured, "screen": a.screen, "semantics on": run.semantics,
                      "rooms opened distinct": len(run.opened), "network": net.stats, "launches": run.launches,
                      "slow frame causes": {p: collections.Counter(
                          f["cause"] for f in frames if f["net"] == p).most_common() for p in ("good", "bad")},
                      "ffi over 200 ms, ui thread": perf_frames.blocked_times(
                          run.events, run.samples, time.monotonic() * 1e6 - time.time() * 1e6),
                      "ui thread not scheduled over 1 s": run.idle, "slow frames": frames, "silences": silent}
            with open(os.path.join(work, "report.json"), "w") as f:
                json.dump(report, f, ensure_ascii=False, indent=1)
        over = perf_frames.blocked([e for e in run.events if e.get("phase") in ("good", "bad")])
        for name in ("setup", "good", "bad"):
            print("%s: %s" % (name, json.dumps(report["phases"][name], ensure_ascii=False)))
        for name in ("good", "bad"):
            for cause, n in report["slow frame causes"][name]:
                print("%s frames>100ms x%d: %s" % (name, n, cause))
        for kind, n in collections.Counter(q["kind"] for q in report["silences"]).most_common():
            print("ui silent >%d ms, %s: x%d, longest %d ms" % (
                perf_frames.PAUSE_MS, kind, n, max(q["ms"] for q in report["silences"] if q["kind"] == kind)))
        long = [q for q in report["silences"]
                if q["ms"] - q.get("uiWaitProcessorMs", 0) > perf_frames.PAUSE_LIMIT_MS]
        print("window pauses over %d ms, processor wait not counted: %d; longest raw %d ms" % (
            perf_frames.PAUSE_LIMIT_MS, len(long), max((q["ms"] for q in report["silences"]), default=0)))
        print("network: %s" % json.dumps(net.stats))
        print("report: %s/report.json" % work)
        if (a.bad and not report["phases"]["bad"]["done"].get("rooms opened")) or not run.events:
            print("SOAK NOT MEASURED")
            return 2
        lines, rc = perf_frames.verdict(over, report["slow frames"])
        print("\n".join(lines))
        return rc
    finally:
        quiet.set()
        run.stop_app()
        if screen is not None:
            screen.stop()
        # Ours by make_runtime; gvfs may still hold its mount point there, which then stays behind.
        shutil.rmtree(run.runtime, ignore_errors=True)
        if net is not None and net.port:
            net.stop()
        perf_switch.stop(server)


if __name__ == "__main__":
    try:
        sys.exit(main())
    except SystemExit as e:
        if isinstance(e.code, str):
            print(e.code, file=sys.stderr)
            print("SOAK NOT MEASURED")
            sys.exit(2)
        raise
