# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# purpose: Behaviour test of build.ps1's Clear-StaleHookState and
#   Write-BuildDiagnosis, run in a local pwsh sandbox: the functions are cut out
#   of build.ps1 by PowerShell's own parser and called on real temp dirs.
#   Native-assets hook state that names another pub cache (05.12 move
#   C:\pubcache -> E:\bc-pubcache) must be removed, and only inside the work
#   dir; the host must see the hook's own error lines. BUILD_PS1 env var points
#   it at another copy of build.ps1.
import os
import shutil
import subprocess

import pytest

HERE = os.path.dirname(os.path.abspath(__file__))
SRC = os.environ.get("BUILD_PS1", os.path.join(HERE, "build.ps1"))

pytestmark = pytest.mark.skipif(shutil.which("pwsh") is None, reason="no local pwsh")

PRELUDE = r'''
$ErrorActionPreference = 'Stop'
function Write-Log { param([string]$m) Write-Output ("LOG " + $m) }
$ast = [System.Management.Automation.Language.Parser]::ParseFile($env:BUILD_PS1, [ref]$null, [ref]$null)
foreach ($name in 'Clear-StaleHookState', 'Write-BuildDiagnosis') {
    $fn = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $name }, $true)
    if (-not $fn) { Write-Output ('NO-FUNCTION ' + $name); exit 3 }
    Invoke-Expression $fn.Extent.Text
}
'''

CLEAR = PRELUDE + r'''
Clear-StaleHookState -WorkDir $env:WD -PubCache $env:PC -PubGetRan ($env:RAN -eq '1')
'''

DIAG = PRELUDE + r'''
Write-BuildDiagnosis -Output (Get-Content -LiteralPath $env:OUT) -WorkDir $env:WD
'''


def _run(script, tmp_path, **extra):
    env = dict(os.environ, BUILD_PS1=SRC, **extra)
    r = subprocess.run(["pwsh", "-NoProfile", "-NonInteractive", "-Command", script],
                       capture_output=True, text=True, timeout=120, env=env)
    assert r.returncode == 0, (r.returncode, r.stdout, r.stderr)
    return [x[4:] for x in r.stdout.splitlines() if x.startswith("LOG ")]


def _clear(tmp_path, ran=False, pc=r"E:\bc-pubcache"):
    return _run(CLEAR, tmp_path, WD=str(tmp_path / "app"), PC=pc, RAN="1" if ran else "0")


def _app(tmp_path, hook_text):
    app = tmp_path / "app"
    runner = app / ".dart_tool" / "hooks_runner" / "webcrypto" / "abc"
    runner.mkdir(parents=True)
    (runner / "input.json").write_text(hook_text)
    na = app / "build" / "native_assets" / "windows"
    na.mkdir(parents=True)
    (na / "webcrypto.dll").write_text("x")
    return app


def test_stale_hook_state_naming_old_pub_cache_is_removed(tmp_path):
    app = _app(tmp_path, '{"pkg":"C:\\\\pubcache\\\\hosted\\\\pub.dev\\\\webcrypto-0.6.1"}')
    log = _clear(tmp_path)
    assert not (app / ".dart_tool" / "hooks_runner").exists()
    assert not (app / "build" / "native_assets").exists()
    assert any("removed" in l and "C:\\pubcache" in l or "c:\\pubcache" in l for l in log), log


def test_slash_and_case_insensitive_old_cache_match(tmp_path):
    app = _app(tmp_path, "file:///c:/PubCache/hosted/pub.dev/objective_c-9.3.0/hook/build.dart")
    _clear(tmp_path)
    assert not (app / ".dart_tool" / "hooks_runner").exists()


def test_default_pub_cache_location_counts_as_other_cache(tmp_path):
    app = _app(tmp_path, r"C:\Users\x\AppData\Local\Pub\Cache\hosted\pub.dev\a-1.0")
    _clear(tmp_path)
    assert not (app / ".dart_tool" / "hooks_runner").exists()


def test_current_cache_only_and_pub_get_skipped_keeps_state(tmp_path):
    app = _app(tmp_path, r"E:\bc-pubcache\hosted\pub.dev\webcrypto-0.6.1 and e:/BC-PubCache/hosted/x")
    log = _clear(tmp_path)
    assert (app / ".dart_tool" / "hooks_runner" / "webcrypto" / "abc" / "input.json").exists()
    assert (app / "build" / "native_assets" / "windows" / "webcrypto.dll").exists()
    assert not any("removed" in l for l in log), log


def test_pub_get_ran_removes_state_even_with_current_paths(tmp_path):
    app = _app(tmp_path, r"E:\bc-pubcache\hosted\pub.dev\webcrypto-0.6.1")
    log = _clear(tmp_path, ran=True)
    assert not (app / ".dart_tool" / "hooks_runner").exists()
    assert not (app / "build" / "native_assets").exists()
    assert any("removed" in l and "pub get ran" in l for l in log), log


def test_nothing_outside_workdir_is_deleted(tmp_path):
    app = _app(tmp_path, r"C:\pubcache\hosted\x")
    outside = tmp_path / "app-other" / ".dart_tool" / "hooks_runner"
    outside.mkdir(parents=True)
    (outside / "f.txt").write_text(r"C:\pubcache\hosted\x")
    (tmp_path / "keep.txt").write_text("k")
    _clear(tmp_path, ran=True)
    assert (outside / "f.txt").exists()
    assert (tmp_path / "keep.txt").exists()
    assert (app / ".dart_tool").exists()


def test_missing_state_is_not_an_error(tmp_path):
    (tmp_path / "app").mkdir()
    assert _clear(tmp_path, ran=True) is not None


SAMPLE = [
    "[  +10 ms] Running build hooks",
    "[  +5 ms] some unrelated chatter",
    "Building native assets failed. See the logs for more details.",
    "Building native assets failed. See the logs for more details.",
    "#0      throwToolExit (package:flutter_tools/src/base/common.dart:34:3)",
    "#3      error: something with hook in a stack frame",
    "<asynchronous suspension> hook",
    "hook/build.dart: webcrypto: cannot find C:\\pubcache\\x",
] + ["noise error line %d" % i for i in range(60)]


def test_diag_keeps_hook_error_drops_frames_and_caps_at_40(tmp_path):
    out = tmp_path / "out.txt"
    out.write_text("\n".join(SAMPLE[:8]) + "\n")
    (tmp_path / "app").mkdir()
    log = _run(DIAG, tmp_path, OUT=str(out), WD=str(tmp_path / "app"))
    diag = [l for l in log if l.startswith("diag: ")]
    assert any("webcrypto: cannot find" in l for l in diag), log
    assert any("Building native assets failed" in l for l in diag)
    assert sum("Building native assets failed" in l for l in diag) == 1  # repeats collapsed
    assert not any("#3" in l or "#0" in l for l in diag)
    assert not any("asynchronous suspension" in l for l in diag)
    assert not any("unrelated chatter" in l for l in diag)

    out.write_text("\n".join(SAMPLE) + "\n")
    log = _run(DIAG, tmp_path, OUT=str(out), WD=str(tmp_path / "app"))
    diag = [l for l in log if l.startswith("diag: ")]
    assert len(diag) == 40, len(diag)
    assert "noise error line 59" in diag[-1]


def test_hookerr_comes_from_recent_stderr_only(tmp_path):
    app = tmp_path / "app"
    d = app / ".dart_tool" / "hooks_runner" / "webcrypto" / "h1"
    d.mkdir(parents=True)
    (d / "stderr").write_text("\n".join("e%d" % i for i in range(30)) + "\nHOOK BOOM\n")
    old = d / "old.log"
    old.write_text("STALE LOG\n")
    t = os.path.getmtime(old) - 7200
    os.utime(old, (t, t))
    (d / "input.json").write_text("not a log")
    out = tmp_path / "out.txt"
    out.write_text("x\n")
    log = _run(DIAG, tmp_path, OUT=str(out), WD=str(app))
    he = [l for l in log if l.startswith("hookerr: ")]
    assert any("HOOK BOOM" in l for l in he), log
    assert len(he) == 15, he
    assert not any("STALE LOG" in l or "not a log" in l for l in he)
    assert all("stderr" in l for l in he)
