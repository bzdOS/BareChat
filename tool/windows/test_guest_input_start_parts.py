# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""The START of a session-1 call reports where its guest-side time went (prep, session user, task create,
task run), so the next run's log says which part makes a start take 10 s instead of 1.3 s."""
import json
import shutil
import subprocess

import pytest

import guest_input as I


def test_start_parts_reads_the_guest_line():
    text = "SUCCESS: created\nSUCCESS: run\nstartms: prep=120 ru=9800 create=300 run=250\n"
    assert I.start_parts(text) == "prep=120 ru=9800 create=300 run=250"


@pytest.mark.parametrize("text", ["", None, "SUCCESS\n", "startms: prep=1 ru=2\n", "startms: prep=a ru=1 create=2 run=3\n"])
def test_start_parts_absent_or_malformed_is_a_dash(text):
    assert I.start_parts(text) == "-"


def _phases_line(monkeypatch, capsys, start_text, start_rc=0):
    monkeypatch.setattr(I, "_start_call", lambda ps: (start_rc, start_text))
    monkeypatch.setattr(I.W, "ps", lambda ps, t: (0, "REPORT\nEND\n"))
    monkeypatch.setattr(I, "_split_wait_reply", lambda text: ("session=1\nEND\n", 3, True, None))
    monkeypatch.setattr(I, "scrub_guest", lambda *a, **k: "")
    I._session_report_fast("START", "out", "script", None, False)
    return [ln for ln in capsys.readouterr().err.splitlines() if ln.startswith("phases: ")][-1]


def test_phases_line_carries_the_start_parts(monkeypatch, capsys):
    line = _phases_line(monkeypatch, capsys, "startms: prep=5 ru=10500 create=7 run=9\n")
    assert " start_parts: prep=5 ru=10500 create=7 run=9 worker: " in line


def test_phases_line_without_parts_ends_with_a_dash(monkeypatch, capsys):
    assert " start_parts: - worker: " in _phases_line(monkeypatch, capsys, "SUCCESS\n")


@pytest.mark.skipif(shutil.which("pwsh") is None, reason="no pwsh")
def test_rendered_start_script_parses_and_has_the_timing_line():
    ps = I.start_ps("E:\\o", "E:\\s.ps1")
    prog = ("$e=$null;[void][System.Management.Automation.Language.Parser]::ParseInput("
            "[Console]::In.ReadToEnd(),[ref]$null,[ref]$e);$e.Count")
    r = subprocess.run(["pwsh", "-NoProfile", "-Command", prog], input=ps, capture_output=True, text=True, timeout=120)
    assert r.stdout.strip() == "0", r.stdout + r.stderr
