# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# purpose: Behaviour test of build.ps1's Test-PubResolutionCurrent, run in a local
#   pwsh sandbox: the function is cut out of build.ps1 by PowerShell's own parser
#   and called on real files in a temp dir. pub get may be skipped only when the
#   stamp matches the digest and every file: package root in package_config.json
#   exists; a moved pub cache (05.12, C:\pubcache -> E:\bc-pubcache) must force
#   pub get. BUILD_PS1 env var points it at another copy of build.ps1.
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
$fn = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Test-PubResolutionCurrent' }, $true)
if (-not $fn) { Write-Output 'NO-FUNCTION'; exit 3 }
Invoke-Expression $fn.Extent.Text
$r = Test-PubResolutionCurrent -PackageConfig $env:PC -Stamp $env:STAMP -Digest $env:DIGEST
Write-Output ("RESULT " + $r)
'''


def _run(tmp_path, digest="D1"):
    env = dict(os.environ, BUILD_PS1=SRC,
               PC=str(tmp_path / "app" / ".dart_tool" / "package_config.json"),
               STAMP=str(tmp_path / "app" / ".dart_tool" / "bc_pub_get.stamp"),
               DIGEST=digest)
    r = subprocess.run(["pwsh", "-NoProfile", "-NonInteractive", "-Command", DRIVER],
                       capture_output=True, text=True, timeout=120, env=env)
    out = [x for x in r.stdout.splitlines() if x.startswith("RESULT ")]
    assert r.returncode == 0 and out, (r.returncode, r.stdout, r.stderr)
    return out[-1] == "RESULT True"


def _tree(tmp_path, cache_pkg_exists=True, stamp="D1", config=True):
    app = tmp_path / "app"
    (app / ".dart_tool").mkdir(parents=True)
    (app / "third_party" / "fork").mkdir(parents=True)
    cache_pkg = tmp_path / "pubcache" / "hosted" / "pub.dev" / "window_manager-0.4.3"
    if cache_pkg_exists:
        cache_pkg.mkdir(parents=True)
    if config:
        (app / ".dart_tool" / "package_config.json").write_text(json.dumps({
            "configVersion": 2,
            "packages": [
                {"name": "window_manager", "rootUri": cache_pkg.as_uri(), "packageUri": "lib/"},
                {"name": "fork", "rootUri": "../third_party/fork", "packageUri": "lib/"},
                {"name": "barechat", "rootUri": "../", "packageUri": "lib/"},
            ]}))
    if stamp is not None:
        (app / ".dart_tool" / "bc_pub_get.stamp").write_text(stamp + "\n")


def test_matching_stamp_and_all_roots_present_skips_pub_get(tmp_path):
    _tree(tmp_path)
    assert _run(tmp_path) is True


def test_moved_pub_cache_forces_pub_get_even_with_matching_stamp(tmp_path):
    _tree(tmp_path, cache_pkg_exists=False)
    assert _run(tmp_path) is False


def test_missing_relative_root_forces_pub_get(tmp_path):
    _tree(tmp_path)
    shutil.rmtree(tmp_path / "app" / "third_party" / "fork")
    assert _run(tmp_path) is False


def test_stamp_mismatch_forces_pub_get(tmp_path):
    _tree(tmp_path, stamp="OLD")
    assert _run(tmp_path) is False


def test_missing_stamp_or_config_forces_pub_get(tmp_path):
    _tree(tmp_path, stamp=None)
    assert _run(tmp_path) is False
    shutil.rmtree(tmp_path / "app")
    shutil.rmtree(tmp_path / "pubcache")
    _tree(tmp_path, config=False)
    assert _run(tmp_path) is False


def test_unreadable_config_forces_pub_get(tmp_path):
    _tree(tmp_path)
    (tmp_path / "app" / ".dart_tool" / "package_config.json").write_text("{not json")
    assert _run(tmp_path) is False
