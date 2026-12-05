# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# purpose: Owner order 05.12 (nothing of a build goes to C:). Behaviour test of
#   build.ps1 in a local pwsh sandbox: the parser cuts out the -WorkDir default,
#   the $logDir and $pubCache assignments and the pub-cache migration branch
#   and runs them with Test-Path, robocopy and Write-Log replaced by fakes.
#   No source text is searched.
import json
import os
import shutil
import subprocess

import pytest

HERE = os.path.dirname(os.path.abspath(__file__))
SRC = os.environ.get("BUILD_PS1", os.path.join(HERE, "build.ps1"))

pytestmark = pytest.mark.skipif(shutil.which("pwsh") is None, reason="no local pwsh")

DRIVER = r'''
$ErrorActionPreference = 'Stop'
$ast = [System.Management.Automation.Language.Parser]::ParseFile($env:BUILD_PS1, [ref]$null, [ref]$null)
$env:BC_WORKDIR = $null
$pd = $ast.ParamBlock.Parameters | Where-Object { $_.Name.VariablePath.UserPath -eq 'WorkDir' }
$workDirDefault = & ([scriptblock]::Create($pd.DefaultValue.Extent.Text))
function Get-Rhs($name) {
    $a = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.AssignmentStatementAst] -and $n.Left.Extent.Text -eq $name }, $true)
    if (-not $a) { Write-Output "NO-ASSIGN $name"; exit 3 }
    $a.Right.Extent.Text
}
$script:fsPresent = @($env:PRESENT | ConvertFrom-Json)
$script:calls = @()
function Test-Path { param([string]$Path) $script:fsPresent -contains $Path }
function Write-Log { param($m) }
function robocopy { $script:calls += ,(@($args) -join ' '); $global:LASTEXITCODE = [int]$env:ROBO_EXIT }
function New-Item { param($ItemType, [switch]$Force, $Path) }
$logDir = & ([scriptblock]::Create((Get-Rhs '$logDir')))
$pubCache = & ([scriptblock]::Create((Get-Rhs '$pubCache')))
$oldPubCache = & ([scriptblock]::Create((Get-Rhs '$oldPubCache')))
$if = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.IfStatementAst] -and $n.Extent.Text -match 'robocopy' }, $true)
if (-not $if) { Write-Output 'NO-MIGRATION'; exit 3 }
$exit = 0
try { & ([scriptblock]::Create($if.Extent.Text)) } catch { }
Write-Output ('RESULT ' + (@{ work = $workDirDefault; log = $logDir; pub = $pubCache; old = $oldPubCache; calls = $script:calls } | ConvertTo-Json -Compress -Depth 4))
'''


def run(present, robo_exit=1):
    env = dict(os.environ, BUILD_PS1=SRC, PRESENT=json.dumps(present),
               ROBO_EXIT=str(robo_exit))
    p = subprocess.run(["pwsh", "-NoProfile", "-Command", DRIVER], env=env,
                       capture_output=True, text=True, timeout=120)
    lines = [l for l in p.stdout.splitlines() if l.startswith("RESULT ")]
    assert lines, (p.stdout, p.stderr)
    return p.returncode, json.loads(lines[0][7:])


def test_defaults_are_on_e():
    _, r = run([])
    assert r["work"] == "E:\\bc-gb"
    assert r["log"] == "E:\\bc-guest\\logs"
    assert r["pub"] == "E:\\bc-pubcache"
    assert r["old"] == "C:\\pubcache"


def test_migration_moves_old_cache_once():
    _, r = run(["C:\\pubcache"])
    assert len(r["calls"]) == 1
    c = r["calls"][0].split()
    assert c[:2] == ["C:\\pubcache", "E:\\bc-pubcache"]
    assert "/MOVE" in c and "/E" in c


def test_no_migration_when_new_exists_or_old_missing():
    assert run(["C:\\pubcache", "E:\\bc-pubcache"])[1]["calls"] == []
    assert run([])[1]["calls"] == []


def test_robocopy_failure_code_is_fatal_and_success_codes_are_not():
    # the branch ends in `exit 1`, which ends the sandbox before RESULT
    env = dict(os.environ, BUILD_PS1=SRC, PRESENT=json.dumps(["C:\\pubcache"]),
               ROBO_EXIT="8")
    p = subprocess.run(["pwsh", "-NoProfile", "-Command", DRIVER], env=env,
                       capture_output=True, text=True, timeout=120)
    assert p.returncode == 1 and "RESULT" not in p.stdout
    for ok in (0, 1, 3, 7):
        assert run(["C:\\pubcache"], robo_exit=ok)[0] == 0
