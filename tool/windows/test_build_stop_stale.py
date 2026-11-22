# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# purpose: Structural test (no PowerShell on the host, so build.ps1 cannot be run
#   offline) that build.ps1 stops processes running from this tree's build\windows
#   dir before flutter build: matched by path prefix, case-insensitive, not by name,
#   and called before the build starts. BUILD_PS1 env var points it at another copy.
import os
import re

HERE = os.path.dirname(os.path.abspath(__file__))
SRC = os.environ.get("BUILD_PS1", os.path.join(HERE, "build.ps1"))


def _src():
    return open(SRC, encoding="utf-8").read()


def _func():
    m = re.search(r"function Stop-StaleBuildProcesses \{.*?\n\}\n", _src(), re.S)
    assert m, "build.ps1 has no Stop-StaleBuildProcesses"
    return m.group(0)


def test_matches_by_path_prefix_case_insensitive_not_name():
    f = _func()
    assert "StartsWith($prefix, [System.StringComparison]::OrdinalIgnoreCase)" in f
    assert "TrimEnd('\\') + '\\'" in f  # trailing separator: build\windows2 must not match
    assert "ProcessName" not in f and "$_.Name" not in f and "-Name" not in f


def test_waits_bounded_and_fails_loudly():
    f = _func()
    assert "AddSeconds(10)" in f and "exit 1" in f and "Stop-Process" in f
    assert "PID {0} {1}" in f


def test_called_on_this_trees_build_dir_before_flutter_build():
    s = _src()
    call = s.find('Stop-StaleBuildProcesses -BuildRoot (Join-Path $workDir "build\\windows")')
    build = s.find('Write-Log ("Running flutter build windows')
    assert 0 < call < build
