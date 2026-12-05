# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# purpose: Owner order 05.12, nothing of a build or scenario goes to C:. Every
#   session-1 script (input verbs, launch, reset_app) sets TEMP and TMP to
#   E:\bc-guest\usertemp as its first statement (Add-Type compiles into TEMP,
#   and the profile volume C:\ProfileDisk ran full), and the agent-side START
#   creates and grants that directory before the task is registered. The
#   scripts are the ones the modules generate; the defaults of the guest
#   scratch, store and scenario directories are asserted by value.
import os
import sys

import pytest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import guest_agent as G  # noqa: E402
import guest_build as B  # noqa: E402
import guest_input as I  # noqa: E402
import guest_launch as L  # noqa: E402
import guest_reset_app as R  # noqa: E402
import preview_exit as P  # noqa: E402
import reaction_wire as W  # noqa: E402

TEMP = "E:\\bc-guest\\usertemp"


def _first_statements(script):
    lines = [ln.strip() for ln in script.splitlines() if ln.strip()]
    return lines[0]


def _assert_temp_first(script):
    first = _first_statements(script)
    assert first == f"$env:TEMP = '{TEMP}'; $env:TMP = '{TEMP}'", first
    assert "@S1TEMP@" not in script


def test_constants():
    assert G.SESSION1_TEMP == TEMP
    assert G.DEFAULT_TMP == "E:\\bc-guest\\tmp"
    assert B.DEFAULT_GUEST_STORE == "E:/bc-store"
    assert P.GUEST_DIR == "E:\\bc-prevexit"
    assert W.GUEST_DIR == "E:\\bc-p1171"


def test_guest_tmp_default_and_env_override(monkeypatch):
    monkeypatch.delenv("BC_GUEST_TMP", raising=False)
    assert G.guest_tmp() == "E:\\bc-guest\\tmp"
    monkeypatch.setenv("BC_GUEST_TMP", "X:\\t")
    assert G.guest_tmp() == "X:\\t"


@pytest.mark.parametrize("kind,kw", [("click", {"x": 1, "y": 2}),
                                     ("text", {"text": "x"}),
                                     ("key", {"keys": [(0x0D, False)]})])
def test_input_script_sets_temp_first(kind, kw):
    _assert_temp_first(I.build_script(kind, **kw))


def test_reset_script_sets_temp_first():
    _assert_temp_first(R.build_script())


def test_launch_script_sets_temp_first_and_start_prepares_dir(monkeypatch, capsys):
    seen, blobs = [], []

    def guest_ps(script, timeout=1800):
        seen.append(script)
        if "Invoke-Sch /Create" in script:
            return 7, "NO_SESSION1_USER\n"   # ends main right after START
        return 0, ""
    monkeypatch.setattr(G, "guest_ps", guest_ps)
    monkeypatch.setattr(G, "guest_write", lambda p, b: blobs.append(b))
    monkeypatch.setattr(G, "guest_mkdirs", lambda p: None)
    monkeypatch.setattr(G, "guest_tmp", lambda: "E:\\t")
    monkeypatch.setattr(L.time, "sleep", lambda s: None)
    monkeypatch.setattr(sys, "argv", ["guest_launch.py", "--exe", "C:\\a\\x.exe",
                                      "--frame", "/dev/null", "--run-as", "d\\u"])
    with pytest.raises(SystemExit):
        L.main()
    _assert_temp_first(blobs[0].decode("utf-8-sig"))
    start = [s for s in seen if "Invoke-Sch /Create" in s][0]
    _assert_prep_before_task(start)


def _assert_prep_before_task(start):
    assert "@S1TEMPPREP@" not in start
    mk = start.index(f"New-Item -ItemType Directory -Force -Path '{TEMP}'")
    grant = start.index(f"icacls '{TEMP}' /grant '*S-1-5-32-545:(OI)(CI)M'")
    create = start.index("Invoke-Sch /Create")
    assert mk < grant < create


def test_input_start_prepares_the_dir():
    _assert_prep_before_task(I.start_ps("E:\\o", "E:\\o.ps1"))


def test_reset_start_prepares_the_dir(monkeypatch, capsys):
    sent = {}

    def session_report(start_ps, out, script, blob=None):
        sent["start"] = start_ps
        return "session=1\nEND\n"
    monkeypatch.setattr(G, "guest_tmp", lambda: "E:\\scratch")
    monkeypatch.setattr(G, "guest_mkdirs", lambda *a: None)
    monkeypatch.setattr(R.I, "session_report", session_report)
    monkeypatch.setattr(sys, "argv", ["guest_reset_app.py"])
    with pytest.raises(SystemExit):
        R.main()
    _assert_prep_before_task(sent["start"])
