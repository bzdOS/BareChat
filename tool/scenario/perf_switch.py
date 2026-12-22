#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_AI_HEADER
# purpose: Measure on a live app how long the UI stands still when the account is switched and a room is opened on a
#   large account: own matrix server on 127.0.0.1, seeded rooms, two accounts signed in through the app, switches
#   through the account sheet, verdict from the app's own trace.
# intent: One script for Linux and macOS: the app is driven through its inspect server (127.0.0.1:9770), elements
#   are found by the schema's semantics ids, nothing depends on the desktop.
# context: The app must be built with --dart-define=BARECHAT_INSPECT=true, run with a fresh profile (at the sign-in
#   screen) and in a window wide enough for the list to stay beside an open room. It is started by --app or by
#   hand. The server is a matrix-hs binary (--server-bin / MATRIX_HS_BIN), started on a free port with an empty
#   data directory and stopped by its pid. Passwords never reach argv, stdout or stderr.
# PUBLIC_API: Inspect, run_switches(app, switches), main(argv)
# END_AI_HEADER
"""Run: python3 tool/scenario/perf_switch.py --rooms 210 [--app CMD] [--server-bin matrix-hs]"""
import argparse
import json
import os
import shlex
import shutil
import socket
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request

import perf_verdict
import seed_rooms
from generated import ids_g, inspect_g

IDS = ids_g.SEMANTICS_IDS
SWITCH_BUTTON = IDS["account-switch"]["account-switch-open"]
ROOM_ROW = IDS["chatlist"]["room-row"]
ACCOUNT_ROW = IDS["account-switch"]["account-switch-rows"]
LOGIN_FIELD = IDS["login"]["homeserver"]


class Inspect:
    """The app's inspect server."""

    def __init__(self, base=inspect_g.INSPECT_BASE):
        self.base = base
        self._open = urllib.request.build_opener(urllib.request.ProxyHandler({})).open

    # START_REQUEST
    # purpose: One request. input: path, JSON body (POST when given). output: (status, parsed JSON); status 0 when
    #   the app does not answer.
    # END_REQUEST
    def request(self, path, body=None, timeout=60):
        req = urllib.request.Request(self.base + path, data=None if body is None else json.dumps(body).encode())
        try:
            with self._open(req, timeout=timeout) as r:
                return r.status, json.loads(r.read() or b"{}")
        except urllib.error.HTTPError as e:
            return e.code, {}
        except (OSError, ValueError):
            return 0, {}

    def has(self, identifier):
        _, reply = self.request(inspect_g.INSPECT_SEMANTICS)
        return any(n.get("identifier") == identifier for n in reply.get("nodes", []))

    def wait(self, identifier, secs=180):
        end = time.monotonic() + secs
        while not self.has(identifier):
            if time.monotonic() > end:
                raise SystemExit("perf_switch: the app does not show %s" % identifier)
            time.sleep(1)

    def tap(self, identifier, index=0):
        status, _ = self.request(inspect_g.INSPECT_ACTIVATE, {"identifier": identifier, "index": index, "action": "tap"})
        if status != 200:
            raise SystemExit("perf_switch: cannot tap %s [%d]: HTTP %d (window too narrow?)" % (identifier, index, status))

    def login(self, hs, user, password):
        status, reply = self.request(inspect_g.INSPECT_LOGIN, {"homeserver": hs, "username": user, "password": password})
        if status != 200 or any("NOT FOUND" in step for step in reply.get("steps", [])):
            raise SystemExit("perf_switch: sign-in of the seeded account failed: HTTP %d" % status)

    def trace(self):
        return self.request(inspect_g.INSPECT_TRACE)[1].get("recent", [])


# START_COLLECT
# purpose: Keep every stall event seen so far: /trace holds only the last lines.
# input: app, seen — dict line -> None (ordered set). output: seen.
# END_COLLECT
def collect(app, seen):
    for e in app.trace():
        line = e if isinstance(e, str) else json.dumps(e)
        if "_stall" in line:
            seen[line] = None
    return seen


# START_AWAIT_STALL
# purpose: Act, leave the app alone while the stall window is open (a poll would itself cost UI time), then wait
#   for the event. input: app, seen, event name, action. output: None; SystemExit when the event never comes.
# sideEffects: adds the events to seen.
# END_AWAIT_STALL
def await_stall(app, seen, name, action, quiet, secs=120):
    count = lambda: sum('"%s"' % name in line for line in seen)
    collect(app, seen)
    before = count()
    action()
    time.sleep(quiet)
    end = time.monotonic() + secs
    while count() <= before:
        if time.monotonic() > end:
            raise SystemExit("perf_switch: no %s in the app's trace" % name)
        time.sleep(1)
        collect(app, seen)


# START_RUN_SWITCHES
# purpose: Switch between the two signed-in accounts and open a room after each switch.
# input: app (Inspect), switches — how many. output: the stall trace lines.
# context: Accounts are listed in sign-in order and the second one is active after signing in, so the other account
#   is row 0 first and the rows then alternate.
# END_RUN_SWITCHES
def run_switches(app, switches, quiet=5):
    seen = {}
    for i in range(switches):
        def switch(row=i % 2):
            app.tap(SWITCH_BUTTON)
            app.wait(ACCOUNT_ROW, 30)
            app.tap(ACCOUNT_ROW, row)

        await_stall(app, seen, "account_switch_stall", switch, quiet)
        app.wait(ROOM_ROW)
        await_stall(app, seen, "room_open_stall", lambda: app.tap(ROOM_ROW), quiet)
    return list(seen)


def free_port():
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


# START_START_SERVER
# purpose: Start an own matrix server with an empty data directory on a free loopback port.
# input: binary, work directory. output: (process, base URL, registration-token file).
# sideEffects: a child process (the caller stops it), files under work.
# END_START_SERVER
def start_server(binary, work):
    addr = "127.0.0.1:%d" % free_port()
    token_file = os.path.join(work, "registration-token")
    env = dict(os.environ, MATRIX_HS_LISTEN=addr, MATRIX_HS_DATA_DIR=os.path.join(work, "hs"),
               MATRIX_HS_SERVER_NAME="localhost", MATRIX_HS_REGISTRATION_TOKEN_FILE=token_file)
    os.makedirs(env["MATRIX_HS_DATA_DIR"], exist_ok=True)
    with open(os.path.join(work, "hs.log"), "wb") as log:
        proc = subprocess.Popen([binary], env=env, stdout=log, stderr=log, stdin=subprocess.DEVNULL)
    hs = "http://" + addr
    end = time.monotonic() + 60
    while seed_rooms.peer_core.http_call(hs, "GET", "/_matrix/client/versions")[0] != 200:
        if proc.poll() is not None or time.monotonic() > end:
            proc.terminate()
            raise SystemExit("perf_switch: the server did not answer, see %s/hs.log" % work)
        time.sleep(0.2)
    return proc, hs, token_file


def stop(proc):
    if proc is None:
        return
    proc.terminate()
    try:
        proc.wait(30)
    except subprocess.TimeoutExpired:
        proc.kill()


# START_MAIN
# purpose: Server, seed, app, sign-ins, switches, verdict.
# input: argv. output: the verdict lines; rc 0 OK, 1 over the limit, 2 not measured (also when a step failed).
# sideEffects: own server and, with --app, the app; both stopped at the end. The trace goes to --out.
# END_MAIN
def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--rooms", type=int, default=210)
    ap.add_argument("--members", type=int, default=20)
    ap.add_argument("--switches", type=int, default=6)
    ap.add_argument("--server-bin", default=os.environ.get("MATRIX_HS_BIN") or shutil.which("matrix-hs"))
    ap.add_argument("--app", help="command that starts the app; without it the app is already running")
    ap.add_argument("--out", help="directory for the trace and logs (default: a new temporary one)")
    a = ap.parse_args(argv)
    if not a.server_bin:
        ap.error("no matrix-hs binary: give --server-bin or MATRIX_HS_BIN")
    work = a.out or tempfile.mkdtemp(prefix="bc-perf-")
    os.makedirs(work, exist_ok=True)
    server = app_proc = None
    app = Inspect()
    try:
        if a.app and app.request(inspect_g.INSPECT_STATE, timeout=5)[0]:
            raise SystemExit("perf_switch: port %d is already taken by another app" % inspect_g.INSPECT_PORT)
        server, hs, token_file = start_server(a.server_bin, work)
        accounts = os.path.join(work, "accounts")
        seed_rooms.seed(hs, token_file, accounts, a.rooms, a.members)
        print("seeded rooms=%d members=%d" % (a.rooms, a.members), flush=True)
        if a.app:
            with open(os.path.join(work, "app.log"), "wb") as log:
                app_proc = subprocess.Popen(shlex.split(a.app), stdout=log, stderr=log, stdin=subprocess.DEVNULL,
                                            start_new_session=True)
        with open(accounts) as f:
            pairs = [line.rstrip("\n").split("=", 1) for line in f]
        app.wait(LOGIN_FIELD)
        app.login(hs, *pairs[0])
        app.wait(ROOM_ROW, 600)
        app.tap(SWITCH_BUTTON)
        app.wait(LOGIN_FIELD, 60)
        app.login(hs, *pairs[1])
        app.wait(ROOM_ROW, 600)
        lines = run_switches(app, a.switches)
        trace = os.path.join(work, "stalls.jsonl")
        with open(trace, "w") as f:
            f.writelines(line + "\n" for line in lines)
        code, report = perf_verdict.verdict(lines, a.switches)
        print("\n".join(report))
        print("trace: %s" % trace)
        return code
    finally:
        if app_proc is not None:
            try:
                os.killpg(app_proc.pid, 15)
            except ProcessLookupError:
                pass
        stop(server)


if __name__ == "__main__":
    try:
        sys.exit(main())
    except SystemExit as e:
        if isinstance(e.code, str):
            print(e.code, file=sys.stderr)
            print("PERF NOT MEASURED")
            sys.exit(2)
        raise
