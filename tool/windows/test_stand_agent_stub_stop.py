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
  [pscustomobject]@{ ProcessId = 42; CommandLine = $spec.cmdline } }
function Stop-Process { param([int]$Id, [switch]$Force, $ErrorAction)
  Write-Output ('KILL ' + $Id); $script:killed = $true }
function Wait-Process { param([int]$Id, $Timeout, $ErrorAction) }
function Get-Process { param([int]$Id, $ErrorAction)
  if (-not $script:killed) { return [pscustomobject]@{ Id = $Id } }
  if ($script:listed -lt 0) { return [pscustomobject]@{ Id = $Id } }
  if ($script:listed -gt 0) { $script:listed--; return [pscustomobject]@{ Id = $Id } } }
function Start-Sleep { param($Milliseconds) }
function Remove-Item { param([string[]]$LiteralPath, [switch]$Force, $ErrorAction) }
'''


class FakeSc:
    def __init__(self, listed_after_kill, cmdline):
        self.spec = {"listed_after_kill": listed_after_kill, "cmdline": cmdline}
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
