# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_TEST_GUEST_INPUT_MODULE
# MODULE: test_guest_input.py
# purpose: Test guest_input.py without a guest: argument parsing, key tables,
#   the generated PowerShell, and the verdict line.
# input: none (pytest)
# output: pass/fail
# sideEffects: none
# usedBy: [pytest]
# END_TEST_GUEST_INPUT_MODULE
import base64
import os
import subprocess
import sys

import pytest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import guest_input as I  # noqa: E402


def test_parse_click():
    a = I.parse_args(["click", "120", "340"])
    assert (a.cmd, a.x, a.y) == ("click", 120, 340)


def test_parse_click_rejects_negative_and_text():
    for bad in (["click", "-1", "5"], ["click", "a", "5"], ["click", "5"]):
        with pytest.raises(SystemExit):
            I.parse_args(bad)


def test_parse_type_and_file():
    assert I.parse_args(["type", "h\u00e9llo"]).text == "h\u00e9llo"
    assert I.parse_args(["text-file", "C:/x/p.txt"]).path == "C:/x/p.txt"


@pytest.mark.parametrize("name,expect", [
    ("Enter", [(0x0D, False)]),
    ("tab", [(0x09, False)]),
    ("Escape", [(0x1B, False)]),
    ("Backspace", [(0x08, False)]),
    ("Left", [(0x25, True)]),
    ("Down", [(0x28, True)]),
    ("Delete", [(0x2E, True)]),
    ("F4", [(0x73, False)]),
    ("Alt+F4", [(0x12, False), (0x73, False)]),
    ("Ctrl+A", [(0x11, False), (0x41, False)]),
    ("ctrl+shift+Left", [(0x11, False), (0x10, False), (0x25, True)]),
])
def test_key_table(name, expect):
    assert I.parse_key(name) == expect


def test_key_unknown():
    for bad in ("Frobnicate", "Ctrl+", "A+B", ""):
        with pytest.raises(I.G.GuestError):
            I.parse_key(bad)


def test_script_click_flags():
    s = I.build_script("click", x=10, y=20)
    assert "SetProcessDPIAware" in s
    assert "$x = 10" in s and "$y = 20" in s
    assert "Click($x, $y, $right)" in s and "$right = $false" in s
    assert "0x8000" in s and "0x02" in s and "0x04" in s


def test_script_key_uses_vk_and_extended():
    s = I.build_script("key", keys=I.parse_key("Alt+F4"))
    assert "'18:0','115:0'" in s.replace(" ", "")
    s = I.build_script("key", keys=I.parse_key("Left"))
    assert "@('37:1')" in s.replace(" ", "")


def test_script_type_is_unicode_and_hides_text():
    text = "p\u00e4ss\u4e2d'\"$x"
    s = I.build_script("type", text=text)
    assert text not in s and "pass" not in s
    assert base64.b64encode(text.encode("utf-16-le")).decode() in s
    assert "0x04" in s  # KEYEVENTF_UNICODE


def test_script_text_file_deletes_file():
    s = I.build_script("text-file", path="C:/g/pw.txt")
    assert "C:/g/pw.txt" in s
    assert "Remove-Item" in s and "finally" in s


def test_verdict_has_length_not_text():
    secret = "hunter2-secret"
    line = I.verdict("type", {"sent": "28", "expected": "28"}, len(secret))
    assert secret not in line and "14" in line


def test_verdict_failure_when_short_send():
    ok, text = I.judge("type", {"session": "1", "sent": "10", "expected": "28"}, 14)
    assert not ok and "10" in text


def test_judge_ok_and_text_file_must_delete():
    ok, _ = I.judge("text-file", {"session": "1", "sent": "4",
                                  "expected": "4", "deleted": "1"}, 2)
    assert ok
    ok, text = I.judge("text-file", {"session": "1", "sent": "4",
                                     "expected": "4", "deleted": "0"}, 2)
    assert not ok and "delet" in text


def test_judge_wrong_session():
    ok, text = I.judge("click", {"session": "0", "sent": "2",
                                 "expected": "2"}, 0)
    assert not ok and "session" in text


def test_right_click_parses_and_uses_right_button_flags():
    a = I.parse_args(["click", "--right", "5", "6"])
    assert a.right and (a.x, a.y) == (5, 6)
    assert not I.parse_args(["click", "5", "6"]).right
    s = I.build_script("click", x=5, y=6, right=True)
    assert "$right = $true" in s
    assert "0x08" in s and "0x10" in s   # right down / right up


def test_close_script_and_verdict():
    s = I.build_script("close", name="barechat")
    assert "CloseMainWindow" in s and "'barechat'" in s
    assert "Stop-Process" not in s and "taskkill" not in s.lower()
    ok, text = I.judge("close", {"session": "1", "sent": "1", "expected": "1",
                                 "left": "0"}, 0)
    assert ok and "closed 1 of 1" in text
    ok, text = I.judge("close", {"session": "1", "sent": "0", "expected": "0",
                                 "left": "0"}, 0)
    assert not ok and "no running process" in text
    ok, text = I.judge("close", {"session": "1", "sent": "0", "expected": "1",
                                 "left": "1"}, 0)
    assert not ok and "still running" in text


def test_close_parses():
    assert I.parse_args(["close", "barechat.exe"]).name == "barechat.exe"


def test_check_png():
    assert I.check_png(b"\x89PNG\r\n\x1a\n" + b"x" * 2000)[0]
    assert not I.check_png(b"P6 not a png" + b"x" * 2000)[0]
    assert not I.check_png(b"\x89PNG\r\n\x1a\n")[0]


def test_screenshot_runs_virsh_and_keeps_png(tmp_path, monkeypatch):
    monkeypatch.setenv("BC_GUEST_DOMAIN", "dom")
    target = tmp_path / "f.png"
    seen = {}

    def fake_run(cmd, **kw):
        seen["cmd"] = cmd
        target.write_bytes(b"\x89PNG\r\n\x1a\n" + b"x" * 2000)
        return subprocess.CompletedProcess(cmd, 0, "", "")
    monkeypatch.setattr(I.subprocess, "run", fake_run)
    ok, text = I.screenshot(str(target))
    assert ok and "screenshot" in text and target.exists()
    assert seen["cmd"][2:] == ["screenshot", "dom", "--file", str(target)]


def test_screenshot_removes_a_non_png(tmp_path, monkeypatch):
    monkeypatch.setenv("BC_GUEST_DOMAIN", "dom")
    target = tmp_path / "f.png"

    def fake_run(cmd, **kw):
        target.write_bytes(b"junk" * 500)
        return subprocess.CompletedProcess(cmd, 0, "", "")
    monkeypatch.setattr(I.subprocess, "run", fake_run)
    ok, _ = I.screenshot(str(target))
    assert not ok and not target.exists()


def test_task_names_are_per_run():
    assert I.task_name(11) != I.task_name(12)


def test_start_script_retries_schtasks_and_accepts_success_text():
    import guest_launch as L
    for start, tn in ((I.START, I.TASK), (L.START, L.TASK)):
        s = start.replace("@SCHHELPER@", I.G.SCHTASKS_HELPER)
        assert "Invoke-Sch /Create" in s and "Invoke-Sch /Run" in s
        assert "-match 'SUCCESS'" in s and "foreach ($try in 1..3)" in s
        assert "$LASTEXITCODE -ne 0" not in s
        assert "@TASK@" in s   # the name is filled per run, not fixed


def test_type_stdin_keeps_text_off_the_command_line(monkeypatch):
    import io
    monkeypatch.setattr(I.sys, "stdin", io.StringIO("s3cret-pw\n"))
    a = I.parse_args(["type", "--stdin"])
    assert a.text == "s3cret-pw"
    for bad in (["type"], ["type", "x", "--stdin"]):
        with pytest.raises(SystemExit):
            I.parse_args(bad)


def test_text_file_delete_retries_and_reports_the_error():
    s = I.build_script("text-file", path="C:/g/pw.txt")
    assert "foreach ($try in 1..5)" in s and "deleteerr=" in s


def test_scroll_wheel_down_is_negative_and_up_positive():
    a = I.parse_args(["scroll", "10", "20", "3"])
    assert (a.x, a.y, a.notches, a.up) == (10, 20, 3, False)
    assert I.parse_args(["scroll", "--up", "1", "2", "3"]).up
    s = I.build_script("scroll", x=10, y=20, notches=-3)
    assert "Scroll(10, 20, -3)" in s and "0x0800" in s
    assert "Scroll(10, 20, 3)" in I.build_script("scroll", x=10, y=20,
                                                 notches=3)


class _FakeGuest:
    """A transport double: records the PowerShell it is given; files exist
    until a Remove-Item script runs (unless `stuck`)."""

    def __init__(self, start_rc=0, stuck=False, report=None, write_fails=False):
        self.start_rc, self.stuck = start_rc, stuck
        self.report, self.write_fails = report, write_fails
        self.present = True
        self.removals = 0

    def guest_ps(self, script, timeout=0):
        if "Remove-Item" in script:
            self.removals += 1
            if not self.stuck:
                self.present = False
            left = "LEFT C:\\g\\input1.ps1\n" if self.present else ""
            return 0, left + "CHECKED\n"
        return self.start_rc, "start failed"

    def guest_read(self, path):
        if self.report is not None:
            return self.report
        raise I.G.GuestError("no report")

    def guest_write(self, path, blob):
        self.present = True
        if self.write_fails:
            raise I.G.GuestError("write broke half way")


def _drive(monkeypatch, fake, blob=None):
    monkeypatch.setattr(I.G, "guest_ps", fake.guest_ps)
    monkeypatch.setattr(I.G, "guest_read", fake.guest_read)
    monkeypatch.setattr(I.G, "guest_write", fake.guest_write)
    monkeypatch.setattr(I.time, "sleep", lambda s: None)
    return I.session_report("start", "C:\\g\\input1", "C:\\g\\input1.ps1",
                            blob=blob)


def test_failed_step_still_deletes_and_verifies_the_guest_script(monkeypatch):
    fake = _FakeGuest(start_rc=1)
    with pytest.raises(I.G.GuestError, match="could not start"):
        _drive(monkeypatch, fake)
    assert fake.removals == 1 and not fake.present


def test_a_file_that_stays_is_named_without_its_content(monkeypatch):
    fake = _FakeGuest(start_rc=1, stuck=True)
    with pytest.raises(I.G.GuestError) as err:
        _drive(monkeypatch, fake)
    assert str(err.value) == "cleanup C:\\g\\input1.ps1"


def test_success_leaves_no_guest_files(monkeypatch):
    fake = _FakeGuest(report=b"session=1\nEND\n")
    assert "END" in _drive(monkeypatch, fake, blob=b"x")
    assert fake.removals == 1 and not fake.present


def test_report_timeout_leaves_no_guest_files(monkeypatch):
    fake = _FakeGuest(start_rc=0)
    clock = iter(range(0, 10000, 50))
    monkeypatch.setattr(I.time, "time", lambda: next(clock))
    assert _drive(monkeypatch, fake, blob=b"x") == ""
    assert fake.removals == 1 and not fake.present


def test_failed_script_write_leaves_no_guest_files(monkeypatch):
    fake = _FakeGuest(write_fails=True)
    with pytest.raises(I.G.GuestError, match="write broke"):
        _drive(monkeypatch, fake, blob=b"x")
    assert fake.removals == 1 and not fake.present


def test_host_exception_leaves_no_guest_files(monkeypatch):
    fake = _FakeGuest()
    fake.guest_read = lambda p: (_ for _ in ()).throw(KeyboardInterrupt())
    with pytest.raises(KeyboardInterrupt):
        _drive(monkeypatch, fake, blob=b"x")
    assert fake.removals == 1 and not fake.present


def test_cleanup_ends_the_task_retries_up_to_20s_and_a_left_file_still_fails():
    seen = []
    I.G.guest_ps, orig = (lambda s, timeout=0: (seen.append(s) or (0, "CHECKED"))), I.G.guest_ps
    try:
        assert I.scrub_guest("C:\\g\\o", "C:\\g\\o.ps1") == ""
    finally:
        I.G.guest_ps = orig
    # 40 tries 500 ms apart: about 20 s for a file a scanner still holds
    assert "schtasks /End" in seen[0] and "foreach ($t in 1..40)" in seen[0]
    assert "Start-Sleep -Milliseconds 500" in seen[0]
    # the script carries the typed text (a password at login): a file still
    # present after every retry stays a FAIL, never a warning
    left, _ = _scrub_with([(0, "LEFT C:\\g\\o.ps1\nCHECKED")])
    assert left == "C:\\g\\o.ps1"


def test_ru_comes_from_session1_explorer_owner():
    import guest_launch as L
    for start in (I.START, L.START):
        s = (start.replace("@SESSION1RU@", I.G.SESSION1_RU)
             .replace("@SCHHELPER@", I.G.SCHTASKS_HELPER))
        assert "-Name explorer -IncludeUserName" in s
        assert "$_.SessionId -eq 1" in s
        assert "/RU $ru /IT" in s and "@RUNAS@" not in s
        assert "if (-not $ru)" in s and "exit 7" in s
        assert s.index("exit 7") < s.index("Invoke-Sch /Create")
    assert I.G.NO_SESSION1_USER == "no interactive user in session 1"


def test_key_script_releases_modifiers_in_finally():
    ps = I.build_script("key", keys=I.parse_key("Ctrl+A"))
    fin = ps.split("} finally {", 1)[1]
    assert "[Inp]::Release($vks, $ext)" in fin
    assert "public static void Release" in ps


def test_start_hang_reports_guest_process_table(monkeypatch):
    def fake_ps(script, timeout=0):
        if script == "start":
            raise I.G.GuestError("guest process 6068 did not finish in 120s")
        if "Win32_Process" in script:
            return 0, "P 4 ppid=1 powershell.exe\nDIAG-DONE\n"
        return 0, "CHECKED\n"
    monkeypatch.setattr(I.G, "guest_ps", fake_ps)
    monkeypatch.setattr(I.G, "guest_write", lambda p, b: None)
    monkeypatch.setattr(I.time, "sleep", lambda s: None)
    with pytest.raises(I.G.GuestError) as err:
        I.session_report("start", "C:\\g\\input1", "C:\\g\\input1.ps1", blob=b"x")
    msg = str(err.value)
    assert "did not finish" in msg and "ppid=1" in msg
    assert "before any input was sent" in msg


def _scrub_with(replies):
    seen = []
    it = iter(replies)

    def fake(s, timeout=0):
        seen.append((s, timeout))
        r = next(it)
        if isinstance(r, Exception):
            raise r
        return r
    orig, I.G.guest_ps = I.G.guest_ps, fake
    try:
        return I.scrub_guest("C:\\g\\o", "C:\\g\\o.ps1"), seen
    finally:
        I.G.guest_ps = orig


def test_scrub_retries_once_after_a_failed_call():
    got, seen = _scrub_with([I.G.GuestError("boom"), (0, "CHECKED")])
    assert got == "" and len(seen) == 2


def test_scrub_retries_once_after_a_timeout_or_missing_checked():
    got, seen = _scrub_with(
        [subprocess.TimeoutExpired("x", 1), (0, "CHECKED")])
    assert got == "" and len(seen) == 2
    got, seen = _scrub_with([(0, "garbage"), (0, "CHECKED")])
    assert got == "" and len(seen) == 2


def test_scrub_still_fails_when_the_file_is_left(monkeypatch):
    left = (0, "LEFT C:\\g\\o.ps1\nCHECKED")
    got, _ = _scrub_with([left, left])
    assert got == "C:\\g\\o.ps1"
    # both calls fail to confirm: the path comes back
    got, seen = _scrub_with([I.G.GuestError("a"), I.G.GuestError("b")])
    assert got == "C:\\g\\o.ps1" and len(seen) == 2
    # and session_report turns a left file into a hard failure
    calls = []

    def ps(s, timeout=0):
        calls.append(s)
        if "schtasks /End" in s:
            return left
        return (0, "")
    monkeypatch.setattr(I.G, "guest_ps", ps)
    monkeypatch.setattr(I.G, "guest_read", lambda p: b"x\nEND")
    monkeypatch.setattr(I.time, "sleep", lambda s: None)
    with pytest.raises(I.G.GuestError, match="cleanup"):
        I.session_report("start", "C:\\g\\o", "C:\\g\\o.ps1")


def test_scrub_script_retry_window_is_at_least_20_tries():
    import re
    _, seen = _scrub_with([(0, "CHECKED")])
    n = int(re.search(r"foreach \(\$t in 1\.\.(\d+)\)", seen[0][0]).group(1))
    assert n >= 20 and seen[0][1] >= n * 0.5 + 30
