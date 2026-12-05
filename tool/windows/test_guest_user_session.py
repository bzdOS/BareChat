# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# MODULE: test_guest_user_session.py
# purpose: Behaviour of the guest PowerShell that finds "the user session"
#   (the SessionId of the lowest explorer.exe session above 0), its user, and
#   the console-binding probe of stand_reach.
# intent: The real PowerShell text from guest_agent / stand_scenario runs under
#   pwsh with Get-Process, qwinsta and tscon replaced by PS functions that
#   return fake data; nothing reads the source as text.
# context: pwsh is a host tool; the tests skip when it is missing.
"""Run the guest's session-finding PowerShell under pwsh with faked processes."""
import json
import os
import shutil
import subprocess
import sys

import pytest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import guest_agent as G  # noqa: E402
import stand_scenario as S  # noqa: E402
import guest_input as I  # noqa: E402
import guest_reset_app as R  # noqa: E402

PWSH = shutil.which("pwsh") or ("/snap/bin/pwsh" if os.path.exists("/snap/bin/pwsh") else None)
pytestmark = pytest.mark.skipif(PWSH is None, reason="pwsh is not installed")

FAKES = r"""
$fake = @(ConvertFrom-Json $env:FAKE_PROCS)
function Get-Process {
  param($Name, [switch]$IncludeUserName, $ErrorAction, $Id)
  foreach ($p in $fake) { if ($p.Name -like $Name) { $p } }
}
"""


def run_ps(body, procs, env_extra=None):
    env = dict(os.environ, FAKE_PROCS=json.dumps(procs), **(env_extra or {}))
    r = subprocess.run([PWSH, "-NoProfile", "-NonInteractive", "-Command",
                        FAKES + body], env=env, capture_output=True,
                       text=True, timeout=120)
    assert r.returncode == 0, r.stderr
    return r.stdout


def proc(name, sess, user="HOST\\bcwin"):
    return {"Name": name, "SessionId": sess, "UserName": user}


def user_session(procs):
    return run_ps(G.USER_SESSION_FN + "\n$i = Get-UserSessionId\n"
                  "if ($null -eq $i) { 'none' } else { [string]$i }",
                  procs).strip()


def session_user(procs):
    return run_ps(G.USER_SESSION_FN + G.SCHTASKS_HELPER +
                  "\n'[' + (Get-SessionUser) + ']'", procs).strip()


def test_explorer_only_in_55_is_the_user_session():
    procs = [proc("explorer", 55), proc("svchost", 0, "NT AUTHORITY\\SYSTEM")]
    assert user_session(procs) == "55"
    assert session_user(procs) == "[HOST\\bcwin]"


def test_lowest_explorer_session_above_zero_wins():
    procs = [proc("explorer", 55), proc("explorer", 0, "SYS\\x"),
             proc("explorer", 3, "HOST\\other")]
    assert user_session(procs) == "3"
    assert session_user(procs) == "[HOST\\other]"


def test_session_one_is_not_special():
    procs = [proc("explorer", 55)]
    assert user_session(procs) == "55"
    assert session_user([proc("notepad", 1)]) == "[]"


def test_no_explorer_means_no_user_session_and_empty_user():
    procs = [proc("LogonUI", 1), proc("svchost", 0)]
    assert user_session(procs) == "none"
    assert session_user(procs) == "[]"
    assert session_user([proc("explorer", 0)]) == "[]"


def _reach(procs, qwinsta_rows, tscon_works, tmp_path):
    log = tmp_path / "tscon.log"
    # qwinsta shows the Disc row until tscon is called (when it works)
    body = (
        "$log = $env:TSCON_LOG\n"
        "function tscon { $global:tsconCalled = $true; "
        "Add-Content $log (($args) -join ' ') }\n"
        "function qwinsta {\n"
        "  if ($global:tsconCalled -and $env:TSCON_WORKS -eq '1') {\n"
        "    $env:QW_ROWS -replace 'Disc', 'Active' -split \"`n\" }\n"
        "  else { $env:QW_ROWS -split \"`n\" } }\n"
        + S.reach_console_ps())
    out = run_ps(body, procs, {"QW_ROWS": qwinsta_rows, "TSCON_LOG": str(log),
                               "TSCON_WORKS": "1" if tscon_works else "0"})
    called = log.read_text().strip() if log.exists() else ""
    return " ".join(out.split()), called


QW = (" SESSIONNAME USERNAME ID STATE\n"
      " services 0 Disc\n"
      "  bcwin 55 Disc\n"
      " console 7 Conn")


def test_reach_detached_user_session_is_rebound_with_its_own_id(tmp_path):
    out, called = _reach([proc("explorer", 55)], QW, True, tmp_path)
    assert out == "S1=Disc tscon=ok"
    assert called == "55 /dest:console"


def test_reach_tscon_failure_names_the_session(tmp_path):
    out, called = _reach([proc("explorer", 55)], QW, False, tmp_path)
    assert out == "S1=Disc tscon=fail sess=55"
    assert called == "55 /dest:console"


def test_reach_attached_session_is_left_alone(tmp_path):
    qw = QW.replace("bcwin 55 Disc", "bcwin 55 Active")
    out, called = _reach([proc("explorer", 55)], qw, True, tmp_path)
    assert out == "S1=console" and called == ""


def test_reach_ignores_other_detached_rows(tmp_path):
    # a Disc row for session 1 is not the user session's row
    qw = " services 0 Disc\n  old 1 Disc\n  bcwin 55 Active"
    out, called = _reach([proc("explorer", 55)], qw, True, tmp_path)
    assert out == "S1=console" and called == ""


def test_reach_without_explorer_prints_unknown_marker(tmp_path):
    out, called = _reach([proc("svchost", 0)], QW, True, tmp_path)
    assert out == "S1=?" and called == ""


# The host-side judgment: the report's session must be the user session, whatever its number.
@pytest.mark.parametrize("sess,user,ok", [
    ("55", "55", True),      # the console session after several logoff/logon cycles
    ("1", "1", True),
    ("55", None, True),      # no usersession line (lost or no explorer): a session above 0 suffices
    ("55", "", True),
    ("0", None, False),      # the services session: empty desktop
    ("0", "0", False),
    ("3", "55", False),      # a different user session than explorer's
    (None, "55", False),
    ("x", "55", False),
])
def test_in_user_session(sess, user, ok):
    assert G.in_user_session(sess, user) is ok


def test_reset_judge_accepts_any_user_session_number():
    ok, text = R.judge("session=55\nusersession=55\nEND\n")
    assert ok, text
    ok, text = R.judge("session=0\nusersession=55\nEND\n")
    assert not ok and "session 0" in text and "55" in text


def test_input_judge_follows_the_user_session():
    ok, text = I.judge("text", {"session": "4", "usersession": "55"}, 0)
    assert not ok and "not the user session 55" in text


def test_check_text_report_follows_the_user_session():
    I.check_text_report("session=55\r\nusersession=55\r\nEND\r\n")
    with pytest.raises(G.GuestError):
        I.check_text_report("session=0\r\nusersession=55\r\nEND\r\n")
