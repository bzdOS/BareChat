#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_LEFTOVER_CHECK_MODULE
# MODULE: leftover_check.py
# purpose: One command for scenarios and runs to call before they start and
#   after they end: it finds processes that earlier runs left behind and
#   prints one summary line. It never kills by name.
# intent: A forgotten client held a core busy for a day and a half before a
#   person noticed. A leftover is a process that looks like something our
#   tools start and began before the start moment of the current run; people's
#   and agents' sessions (claude, screen, shells) are never matched, and the
#   systemd-managed desktop buses and keyrings are skipped.
# input:
#   <start>   moment the current run started: unix seconds, or a UTC ISO time
#             such as 2026-11-17T03:00:00Z; a process older than it is a leftover
#   --kill-own <pidfile>   optional: send TERM to the pids listed in that
#             file (one per line, the run's own) and only to them, then check
# output:
#   `LEFTOVER: none` exit 0, or
#   `LEFTOVER: n=<k> pid=<first> cmd=<its command> age=<seconds>s` exit 1
#   (pid lists all pids when k > 1: pid=1,2,3 ; cmd and age are of the oldest)
#   Run-scoped mode (a leftover is only what appeared during the run):
#     leftover_check.py snapshot <file>      at the start: pid + start time of
#                                            every live process, exit 0
#     leftover_check.py check --since <file> at the end: ours-looking processes
#                                            not in the snapshot (a reused pid
#                                            has another start time, so is new)
#     leftover_check.py check --since-epoch <t>   fallback: begun at or after t
#     (--within and --kill-own work as below; old processes are only never
#     reported, never touched)
#   --within <pid>   optional: look only among descendants of that pid; in
#     `check` mode without it the root is the caller (the run's own process),
#     so another party's process of the same name on a shared host is never
#     a leftover. A daemon that went to init is still kin when it carries the
#     run's tag: the value of RUN_TAG_ENV in the environment of the checker
#     and of the process (same user only; no tag set means chain only)
#   exit 2 on a bad argument
# sideEffects: reads /proc only; with --kill-own signals the listed pids
# usedBy: [scenarios, build runners, operators]
# END_LEFTOVER_CHECK_MODULE
"""Report processes left behind by earlier runs; see the module header."""
import calendar
import os
import re
import signal
import sys
import time

# argv0 basenames of what our tools start
_ARGV0 = {"barechat", "Xvfb", "flutter_tester", "stand_relay", "stand_relay.py"}
# script basenames seen anywhere in argv (interpreter + script)
_SCRIPTS = {"stand_session.sh", "stand_relay.py", "stand_relay.sh", "stand_relay"}


# START_IS_OURS
# purpose: decide whether a command line belongs to something our tools start
def is_ours(argv):
    if not argv:
        return False
    a0 = os.path.basename(argv[0].lstrip("@"))
    if a0 in _ARGV0:
        return True
    if any(os.path.basename(a) in _SCRIPTS for a in argv[1:3]):
        return True
    joined = " ".join(argv)
    if a0 in ("dbus-daemon", "gnome-keyring-daemon"):
        # desktop-managed ones carry systemd activation or the pkcs11 component
        if "systemd" in joined or "pkcs11" in joined or "at-spi" in joined:
            return False
        if a0 == "dbus-daemon":
            return "--print-address" in joined and "--session" in joined
        return "--components=secrets" in joined
    return False
# END_IS_OURS


RUN_TAG_ENV = "LEFTOVER_RUN_TAG"


def _has_tag(proc, pid, tag):
    try:
        with open(f"{proc}/{pid}/environ", "rb") as f:
            return f"{RUN_TAG_ENV}={tag}".encode() in f.read().split(b"\0")
    except OSError:
        return False


def _parse_start(s):
    if re.fullmatch(r"\d+(\.\d+)?", s):
        return float(s)
    m = re.fullmatch(r"(\d{4})-(\d\d)-(\d\d)[T ](\d\d):(\d\d):(\d\d)(?:\.\d+)?Z?", s)
    if not m:
        raise ValueError(s)
    return float(calendar.timegm(tuple(int(x) for x in m.groups())))


def _boot_time():
    with open("/proc/stat") as f:
        for line in f:
            if line.startswith("btime "):
                return int(line.split()[1])
    raise OSError("no btime")


def _read_ppid(proc, pid):
    try:
        with open(f"{proc}/{pid}/stat") as f:
            st = f.read()
        return int(st[st.rindex(")") + 2:].split()[1])
    except (OSError, ValueError, IndexError):
        return 0


def snapshot_set(proc="/proc"):
    """Return {(pid, start ticks)} of every process now alive."""
    out = set()
    for name in os.listdir(proc):
        if not name.isdigit():
            continue
        try:
            with open(f"{proc}/{name}/stat") as f:
                st = f.read()
            out.add((int(name), int(st[st.rindex(")") + 2:].split()[19])))
        except (OSError, ValueError, IndexError):
            continue
    return out


def write_snapshot(path, proc="/proc"):
    tmp = f"{path}.tmp{os.getpid()}"
    with open(tmp, "w") as f:
        for pid, ticks in sorted(snapshot_set(proc)):
            f.write(f"{pid} {ticks}\n")
    os.replace(tmp, path)


def read_snapshot(path):
    out = set()
    with open(path) as f:
        for line in f:
            a = line.split()
            if len(a) == 2 and a[0].isdigit() and a[1].isdigit():
                out.add((int(a[0]), int(a[1])))
    return out


def scan(start, within=None, proc="/proc", known=None, since_epoch=None):
    """Return [(pid, cmd, started)] of our-looking processes.

    Legacy: begun before start. With known (a snapshot set): those whose
    (pid, start ticks) is not in it. With since_epoch: begun at or after it."""
    btime, tck = _boot_time(), os.sysconf("SC_CLK_TCK")
    me = os.getpid()
    skip = {me, os.getppid()}
    out = []
    ppid = {}
    for name in os.listdir(proc):
        if not name.isdigit() or int(name) in skip:
            continue
        try:
            with open(f"{proc}/{name}/cmdline", "rb") as f:
                argv = [x.decode("utf-8", "replace") for x in f.read().split(b"\0") if x]
            with open(f"{proc}/{name}/stat") as f:
                st = f.read()
            fields = st[st.rindex(")") + 2:].split()
            ticks = int(fields[19])
            started = btime + ticks / tck
            ppid[int(name)] = int(fields[1])
        except (OSError, ValueError, IndexError):
            continue
        if within is not None:
            q, ok = int(name), False
            for _ in range(64):
                q = ppid.get(q) or _read_ppid(proc, q)
                if q == within:
                    ok = True
                    break
                if not q or q == 1:
                    break
            tag = os.environ.get(RUN_TAG_ENV)
            if not ok and not (tag and _has_tag(proc, name, tag)):
                continue
        if known is not None:
            fresh = (int(name), ticks) not in known
        elif since_epoch is not None:
            fresh = started >= since_epoch
        else:
            fresh = started < start
        if is_ours(argv) and fresh:
            out.append((int(name), " ".join(argv)[:120], started))
    return sorted(out, key=lambda t: t[2])


def main(argv):
    kill = None
    within = None
    known = None
    since_epoch = None
    args = list(argv)
    if args and args[0] == "snapshot":
        if len(args) != 2:
            print("usage: leftover_check.py snapshot <file>", file=sys.stderr)
            return 2
        write_snapshot(args[1])
        print(f"LEFTOVER: snapshot of {len(read_snapshot(args[1]))} processes")
        return 0
    if args and args[0] == "check":
        del args[0]
        for flag in ("--since", "--since-epoch"):
            if flag in args:
                i = args.index(flag)
                try:
                    val = args[i + 1]
                    if flag == "--since":
                        known = read_snapshot(val)
                    else:
                        since_epoch = _parse_start(val)
                except (IndexError, OSError, ValueError):
                    print(f"usage: leftover_check.py check --since <file> | --since-epoch <t> [--kill-own <pidfile>] [--within <pid>]", file=sys.stderr)
                    return 2
                del args[i:i + 2]
        if known is None and since_epoch is None:
            print("leftover_check: check needs --since or --since-epoch", file=sys.stderr)
            return 2
        args.insert(0, "0")
        if "--within" not in args:
            args += ["--within", str(os.getppid())]
    if "--within" in args:
        i = args.index("--within")
        try:
            within = int(args[i + 1])
        except (IndexError, ValueError):
            print("usage: leftover_check.py <start> [--kill-own <pidfile>] [--within <pid>]", file=sys.stderr)
            return 2
        del args[i:i + 2]
    if "--kill-own" in args:
        i = args.index("--kill-own")
        try:
            kill = args[i + 1]
        except IndexError:
            print("usage: leftover_check.py <start> [--kill-own <pidfile>]", file=sys.stderr)
            return 2
        del args[i:i + 2]
    if len(args) != 1:
        print("usage: leftover_check.py <start> [--kill-own <pidfile>]", file=sys.stderr)
        return 2
    try:
        start = _parse_start(args[0])
    except ValueError:
        print(f"leftover_check: bad start moment {args[0]!r}", file=sys.stderr)
        return 2
    if kill:
        try:
            with open(kill) as f:
                pids = [int(x) for x in f.read().split() if x.isdigit()]
        except OSError:
            pids = []
        for p in pids:
            try:
                os.kill(p, signal.SIGTERM)
            except OSError:
                pass
        time.sleep(0.5)
    found = scan(start, within, known=known, since_epoch=since_epoch)
    if not found:
        print("LEFTOVER: none")
        return 0
    pid, cmd, started = found[0]
    pids = ",".join(str(p) for p, _, _ in found)
    print(f"LEFTOVER: n={len(found)} pid={pids} cmd={cmd} age={int(time.time() - started)}s")
    return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
