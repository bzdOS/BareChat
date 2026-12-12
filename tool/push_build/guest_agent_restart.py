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
# input:
#   BC_GUEST_DOMAIN: env, required (guest_agent.py)
#   GAR_WAIT: env, optional - seconds to wait for the new agent (default 120)
# output:
#   stdout: one line `OK guest_agent_restart: pid A -> B in Ns` or
#     `FAIL guest_agent_restart: <reason>`; exit 0 / 1
# sideEffects:
#   - guest-exec of a detached PowerShell that runs Restart-Service QEMU-GA
# preconditions:
#   - the caller holds the windows-guest lane: nothing else talks to the agent
#     while it restarts, and no open handle of a live process is dropped
# tags: [io]
# usedBy: [tool/push_build/push_build.sh windows_step]
# END_GUEST_AGENT_RESTART_MODULE
import os
import sys
import time

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)),
                                "..", "windows"))
import guest_agent as G  # noqa: E402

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


# CONTRACT: -> agent PowerShell -> service process id (int) | None when the
#   agent does not answer or the text is no number
def agent_pid(agent=None, timeout=30):
    try:
        rc, out = G.run_encoded_ps(PID_PS, POWERSHELL, timeout, agent_fn=agent)
    except Exception:   # agent down while it restarts
        return None
    text = (out or "").strip()
    return int(text) if rc == 0 and text.isdigit() else None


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
    old = agent_pid(agent)
    if old is None:
        return False, "no %s process id before the restart" % SERVICE
    # without the SCM's restart action an ended agent stays down: never end it then
    try:
        _, failure = G.run_encoded_ps(FAILURE_PS, POWERSHELL, 30, agent_fn=agent)
    except Exception as exc:
        return False, "sc qfailure %s: %s" % (SERVICE, exc)
    if not has_restart_action(failure):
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
    ok, text = restart_agent(wait=wait)
    print("%s guest_agent_restart: %s" % ("OK" if ok else "FAIL",
                                          " ".join(text.split())[:200]))
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
