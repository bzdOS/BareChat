# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# purpose: Behaviour test of build.ps1's Stop-StaleBuildProcesses, run in a local
#   pwsh sandbox: the function is cut out of build.ps1 by PowerShell's own parser
#   and executed with Get-Process, Stop-Process, Get-Date, Start-Sleep and
#   Write-Log replaced by fakes. It must stop exactly the processes whose path is
#   under the build root (case-insensitive, trailing separator so a sibling
#   directory does not match, never by process name), and exit 1 when one will
#   not die. BUILD_PS1 env var points it at another copy of build.ps1.
import json
import os
import shutil
import subprocess

import pytest

HERE = os.path.dirname(os.path.abspath(__file__))
SRC = os.environ.get("BUILD_PS1", os.path.join(HERE, "build.ps1"))
ROOT = "/sandbox/work/build/windows"

pytestmark = pytest.mark.skipif(shutil.which("pwsh") is None, reason="no local pwsh")

DRIVER = r'''
$ErrorActionPreference = 'Stop'
$spec = $env:PROCS | ConvertFrom-Json
$ast = [System.Management.Automation.Language.Parser]::ParseFile($env:BUILD_PS1, [ref]$null, [ref]$null)
$fn = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Stop-StaleBuildProcesses' }, $true)
if (-not $fn) { Write-Output 'NO-FUNCTION'; exit 3 }
$fn2 = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Resolve-RealPath' }, $true)
if (-not $fn2) { Write-Output 'NO-HELPER'; exit 3 }
$script:links = @{}
foreach ($k in $spec.links.PSObject.Properties) { $script:links[$k.Name.ToLowerInvariant()] = $k.Value }
$script:alive = @{}
foreach ($p in $spec.procs) { $script:alive[[int]$p.Id] = $p }
$script:stubborn = @($spec.stubborn)
$script:now = [datetime]'2026-01-01T00:00:00'
function Write-Log { param($m) Write-Output ("LOG " + $m) }
function Get-Process {
    [CmdletBinding()] param([int]$Id)
    if ($PSBoundParameters.ContainsKey('Id')) { if ($script:alive.ContainsKey($Id)) { $script:alive[$Id] } ; return }
    $script:alive.Values
}
function Stop-Process {
    [CmdletBinding()] param([int]$Id, [switch]$Force)
    Write-Output ("KILL " + $Id)
    if ($script:stubborn -notcontains $Id) { $script:alive.Remove($Id) }
}
function Get-Date { $script:now = $script:now.AddSeconds(3); $script:now }
function Start-Sleep { param($Milliseconds) }
function Get-Item {
    [CmdletBinding()] param([string]$LiteralPath, [switch]$Force)
    $k = $LiteralPath.ToLowerInvariant()
    if ($script:links.ContainsKey($k)) { [pscustomobject]@{ LinkType = 'Junction'; Target = @($script:links[$k]) } }
}
Invoke-Expression $fn2.Extent.Text
Invoke-Expression $fn.Extent.Text
Stop-StaleBuildProcesses -BuildRoot $(if ($spec.root) { $spec.root } else { $env:ROOT })
Write-Output 'RETURNED'
'''


def _run(procs, stubborn=(), root=None, links=None):
    env = dict(os.environ, BUILD_PS1=SRC, ROOT=ROOT,
               PROCS=json.dumps({"procs": procs, "stubborn": list(stubborn),
                                 "root": root, "links": links or {}}))
    r = subprocess.run(["pwsh", "-NoProfile", "-NonInteractive", "-Command", DRIVER],
                       capture_output=True, text=True, timeout=120, env=env)
    lines = r.stdout.splitlines()
    return r.returncode, [int(x.split()[1]) for x in lines if x.startswith("KILL ")], lines, r.stderr


def P(pid, path, name="barechat"):
    return {"Id": pid, "Path": path, "Name": name, "SessionId": 0}


def test_stops_by_path_prefix_case_insensitive_not_by_name_or_sibling_dir():
    rc, killed, lines, err = _run([
        P(1, ROOT + "\\Release\\barechat.exe"),
        P(2, ROOT.upper() + "\\Release\\other.exe", "other"),
        P(3, ROOT + "2\\Release\\barechat.exe"),     # sibling dir: build\windows2
        P(4, "/elsewhere/barechat.exe"),               # same name, other place
        P(5, None),                                    # path unreadable
    ])
    assert rc == 0, (lines, err)
    assert sorted(killed) == [1, 2]
    assert lines[-1] == "RETURNED"


def test_nothing_stale_stops_nothing_and_returns():
    rc, killed, lines, err = _run([P(4, "/elsewhere/barechat.exe")])
    assert rc == 0 and killed == [] and lines[-1] == "RETURNED", (lines, err)
    assert not any("Stopping" in l for l in lines)


def test_survivor_is_reported_and_exits_1():
    rc, killed, lines, err = _run([P(7, ROOT + "\\a.exe"), P(8, ROOT + "\\b.exe")],
                                  stubborn=[8])
    assert rc == 1, (lines, err)
    assert sorted(killed) == [7, 8] and "RETURNED" not in lines
    fail = [l for l in lines if "FAIL" in l]
    assert len(fail) == 1 and "PID 8 " in fail[0] and "PID 7 " not in fail[0]


WROOT = "E:\\bc-gb\\build\\windows"
LINKS = {"C:\\bc-gb": "E:\\bc-gb"}
LINKED = "C:\\bc-gb\\build\\windows\\x64\\runner\\Release\\barechat.exe"


def test_process_started_through_a_link_is_stopped():
    rc, killed, lines, err = _run([P(11, LINKED)], root=WROOT, links=LINKS)
    assert rc == 0, (lines, err)
    assert killed == [11] and lines[-1] == "RETURNED", lines


def test_unlinked_barechat_elsewhere_is_logged_not_stopped_other_names_silent():
    rc, killed, lines, err = _run([
        P(21, "C:\\other\\barechat.exe"),
        P(22, "C:\\other\\notepad.exe", "notepad"),
        P(23, None),
        P(24, WROOT + "-old\\x.exe", "x"),
        P(25, "E:\\bc-gb\\build\\windows-old\\x.exe", "x"),
    ], root=WROOT, links=LINKS)
    assert rc == 0 and killed == [], (lines, err)
    logs = sorted(l for l in lines if l.startswith("LOG ") and "NOT stopped" in l)
    assert len(logs) == 2, logs
    assert "PID 21 " in logs[0] and "SessionId 0" in logs[0] and "C:\\other\\barechat.exe" in logs[0]
    assert "PID 23 " in logs[1] and "path unknown" in logs[1]


def test_sibling_dir_through_root_is_not_stopped():
    rc, killed, lines, err = _run([P(31, "E:\\bc-gb\\build\\windows-old\\x.exe", "x")],
                                  root=WROOT, links=LINKS)
    assert rc == 0 and killed == [] and lines == ["RETURNED"], (lines, err)
