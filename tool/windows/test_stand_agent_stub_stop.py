# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# purpose: Behaviour test of how the agent steps stop the guest stub (Run.halt before the
#   no-network step, Run.stop at cleanup). The PowerShell each one sends is run in a local pwsh
#   with Test-Path, Get-Content, Get-CimInstance, Stop-Process, Wait-Process, Get-Process,
#   Start-Sleep and Remove-Item replaced by fakes. A killed process stays listed for a few polls
#   (Windows ends a process asynchronously): both must report it stopped, not LEFT; a process
#   that never goes must still raise; a pid of a process that is not the stub is not killed.
import json
import os
import shutil
import subprocess
import sys

import pytest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import stand_agent  # noqa: E402
from stand_scenario import StepFail  # noqa: E402

pytestmark = pytest.mark.skipif(shutil.which("pwsh") is None, reason="no local pwsh")

FAKES = r'''
$spec = $env:FAKE | ConvertFrom-Json
$script:listed = [int]$spec.listed_after_kill
$script:killed = $false
function Test-Path { param([string]$LiteralPath) $true }
function Get-Content { param([string]$LiteralPath, [switch]$Raw) '42' }
function Get-CimInstance { param($ClassName, $Filter, $ErrorAction)
  [pscustomobject]@{ ProcessId = 42; CommandLine = $spec.cmdline; ExecutablePath = $spec.exe } }
function Stop-Process { param([int]$Id, [switch]$Force, $ErrorAction)
  Write-Output ('KILL ' + $Id)
  if ($spec.stop_error -and "$ErrorAction" -eq "Stop") { throw $spec.stop_error }
  if ($spec.stop_effective) { $script:killed = $true } }
function taskkill.exe {
  Write-Host ('TASKKILL ' + ($args -join ' '))
  if ($spec.tk_effective) { $script:killed = $true }
  $global:LASTEXITCODE = [int]$spec.tk_rc
  $spec.tk_out }
function Get-Process { param([int]$Id, $ErrorAction)
  if (-not $script:killed) { return [pscustomobject]@{ Id = $Id } }
  if ($script:listed -lt 0) { return [pscustomobject]@{ Id = $Id } }
  if ($script:listed -gt 0) { $script:listed--; return [pscustomobject]@{ Id = $Id } } }
function Start-Sleep { param($Milliseconds) }
function Remove-Item { param([string[]]$LiteralPath, [switch]$Force, $ErrorAction) }
'''


class FakeSc:
    def __init__(self, listed_after_kill=0, cmdline=None, stop_effective=True, stop_error="",
                 tk_effective=False, tk_rc=0, tk_out="", exe="C:\\Windows\\powershell.exe"):
        self.spec = {"listed_after_kill": listed_after_kill, "cmdline": cmdline or STUB_CMD,
                     "stop_effective": stop_effective, "stop_error": stop_error,
                     "tk_effective": tk_effective, "tk_rc": tk_rc, "tk_out": tk_out, "exe": exe}
        self.said = []
        self.out = []

    def ps(self, script):
        env = dict(os.environ, FAKE=json.dumps(self.spec))
        r = subprocess.run(["pwsh", "-NoProfile", "-NonInteractive", "-Command", FAKES + script],
                           capture_output=True, text=True, timeout=120, env=env)
        self.out.append(r.stdout)
        return r.returncode, r.stdout

    def say(self, text):
        self.said.append(text)


STUB = "C:\\t\\agent-r1-stub.ps1"


def make_run(sc):
    run = stand_agent.Run.__new__(stand_agent.Run)
    run.sc = sc
    run.port = 50123
    run.up = True
    run.g = {"stub": STUB, "key": "C:\\t\\k.txt", "log": "C:\\t\\l.log", "port": "C:\\t\\r1.port",
             "pid": "C:\\t\\r1.pid", "deny": "C:\\t\\r1.deny", "detail": "C:\\t\\d.log"}
    run.fetch_log = lambda: None
    run._fetch = lambda *a, **k: ""
    run.host_detail = "agent-stub.detail"
    return run


STUB_CMD = "powershell.exe -NoProfile -File \"" + STUB + "\" -Port 50123"


@pytest.mark.parametrize("op", ["halt", "stop"])
def test_process_listed_for_a_while_after_the_kill_is_stopped(op):
    sc = FakeSc(listed_after_kill=3, cmdline=STUB_CMD)
    run = make_run(sc)
    getattr(run, op)()
    assert "KILL 42" in sc.out[-1]
    assert "STOPPED" in sc.out[-1].split()


@pytest.mark.parametrize("op", ["halt", "stop"])
def test_process_that_never_goes_raises(op):
    sc = FakeSc(listed_after_kill=-1, cmdline=STUB_CMD)
    run = make_run(sc)
    with pytest.raises(StepFail):
        getattr(run, op)()
    assert "LEFT" in sc.out[-1].split()


def test_pid_of_another_process_is_not_killed():
    sc = FakeSc(listed_after_kill=0, cmdline="notepad.exe")
    run = make_run(sc)
    with pytest.raises(StepFail):
        run.halt()
    assert "KILL" not in sc.out[-1]


def result_line(sc):
    lines = [ln for ln in sc.out[-1].splitlines() if not ln.startswith(("KILL", "TASKKILL"))]
    assert len(lines) == 1, lines
    return lines[0].strip()


@pytest.mark.parametrize("op", ["halt", "stop"])
def test_stopped_by_stop_process_exact_line(op):
    sc = FakeSc(listed_after_kill=2)
    getattr(make_run(sc), op)()
    assert result_line(sc) == "STOPPED stop_err=[] taskkill_rc=- taskkill_out=[] exe=[]"
    assert "TASKKILL" not in sc.out[-1]


@pytest.mark.parametrize("op", ["halt", "stop"])
def test_survives_stop_process_then_taskkill_works(op):
    sc = FakeSc(stop_effective=False, tk_effective=True, tk_rc=0,
                tk_out="SUCCESS: The process with PID 42 has been terminated.")
    getattr(make_run(sc), op)()
    assert "TASKKILL /PID 42 /T /F" in sc.out[-1]
    assert result_line(sc) == ("STOPPED_AFTER_TASKKILL stop_err=[] taskkill_rc=0 taskkill_out="
                               "[SUCCESS: The process with PID 42 has been terminated.] exe=[]")


@pytest.mark.parametrize("op", ["halt", "stop"])
def test_survives_taskkill_fails_with_stop_error_and_taskkill_rc(op):
    sc = FakeSc(stop_effective=False, stop_error="Access is denied", tk_effective=False, tk_rc=1,
                tk_out="ERROR: The process with PID 42 could not be terminated.")
    run = make_run(sc)
    with pytest.raises(StepFail) as e:
        getattr(run, op)()
    want = ("LEFT stop_err=[Access is denied] taskkill_rc=1 taskkill_out="
            "[ERROR: The process with PID 42 could not be terminated.] exe=[]")
    assert result_line(sc) == want
    assert want in str(e.value)               # the step failure carries state, error text, rc


@pytest.mark.parametrize("op", ["halt", "stop"])
def test_pid_reused_by_another_exe_is_reported_and_not_killed(op):
    sc = FakeSc(cmdline="C:\\Windows\\notepad.exe a.txt", exe="C:\\Windows\\notepad.exe")
    with pytest.raises(StepFail) as e:
        getattr(make_run(sc), op)()
    assert "KILL" not in sc.out[-1] and "TASKKILL" not in sc.out[-1]
    assert result_line(sc).startswith("REUSED ")
    assert "notepad.exe" in str(e.value) and "REUSED" in str(e.value)


def test_stop_process_error_text_is_returned_even_when_taskkill_then_works():
    sc = FakeSc(stop_effective=False, stop_error="Cannot stop process", tk_effective=True)
    make_run(sc).halt()
    assert result_line(sc).startswith("STOPPED_AFTER_TASKKILL stop_err=[Cannot stop process] ")


def test_both_callers_use_the_one_stop_function(monkeypatch):
    """Guard: halt and stop each call stand_agent.stop_stub once (a call recorder, not a source
    grep); a caller with its own stop script would not be recorded."""
    calls = []
    monkeypatch.setattr(stand_agent, "stop_stub",
                        lambda sc, g, what, cleanup=False: calls.append((what, cleanup)))
    sc = FakeSc()
    run = make_run(sc)
    run.halt()
    run.stop()
    assert calls == [("halt", False), ("stop and clean up", True)]
    assert sc.out == []                       # neither caller sent a guest script of its own
