#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_TEST_GUEST_AGENT_RESTART
# purpose: Check guest_agent_restart.restart_agent with a fake guest: no guest is touched.
# intent: Covers: the agent is ended only when the service has a restart failure action
#   (English and Russian sc output); OK needs a new service process id, an answer of the
#   old agent is not taken for the new one; a process id that never changes is FAIL with
#   the old id; no process id before the restart is FAIL and nothing is ended. An empty, failed or
#   foreign answer is asked again and, three times over, is "no answer", not a missing setting.
#   stop_orphans ends only the trees whose host pid is dead, never raises, and main runs it.
# context: Usage: python3 tool/push_build/test_guest_agent_restart.py; one summary line.
# END_TEST_GUEST_AGENT_RESTART
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
os.environ.setdefault("BC_GUEST_DOMAIN", "test-domain-never-used")
import guest_agent_restart as M  # noqa: E402

FAILURE_EN = "SERVICE_NAME: QEMU-GA\n FAILURE_ACTIONS : RESTART -- Delay = 5000 milliseconds.\n"
FAILURE_RU = "Имя_службы: QEMU-GA\n Действия_при_сбое : перезапуск -- задержка = 5000 мс.\n"
FAILURE_NONE = "SERVICE_NAME: QEMU-GA\n RESET_PERIOD (in seconds) : 0\n"


class Guest:
    """Fake run_encoded_ps: answers the pid query from a list, records the kill."""

    def __init__(self, pids, failure):
        self.pids = list(pids)
        self.failure = failure
        self.calls = []

    def run(self, script, powershell, timeout, agent_fn=None, **kw):
        if script == M.A.marked(M.PID_PS):
            self.calls.append("pid")
            p = self.pids.pop(0) if self.pids else None
            if p is None:
                raise M.G.GuestError("guest agent is not connected")
            return 0, "%d\r\nEND|\r\n" % p
        if script == M.A.marked(M.FAILURE_PS):
            self.calls.append("qfailure")
            answers = self.failure if isinstance(self.failure, list) else [self.failure]
            text = answers.pop(0) if len(answers) > 1 else answers[0]
            if isinstance(text, tuple):
                return text
            return 0, text + "END|\r\n" if text else ""
        if script == M.KILL_PS:
            self.calls.append("kill")
            raise M.G.GuestError("guest agent is not connected")
        raise AssertionError("unexpected script: " + script)


class Clock:
    def __init__(self):
        self.t = 0.0

    def now(self):
        return self.t

    def sleep(self, s):
        self.t += s


fails = []
total = 0


def chk(name, got, want):
    global total
    total += 1
    if got != want:
        fails.append(name)
        print("FAIL %s: want [%r] got [%r]" % (name, want, got), file=sys.stderr)


def run(pids, failure, wait=20):
    g = Guest(pids, failure)
    M.G.run_encoded_ps = g.run
    c = Clock()
    ok, text = M.restart_agent(wait=wait, clock=c.now, sleep=c.sleep)
    return ok, text, g.calls


ok, text, calls = run([10, 10, None, 11], FAILURE_EN)
chk("en: restarted", ok, True)
chk("en: old answer not taken, pid changed", text.startswith("pid 10 -> 11"), True)
chk("en: kill after the failure-action check", calls[:3], ["pid", "qfailure", "kill"])

ok, text, _ = run([20, 21], FAILURE_RU)
chk("ru: restart action recognised", ok, True)

ok, text, calls = run([30], FAILURE_NONE)
chk("no restart action: FAIL", ok, False)
chk("no restart action: agent never ended", "kill" in calls, False)
chk("no restart action: reason", "no restart failure action" in text, True)

ok, text, _ = run([40] * 50, FAILURE_EN, wait=10)
chk("pid unchanged: FAIL", ok, False)
chk("pid unchanged: reason names the old pid", "pid 40 unchanged" in text, True)

ok, text, calls = run([None], FAILURE_EN)
chk("no pid before: FAIL", ok, False)
chk("no pid before: asked three times, nothing ended", calls, ["pid"] * 3)
chk("no pid before: reason", text.startswith("no answer from the guest"), True)

ok, text, calls = run([50, 51], ["", FAILURE_RU])
chk("empty answer, then the full one: OK", (ok, calls.count("qfailure")), (True, 2))

ok, text, calls = run([60], ["", "", ""])
chk("three empty answers: FAIL, never ended", (ok, calls.count("qfailure"), "kill" in calls), (False, 3, False))
chk("three empty answers: the reason says no answer", text.startswith("no answer from the guest"), True)
chk("three empty answers: not reported as a missing setting", "no restart failure action" in text, False)

ok, text, calls = run([70], [(1, "[SC] OpenService FAILED 1060\r\nEND|\r\n")])
chk("failed sc: no answer, exit code in the reason", (ok, "rc=1" in text, calls.count("qfailure")), (False, True, 3))

ok, text, calls = run([80], ["SERVICE_NAME: other\n"])
chk("answer about another service: no answer", (ok, text.startswith("no answer")), (False, True))

chk("restart check: English and Russian", (M.has_restart_action(FAILURE_EN), M.has_restart_action(FAILURE_RU), M.has_restart_action(FAILURE_NONE)), (True, True, False))

# orphaned guest trees: 100/101 belong to a dead host run, 200 to a live one, 300 is somebody else's
CMD = "cmd.exe /c powershell -File E:\\tmp\\run%d_3_0123abcd.w.ps1 > x.out 2>&1"
LISTING = "100 %s\r\n101 %s\r\n200 %s\r\n300 notepad.exe\r\n" % (CMD % 11, CMD % 11, CMD % 22)
killed = []


def guest_procs(listing):
    def run_ps(script, powershell, timeout, agent_fn=None, **kw):
        if script == M.A.marked(M.LIST_PS):
            if listing is None:
                raise M.G.GuestError("guest agent is not connected")
            return 0, listing + "END|\r\n"
        killed.append(script)
        return 0, ""
    M.G.run_encoded_ps = run_ps


guest_procs(LISTING)
text = M.stop_orphans(alive=lambda pid: pid == 22)
chk("orphans: only the dead run's trees are ended", killed, ["taskkill.exe /T /F /PID 100 /PID 101"])
chk("orphans: reported", "100 101" in text, True)
del killed[:]
chk("orphans: a live run is left alone", (M.stop_orphans(alive=lambda pid: True), killed), ("", []))
guest_procs(None)
chk("orphans: a failed search is text, not a raise", "orphan search failed" in M.stop_orphans(), True)
chk("host_alive: this process", M.host_alive(os.getpid()), True)
child = os.fork()
if child == 0:
    os._exit(0)
os.waitpid(child, 0)
chk("host_alive: a reaped child", M.host_alive(child), False)
order = []
M.stop_orphans = lambda *a, **k: order.append("orphans") or ""
M.restart_agent = lambda *a, **k: order.append("restart") or (True, "x")
M.main()
chk("main: orphans are ended before the agent is restarted", order, ["orphans", "restart"])

if fails:
    print("TEST: FAIL %d of %d: %s" % (len(fails), total, ", ".join(fails)))
    sys.exit(1)
print("TEST: OK %d/%d" % (total, total))
