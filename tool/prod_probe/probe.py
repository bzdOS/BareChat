#!/usr/bin/env python3
"""Walk the owner's real path against a live homeserver with the real core.

Steps (each is one bc_console call that prints one JSON line):
  first_sync  -> login + first /sync + rooms usable
  open_rooms  -> K rooms: members + last N history events, timed per room
  roundtrip   -> send in the probe room, receive via a second session
  revoke      -> optional, off by default (PROBE_REVOKE=1)

Everything environment-specific comes from env (see README.md).
"""
import json
import os
import re
import subprocess
import sys
import tempfile
import time

HERE = os.path.dirname(os.path.abspath(__file__))
# Temporary thresholds — replace from the schema once it carries them.
DEFAULT_THRESHOLDS = {
    "login_ms": 10000, "first_sync_ms": 30000, "rooms_usable_ms": 60000,
    "room_open_ms": 5000, "roundtrip_ms": 20000, "step_overall_ms": 120000,
}
DEDUPE_WINDOW_S = 3600
STEP_NAME = {"first-sync": "first_sync", "open-room": "open_rooms", "roundtrip": "roundtrip", "revoke-check": "revoke"}


def load_thresholds(path):
    t = dict(DEFAULT_THRESHOLDS)
    if path and os.path.exists(path):
        with open(path) as f:
            t.update(json.load(f))
    return t


def build_cmd(console, verb, args):
    """Command line for bc_console. Credentials are never part of it: the
    token is read by bc_console from BC_TOKEN_FILE (env), not from argv."""
    return [console, verb] + [str(a) for a in args]


def run_console(console, verb, args, env, timeout_s):
    t0 = time.monotonic()
    try:
        p = subprocess.run(build_cmd(console, verb, args), env=env, capture_output=True,
                           text=True, timeout=timeout_s, stdin=subprocess.DEVNULL)
    except subprocess.TimeoutExpired:
        return {"step": STEP_NAME.get(verb, verb), "ok": False, "ms": int((time.monotonic() - t0) * 1000),
                "detail": {"error": "timeout after %d s" % timeout_s}}
    for line in reversed(p.stdout.splitlines()):
        try:
            rec = json.loads(line)
        except ValueError:
            continue
        if isinstance(rec, dict) and "step" in rec:
            return rec
    return {"step": STEP_NAME.get(verb, verb), "ok": False, "ms": int((time.monotonic() - t0) * 1000),
            "detail": {"error": "no step line, exit %d" % p.returncode}}


def check_thresholds(step, rec, th):
    """Return a list of (step_name, reason) failures for one record."""
    d = rec.get("detail") or {}
    out = []
    if not rec.get("ok"):
        out.append((step, "failed: %s" % d.get("error", "not ok")))
        return out
    def lim(key, val, name=step):
        if val is not None and val > th[key]:
            out.append((name, "%s %d ms > %d ms" % (key, val, th[key])))
    if step == "first_sync":
        lim("login_ms", d.get("login_ms"))
        lim("first_sync_ms", d.get("first_sync_ms"))
        lim("rooms_usable_ms", d.get("rooms_usable_ms"))
    elif step == "open_rooms":
        for r in d.get("rooms", []):
            if not r.get("ok", True):
                out.append((step, "room open failed: %s" % r.get("error", "")))
            else:
                lim("room_open_ms", r.get("ms"))
    elif step == "roundtrip":
        lim("roundtrip_ms", d.get("received_ms"))
    return out


def load_state(path):
    try:
        with open(path) as f:
            return json.load(f)
    except (OSError, ValueError):
        return {}


def save_state(path, st):
    tmp = path + ".tmp"
    with open(tmp, "w") as f:
        json.dump(st, f)
    os.replace(tmp, path)


def hub_cmd(text, env):
    """`hub task add` argv; assignee, project and author come from env only."""
    return ["hub", "task", "add", text, "-p", env["PROBE_HUB_PROJECT"],
            "--assignee", env["PROBE_HUB_ASSIGNEE"], "--by", env["PROBE_HUB_BY"]]


def hub_update_cmd(task_id, text, env):
    return ["hub", "task", "update", str(task_id), "--text", text, "--by", env["PROBE_HUB_BY"]]




def guard_hub_dir(env):
    """Under test (PROBE_UNDER_TEST=1) the hub dir must be an explicit scratch
    directory inside the system temp dir; the live hub dir is always refused
    in that mode, since it is never inside the temp dir."""
    if env.get("PROBE_UNDER_TEST") != "1":
        return
    d = env.get("HUBD_TEAM_DIR", "")
    real = os.path.realpath(d) if d else ""
    tmp = os.path.realpath(tempfile.gettempdir())
    if not d or not real.startswith(tmp + os.sep):
        raise RuntimeError("refusing to file hub tasks under test: HUBD_TEAM_DIR must be a temp dir")


def file_failures(failures, state_path, env, now, runner=subprocess.run):
    """One open task per step name within an hour: later failures of the same
    step comment on it instead of opening a new one."""
    guard_hub_dir(env)
    st = load_state(state_path)
    for step, reason in failures:
        prev = st.get(step)
        if prev and now - prev["ts"] < DEDUPE_WINDOW_S:
            runner(hub_update_cmd(prev["task_id"], "prod probe: %s again: %s" % (step, reason), env), capture_output=True, text=True, env=env)
            prev["ts"] = now
            continue
        r = runner(hub_cmd("prod probe: %s: %s" % (step, reason), env), capture_output=True, text=True, env=env)
        # Hub ids are "<box>-<n>" (printed as "#box-123"); bare numbers are accepted too.
        m = re.search(r"#([A-Za-z][\w.-]*-\d+)", r.stdout or "") or re.search(r"\b([A-Za-z][\w.-]*-\d+)\b", r.stdout or "") or re.search(r"(\d+)", r.stdout or "")
        tid = m.group(1) if m else ""
        st[step] = {"task_id": tid, "ts": now}
    save_state(state_path, st)


def main(env=None):
    env = dict(os.environ if env is None else env)
    for k in ("BARECHAT_HS", "BC_TOKEN_FILE", "PROBE_ROOM_ID", "PROBE_HUB_ASSIGNEE", "PROBE_HUB_PROJECT", "PROBE_HUB_BY"):
        if not env.get(k):
            print("missing env %s" % k, file=sys.stderr)
            return 2
    console = env.get("PROBE_CONSOLE", "bc_console")
    th = load_thresholds(env.get("PROBE_THRESHOLDS", os.path.join(HERE, "thresholds.json")))
    k = int(env.get("PROBE_OPEN_ROOMS", "5"))
    n = int(env.get("PROBE_HISTORY_EVENTS", "30"))
    out_dir = env.get("PROBE_OUT_DIR", os.path.join(HERE, "out"))
    os.makedirs(out_dir, exist_ok=True)
    cap = max(1, th["step_overall_ms"] // 1000)

    records, failures = [], []
    def do(verb, args):
        rec = run_console(console, verb, args, env, cap)
        records.append(rec)
        failures.extend(check_thresholds(rec["step"], rec, th))
        return rec

    fs = do("first-sync", [])
    if fs.get("ok"):
        ids = [i for i in fs["detail"].get("room_ids", []) if i != env["PROBE_ROOM_ID"]][:k]
        if ids:
            do("open-room", [n] + ids)
        do("roundtrip", [env["PROBE_ROOM_ID"], "probe %d" % int(time.time())])
        if env.get("PROBE_REVOKE") == "1":
            do("revoke-check", [])
    for r in records:  # room ids are not secret but the list is long
        r.get("detail", {}).pop("room_ids", None)
    run = {"ts": int(time.time()), "ok": not failures, "steps": records,
           "failures": [{"step": s, "reason": r} for s, r in failures]}
    with open(os.path.join(out_dir, "probe.jsonl"), "a") as f:
        f.write(json.dumps(run) + "\n")
    if failures:
        file_failures(failures, os.path.join(out_dir, "state.json"), env, int(time.time()))
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
