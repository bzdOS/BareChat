#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_GUEST_AGENT_RESTART_MODULE
# MODULE: guest_agent_restart.py
# purpose: Restart the qemu guest agent service (QEMU-GA) inside the Windows
#   guest, so no file handle a killed earlier run left open survives into the
#   next Windows stage of push_build.
# rationale: qemu-ga keeps a file locked while a guest-file-open handle is
#   open, and only the process that opened it knows the number. A host
#   process killed in the middle of a copy (superseded run, service stop,
#   timeout) takes the number with it, and the file stays locked until qemu-ga
#   restarts. 12.12: the store core c6d87903.../barechat_core.dll stayed held
#   by QEMU-GA for four runs, the prune could not delete it and the Windows
#   line went red; handle numbers were near 895 000, far beyond the 512 the
#   in-process reclaim looks back. Restarting the service drops every handle
#   at once; the guest itself is never rebooted.
#   Before that it ends the guest process trees of host processes that are
#   gone: a superseded or timed-out stage kills only its host python, the
#   guest command (build, scenario helper) runs on and shares the guest with
#   the next run. A guest command of guest_agent.guest_ps carries its host
#   pid in its script name (run<pid>_<n>_<hex>.w.ps1); a live host pid is
#   left alone.
# input:
#   BC_GUEST_DOMAIN: env, required (guest_agent.py)
#   GAR_WAIT: env, optional - seconds to wait for the new agent (default 120)
# output:
#   stdout: `ORPHANS guest_agent_restart: ...` when orphans were found or the
#     search failed (never changes the exit code); then one line `OK guest_agent_restart: pid A -> B in Ns` or
#     `FAIL guest_agent_restart: <reason>`; exit 0 / 1. Every answer of the guest that could
#     not be used is printed before it as `ANSWER guest: ...` with exit code and text
# sideEffects:
#   - taskkill /T /F of orphaned guest process trees
#   - guest-exec of a detached PowerShell that runs Restart-Service QEMU-GA
# preconditions:
#   - the caller holds the windows-guest lane: nothing else talks to the agent
#     while it restarts, and no open handle of a live process is dropped
# tags: [io]
# usedBy: [tool/push_build/push_build.sh windows_step]
# END_GUEST_AGENT_RESTART_MODULE
import os
import re
import sys
import time

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)),
                                "..", "windows"))
import guest_agent as G  # noqa: E402
import guest_answer as A  # noqa: E402

POWERSHELL = "C:\\Windows\\System32\\WindowsPowerShell\\v1.0\\powershell.exe"
SERVICE = "QEMU-GA"
PID_PS = ("(Get-CimInstance Win32_Service -Filter \"Name='%s'\").ProcessId"
          % SERVICE)
# The service control manager restarts QEMU-GA itself: the installed service
# has the failure actions "restart after 5000 ms" (sc qfailure QEMU-GA,
# measured 12.12), so the agent process is ended and the SCM brings it back.
# A Restart-Service run from the agent does not work: stopping the service ends
# every process the agent spawned, Start-Process and Win32_Process.Create
# children included, so nothing started it again (12.12, twice; the guest
# needed a reboot each time).
KILL_PS = "Stop-Process -Name qemu-ga -Force"
FAILURE_PS = "sc.exe qfailure %s" % SERVICE
# the script name of a guest_agent.guest_ps command; group 1 = its host pid
SCRIPT_RE = r"run(\d+)_\d+_[0-9a-f]{8}\.w\.ps1"
LIST_PS = ("Get-CimInstance Win32_Process | Where-Object { $_.CommandLine "
           "-match '%s' } | ForEach-Object { '{0} {1}' -f $_.ProcessId, "
           "$_.CommandLine }" % SCRIPT_RE)


# CONTRACT: host pid -> True while a process with it exists on the host
def host_alive(pid):
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        return True
    return True


# START_STOP_ORPHANS
# purpose: End the guest process trees whose host process is gone, while the
#   agent that started them and their parents still live (taskkill /T walks
#   the parent ids).
# output: text about what was ended or why the search failed; "" when there is
#   nothing to end. Never raises.
# tags: [io]
def stop_orphans(agent=None, alive=host_alive):
    try:
        out = A.ask(LIST_PS, lambda s: G.run_encoded_ps(s, POWERSHELL, 60, agent_fn=agent),
                    "process list")
        pids = []
        for line in (out or "").splitlines():
            head = line.split(None, 1)
            found = re.search(SCRIPT_RE, line)
            if found and head[0].isdigit() and not alive(int(found.group(1))):
                pids.append(int(head[0]))
        if not pids:
            return ""
        kill = "taskkill.exe /T /F " + " ".join("/PID %d" % p for p in pids)
        # rc is not judged: a child listed here is already gone with its parent
        G.run_encoded_ps(kill, POWERSHELL, 60, agent_fn=agent)
        return "ended the trees of %d guest process(es) left by dead host runs: %s" % (
            len(pids), " ".join(str(p) for p in pids))
    except Exception as exc:
        return "orphan search failed: %s" % exc
# END_STOP_ORPHANS


# CONTRACT: -> agent PowerShell -> service process id (int) | None when no usable
#   answer came in `tries` tries (the restart loop asks once: the agent is down)
def agent_pid(agent=None, timeout=30, tries=1, sleep=time.sleep, log=lambda line: None):
    try:
        return int(A.ask(PID_PS, lambda s: G.run_encoded_ps(s, POWERSHELL, timeout, agent_fn=agent),
                         "%s process id" % SERVICE, good=lambda t: t.strip().isdigit(),
                         tries=tries, sleep=sleep, log=log).strip())
    except A.NoAnswer:
        return None


# CONTRACT: `sc qfailure` text (English or Russian Windows) -> True when a
#   failure action restarts the service
def has_restart_action(text):
    low = (text or "").lower()
    return "restart --" in low or "перезапуск --" in low


# START_RESTART_AGENT
# purpose: Restart QEMU-GA and wait until the new service process answers.
# output: (True, "pid A -> B in Ns") | (False, reason)
# postconditions:
#   - True only when the service process id changed: an answer of the old
#     agent before the restart took effect is not taken for the new one
# tags: [io]
def restart_agent(agent=None, wait=120, clock=time.time, sleep=time.sleep):
    t0 = clock()
    old = agent_pid(agent, tries=3, sleep=sleep, log=None)
    if old is None:
        return False, "no answer from the guest: %s process id before the restart" % SERVICE
    # without the SCM's restart action an ended agent stays down: never end it then
    try:
        failure = A.ask(FAILURE_PS, lambda s: G.run_encoded_ps(s, POWERSHELL, 30, agent_fn=agent),
                        "sc qfailure %s" % SERVICE, good=lambda t: SERVICE in t, sleep=sleep)
    except A.NoAnswer as exc:
        return False, "%s; not ended" % exc
    if not has_restart_action(failure):
        print("ANSWER guest: sc qfailure %s: %r" % (SERVICE, failure[:1500]))
        return False, "%s has no restart failure action; not ended" % SERVICE
    try:
        G.run_encoded_ps(KILL_PS, POWERSHELL, 30, agent_fn=agent)
    except Exception as exc:   # expected: the agent ends before it answers
        last = str(exc)
    else:
        last = ""
    while clock() - t0 < wait:
        sleep(2)
        new = agent_pid(agent, timeout=15)
        if new is not None and new != old:
            return True, "pid %d -> %d in %ds" % (old, new, int(clock() - t0))
    return False, "%s pid %d unchanged after %ds%s" % (
        SERVICE, old, wait, (" (" + last + ")") if last else "")
# END_RESTART_AGENT


def main():
    try:
        wait = int(os.environ.get("GAR_WAIT", "120"))
    except ValueError:
        wait = 120
    orphans = stop_orphans()
    if orphans:
        print("ORPHANS guest_agent_restart: %s" % " ".join(orphans.split())[:300])
    ok, text = restart_agent(wait=wait)
    print("%s guest_agent_restart: %s" % ("OK" if ok else "FAIL",
                                          " ".join(text.split())[:200]))
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
