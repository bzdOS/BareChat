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
import re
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


def test_close_left_reports_last_exit_stage():
    kv = {"session": "1", "sent": "0", "expected": "1", "left": "1",
          "exitstage": "[12:00:01] exit: engine release begin"}
    ok, text = I.judge("close", kv, 0)
    assert not ok and "1 process(es) still running after close" in text
    assert "last exit stage: [12:00:01] exit: engine release begin" in text


def test_close_left_without_exitstage_says_none():
    ok, text = I.judge("close", {"session": "1", "sent": "0", "expected": "1",
                                 "left": "1"}, 0)
    assert not ok and text.endswith("last exit stage: none")


def test_close_ok_ignores_exitstage():
    ok, text = I.judge("close", {"session": "1", "sent": "1", "expected": "1",
                                 "left": "0", "exitstage": "exit: x"}, 0)
    assert ok and "closed 1 of 1" in text and "exit stage" not in text


def test_close_script_reads_launch_log_only_when_left():
    s = I.build_script("close", name="barechat")
    assert "exitstage=" in s and "ReadWrite" in s


def test_close_exitstage_parses_end_to_end():
    kv = I.parse("session=1\nusersession=1\nsent=0\nexpected=1\nleft=1\n"
                 "exitstage=[12:00:01] exit: WM_DESTROY\nEND\n")
    assert kv["exitstage"] == "[12:00:01] exit: WM_DESTROY"


def test_close_parses():
    assert I.parse_args(["close", "barechat.exe"]).name == "barechat.exe"


def test_close_foreign_script_has_allowlist_and_no_titles():
    s = I.build_script("close-foreign")
    for n in ("explorer", "TextInputHost", "ShellExperienceHost",
              "StartMenuExperienceHost", "SearchHost", "SearchApp",
              "ApplicationFrameHost", "LockApp", "SystemSettings", "ctfmon",
              "sihost", "dwm", "barechat"):
        assert f"'{n}'" in s
    assert "MainWindowHandle" in s and "CloseMainWindow" in s
    assert "Stop-Process" in s
    assert "MainWindowTitle" not in s and "WindowTitle" not in s
    assert "foreign=" in s


def test_close_foreign_parses():
    assert I.parse_args(["close-foreign"]).cmd == "close-foreign"


def _cf(foreign, left, exp, session="1"):
    kv = {"session": session, "usersession": "1", "sent": "0",
          "expected": exp, "left": left}
    if foreign is not None:
        kv["foreign"] = foreign
    return kv


def test_close_foreign_nothing_foreign_is_ok():
    ok, text = I.judge("close-foreign", _cf(None, "0", "0"), 0)
    assert ok and text == "no foreign windows"


def test_close_foreign_killed_is_ok_and_named():
    ok, text = I.judge("close-foreign",
                       _cf("notepad:4884:killed,calc:7:closed", "0", "2"), 0)
    assert ok
    assert text == ("closed foreign windows: notepad:4884:killed, "
                    "calc:7:closed")


def test_close_foreign_left_fails_and_names_it():
    ok, text = I.judge("close-foreign",
                       _cf("notepad:4884:left,calc:7:closed", "1", "2"), 0)
    assert not ok and "notepad:4884:left" in text


def test_close_foreign_wrong_session_fails():
    ok, text = I.judge("close-foreign", _cf(None, "0", "0", session="0"), 0)
    assert not ok and "not the user session" in text


def test_close_foreign_parse_report_end_to_end():
    kv = I.parse("session=1\nusersession=1\nforeign=notepad:4884:killed\n"
                 "left=0\nsent=1\nexpected=1\nEND\n")
    ok, text = I.judge("close-foreign", kv, 0)
    assert ok and "notepad:4884:killed" in text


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
        if "Win32_Process" in script or "Stop-Process" in script or (
                "schtasks /End" in script and "Remove-Item" not in script):
            return 0, "CHECKED\n"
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
    # nothing LEFT: the one fast call ends the task, removes once, no loop
    assert len(seen) == 1
    assert "schtasks /End" in seen[0] and "Remove-Item" in seen[0]
    assert "1..40" not in seen[0]
    left_then = []
    I.G.guest_ps = lambda s, timeout=0: (left_then.append(s) or (
        0, "LEFT C:\\g\\o.ps1\nCHECKED" if "schtasks /End" in s else "CHECKED"))
    try:
        I.scrub_guest("C:\\g\\o", "C:\\g\\o.ps1")
    finally:
        I.G.guest_ps = orig
    # something LEFT: slow path with 40 tries 500 ms apart (about 20 s)
    loop = [x for x in left_then if "foreach ($t in 1..40)" in x]
    assert loop and "Start-Sleep -Milliseconds 500" in loop[0]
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
        assert "$_.SessionId -gt 0" in s and "SessionId -eq 1" not in s
        assert "/RU $ru /IT" in s and "@RUNAS@" not in s
        assert "if (-not $ru)" in s and "exit 7" in s
        assert s.index("exit 7") < s.index("Invoke-Sch /Create")
    assert I.G.NO_SESSION1_USER == (
        "no interactive user (no explorer.exe in any user session)")


def test_key_script_releases_modifiers_in_finally():
    ps = I.build_script("key", keys=I.parse_key("Ctrl+A"))
    fin = ps.split("} finally {", 1)[1]
    assert "[Inp]::Release($vks, $ext)" in fin
    assert "public static void Release" in ps


def test_start_hang_reports_guest_process_table(monkeypatch):
    def fake_ps(script, timeout=0):
        if script == "start":
            raise I.G.GuestError("guest process 6068 did not finish in 120s")
        if "DIAG-DONE" in script:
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


def _scrub_with(replies, secret=True):
    """Each reply answers one pass's decisive call (the end-task call, the
    first of a pass); the rest of the pass answers CHECKED, a left file is
    reported by the Remove-Item call from the reply text."""
    seen = []
    it = iter(replies)
    state = {}

    def fake(s, timeout=0):
        seen.append((s, timeout))
        if "schtasks /End" in s:
            state["r"] = next(it)
            if isinstance(state["r"], Exception):
                raise state["r"]
            return state["r"]
        if "1..40" in s:
            return state["r"]
        return 0, "CHECKED"
    orig, I.G.guest_ps = I.G.guest_ps, fake
    try:
        return I.scrub_guest("C:\\g\\o", "C:\\g\\o.ps1", secret=secret), seen
    finally:
        I.G.guest_ps = orig


def _passes(seen):
    return sum("schtasks /End" in x[0] for x in seen)


def test_scrub_retries_once_after_a_failed_call():
    got, seen = _scrub_with([I.G.GuestError("boom"), (0, "CHECKED")])
    assert got == "" and _passes(seen) == 2


def test_scrub_retries_once_after_a_timeout_or_missing_checked():
    got, seen = _scrub_with(
        [subprocess.TimeoutExpired("x", 1), (0, "CHECKED")])
    assert got == "" and _passes(seen) == 2
    got, seen = _scrub_with([(0, "garbage"), (0, "CHECKED")])
    assert got == "" and _passes(seen) == 2


def test_scrub_still_fails_when_the_file_is_left(monkeypatch):
    left = (0, "LEFT C:\\g\\o.ps1\nCHECKED")
    got, _ = _scrub_with([left, left])
    assert got == "C:\\g\\o.ps1"
    # both calls fail to confirm: the path comes back
    got, seen = _scrub_with([I.G.GuestError("a"), I.G.GuestError("b")])
    assert got == "C:\\g\\o.ps1" and _passes(seen) == 2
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
    _, seen = _scrub_with([(0, "LEFT C:\\g\\o.ps1\nCHECKED")] * 2)
    d = [x for x in seen if "foreach ($t in 1.." in x[0]][0]
    n = int(re.search(r"foreach \(\$t in 1\.\.(\d+)\)", d[0]).group(1))
    assert n >= 20 and d[1] >= n * 0.5 + 30


# --- own-holder stop before delete -------------------------------------
OUT, SCR = "C:\\g\\input7", "C:\\g\\input7.ps1"


class _HolderSim:
    """A guest double with processes. `procs` is {pid: (name, cmdline)};
    `locks` is {path: pid}: Remove-Item fails on a path while its holder pid
    is alive. Stop-Process ends the pids it is given, nothing else."""

    def __init__(self, procs, locks):
        self.procs, self.locks = dict(procs), dict(locks)
        self.present = {OUT, SCR}
        self.killed = []

    def guest_ps(self, s, timeout=0):
        if "schtasks /End" in s and "Remove-Item" not in s:
            return 0, "CHECKED\n"
        if "Win32_Process" in s:
            rows = "".join(f"PROC\t{p}\t{n}\t{c}\n"
                           for p, (n, c) in self.procs.items())
            return 0, rows + "CHECKED\n"
        if "Stop-Process" in s:
            ids = s.split("-Id ")[1].split(" ")[0].split(",")
            for i in map(int, ids):
                self.killed.append(i)
                self.procs.pop(i, None)
            return 0, "CHECKED\n"
        if "Remove-Item" in s:
            for path in list(self.present):
                if self.locks.get(path) not in self.procs:
                    self.present.discard(path)
            return 0, "".join(f"LEFT {p}\n" for p in sorted(self.present)) \
                + "CHECKED\n"
        raise AssertionError("unexpected guest call: " + s[:60])


def _holder_run(monkeypatch, sim, secret):
    monkeypatch.setattr(I.G, "guest_ps", sim.guest_ps)
    return I.scrub_guest(OUT, SCR, secret=secret)


def test_own_holders_matches_exact_file_of_powershell_only():
    procs = [
        (1, "powershell.exe", f"powershell -File {SCR}"),
        (2, "powershell.exe", "powershell -File C:\\g\\input77.ps1"),
        (3, "notepad.exe", f"notepad {SCR}"),
        (4, "powershell.exe", "powershell -File C:\\g\\other.ps1"),
        (5, "PWSH.EXE", f'pwsh -File "{SCR.upper()}"'),
    ]
    assert I.own_holders(procs, [OUT, SCR]) == [(1, "powershell.exe"),
                                                (5, "PWSH.EXE")]


def test_locked_by_our_powershell_is_stopped_then_deleted(monkeypatch, capsys):
    sim = _HolderSim({11: ("powershell.exe", f"powershell -File {SCR}"),
                      12: ("powershell.exe", "powershell -File C:\\u.ps1")},
                     {SCR: 11})
    assert _holder_run(monkeypatch, sim, secret=True) == ""
    assert sim.killed == [11] and 12 in sim.procs and not sim.present
    assert capsys.readouterr().err == ""


def test_locked_by_an_unrelated_process_is_not_killed(monkeypatch, capsys):
    sim = _HolderSim({21: ("powershell.exe", "powershell -File C:\\u.ps1"),
                      22: ("powershell.exe", "powershell -File C:\\g\\input77.ps1")},
                     {SCR: 21})
    got = _holder_run(monkeypatch, sim, secret=False)
    assert sim.killed == [] and set(sim.procs) == {21, 22}
    assert got == ""   # not secret: a warning, see the next test


def test_still_locked_non_secret_file_is_a_warning_with_the_pid(
        monkeypatch, capsys):
    # the holder's command line does not name the file, so it is not ours
    # to stop; the pid cannot be named either (nothing names the file)
    sim = _HolderSim({31: ("powershell.exe", "powershell -File C:\\u.ps1")},
                     {SCR: 31})
    assert _holder_run(monkeypatch, sim, secret=False) == ""
    err = capsys.readouterr().err
    assert "cleanup-warning" in err and SCR in err



class _Stubborn(_HolderSim):
    """Our powershell that Stop-Process cannot end (access denied)."""

    def guest_ps(self, s, timeout=0):
        if "Stop-Process" in s:
            return 0, "CHECKED\n"
        return super().guest_ps(s, timeout)


def test_warning_names_the_holder_pid_when_it_survives_the_stop(
        monkeypatch, capsys):
    sim = _Stubborn({41: ("powershell.exe", f"powershell -File {SCR}")},
                    {SCR: 41})
    assert _holder_run(monkeypatch, sim, secret=False) == ""
    assert "held-by=powershell.exe:41" in capsys.readouterr().err


def test_still_locked_secret_bearing_file_still_fails(monkeypatch, capsys):
    sim = _Stubborn({51: ("powershell.exe", f"powershell -File {SCR}")},
                    {SCR: 51})
    got = _holder_run(monkeypatch, sim, secret=True)
    assert got == SCR + " held-by=powershell.exe:51"
    assert "cleanup-warning" not in capsys.readouterr().err


def test_scratch_dir_left_is_a_warning_even_for_a_secret_run(
        monkeypatch, capsys):
    # the dir holds only the report; the secret is in the script, deleted
    sim = _Stubborn({61: ("powershell.exe", f"powershell -File {OUT}\\x.ps1")},
                    {OUT: 61})
    assert _holder_run(monkeypatch, sim, secret=True) == ""
    assert "cleanup-warning: " + OUT in capsys.readouterr().err


def test_session_report_non_secret_run_does_not_fail_on_a_locked_script(
        monkeypatch):
    sim = _Stubborn({71: ("powershell.exe", f"powershell -File {SCR}")},
                    {SCR: 71})
    monkeypatch.setattr(I.G, "guest_ps", sim.guest_ps)
    monkeypatch.setattr(I.G, "guest_read", lambda p: b"x\nEND")
    monkeypatch.setattr(I.G, "guest_write", lambda p, b: None)
    monkeypatch.setattr(I.time, "sleep", lambda s: None)
    orig = sim.guest_ps

    def ps(s, timeout=0):
        if "Win32_Process" not in s and "schtasks" not in s \
                and "Stop-Process" not in s and "Remove-Item" not in s:
            return 0, ""
        return orig(s, timeout)
    monkeypatch.setattr(I.G, "guest_ps", ps)
    assert I.session_report("start", OUT, SCR, blob=b"x", secret=False)
    with pytest.raises(I.G.GuestError, match="cleanup " + re.escape(SCR)):
        I.session_report("start", OUT, SCR, blob=b"x", secret=True)


# -- run_session1_text: a read-only script through the session-1 task --------
class _S1Guest(_FakeGuest):
    def __init__(self, report, **kw):
        super().__init__(report=report, **kw)
        self.scripts, self.blobs = [], []

    def guest_ps(self, script, timeout=0):
        self.scripts.append(script)
        return super().guest_ps(script, timeout)

    def guest_write(self, path, blob):
        self.blobs.append(blob)
        super().guest_write(path, blob)


def _s1(monkeypatch, fake, script="Write-Output 'UIA1'"):
    monkeypatch.setattr(I.G, "guest_ps", fake.guest_ps)
    monkeypatch.setattr(I.G, "guest_read", fake.guest_read)
    monkeypatch.setattr(I.G, "guest_write", fake.guest_write)
    monkeypatch.setattr(I.G, "guest_tmp", lambda: "C:\\g")
    monkeypatch.setattr(I.G, "guest_mkdirs", lambda *d: None)
    monkeypatch.setattr(I.time, "sleep", lambda s: None)
    return I.run_session1_text(script)


GOOD = ("lines=2\r\nUIA1\tlogin.username\tEdit\t1\t2\t3\t4\t0\tn\r\n"
        "UIAW\t1\r\nsession=1\r\nsent=0\r\nexpected=0\r\nEND\r\n").encode()


def test_session1_text_goes_through_the_scheduled_task_and_returns_lines(
        monkeypatch):
    fake = _S1Guest(GOOD)
    rc, text = _s1(monkeypatch, fake, "Write-Output 'MARKER-SCRIPT'")
    assert rc == 0 and "UIA1\tlogin.username" in text and "UIAW\t1" in text
    start = [s for s in fake.scripts if "/Create" in s and "/IT" in s]
    assert len(start) == 1 and "/Run" in start[0]
    assert I.task_name() in start[0]
    # the script travels as base64 inside the session-1 file, never run by
    # the agent directly
    assert not any("MARKER-SCRIPT" in s for s in fake.scripts)
    body = fake.blobs[0].decode("utf-8-sig")
    b64 = base64.b64encode("Write-Output 'MARKER-SCRIPT'".encode("utf-16-le")
                           ).decode()
    assert b64 in body and "[ScriptBlock]::Create" in body
    assert fake.removals == 1 and not fake.present   # scrub ran


@pytest.mark.parametrize("report,match", [
    (b"session=1\r\nEXCEPTION: boom\r\nEND\r\n", "raised"),
    (b"session=0\r\nEND\r\n", "outside the user session"),
    (b"session=1\r\nREP-DROPPED n=2\r\nEND\r\n", "REP-DROPPED"),
    (b"session=1\r\nUIA1\tx\tEND\r\n", "did not finish")])
def test_session1_text_failures_raise_and_still_clean_up(monkeypatch, report,
                                                         match):
    fake = _S1Guest(report)
    with pytest.raises(I.G.GuestError, match=match):
        _s1(monkeypatch, fake)
    assert fake.removals == 1 and not fake.present


def test_session1_calls_of_one_process_never_reuse_a_guest_file(monkeypatch):
    # the scenario makes many session-1 calls from one host pid; a file name
    # shared between calls fails the next write while anything in the guest
    # still holds the previous one
    paths = []
    fake = _S1Guest(GOOD)
    real_write = fake.guest_write

    def write(path, blob):
        paths.append(path)
        real_write(path, blob)
    fake.guest_write = write
    _s1(monkeypatch, fake)
    _s1(monkeypatch, fake)
    assert len(paths) == 2 and paths[0] != paths[1]
    assert all(p.startswith("C:\\g\\input") and p.endswith(".ps1")
               for p in paths)


def test_session1_text_start_failure_cleans_up(monkeypatch):
    fake = _S1Guest(None, start_rc=1)
    with pytest.raises(I.G.GuestError, match="could not start"):
        _s1(monkeypatch, fake)
    assert fake.removals == 1 and not fake.present


def test_a_node_named_end_does_not_fake_completion(monkeypatch):
    fake = _S1Guest(b"session=1\r\nUIA1\ta\tEdit\t0\t0\t1\t1\t0\tEND")
    with pytest.raises(I.G.GuestError):
        _s1(monkeypatch, fake)


def test_exception_without_equals_is_surfaced():
    kv = I.parse("EXCEPTION: Cannot add type. Compilation errors occurred.\r\nEND\r\n")
    ok, text = I.judge("type", kv, 3)
    assert not ok
    assert "session-1 script raised" in text and "Cannot add type" in text


def test_exception_with_equals_still_surfaced():
    ok, text = I.judge("type", I.parse("EXCEPTION: x=1\r\nEND\r\n"), 3)
    assert not ok and "session-1 script raised" in text and "x=1" in text


def test_no_session_no_exception_lists_keys_not_values():
    secret = "hunter2-secret"
    ok, text = I.judge("type", I.parse(f"length={secret}\r\nEND\r\n"), 3)
    assert not ok and "not the user session" in text
    assert "length" in text and "END" in text and secret not in text


def test_addtype_failure_message_reaches_failure_text():
    report = ("ADDTYPE: Cannot add type. temp file locked\r\n"
              "ADDTYPE: Cannot add type. temp file locked again\r\n"
              "session=1\r\nEXCEPTION: Unable to find type [Inp].\r\nEND\r\n")
    ok, text = I.judge("click", I.parse(report), 0)
    assert not ok
    assert "Unable to find type [Inp]" in text
    assert "temp file locked again" in text
    # same for the read-only text run
    with pytest.raises(I.G.GuestError, match="temp file locked"):
        I.check_text_report(report)


def test_addtype_line_alone_is_not_a_failure():
    kv = I.parse("ADDTYPE: first try failed\r\nsession=1\r\nsent=2\r\n"
                 "expected=2\r\nEND\r\n")
    ok, _ = I.judge("click", kv, 0)
    assert ok


def _run_pwsh_report(script, tmp_path):
    import shutil
    pwsh = shutil.which("pwsh")
    if not pwsh:
        pytest.skip("pwsh not on this host")
    out = tmp_path / "out"
    out.mkdir()
    ps = tmp_path / "s.ps1"
    import guest_csharp
    # the dll cache of the guest is on E:; here it is a folder of the test
    script = script.replace(guest_csharp.CACHE_DIR, str(tmp_path / "cache"))
    ps.write_text(script.replace("@OUT@", I.G.ps_quote(str(out))),
                  encoding="utf-8-sig")
    subprocess.run([pwsh, "-NoProfile", "-NonInteractive", "-File", str(ps)],
                   capture_output=True, timeout=120)
    return (out / "report.txt").read_text(encoding="utf-8-sig")


def test_broken_csharp_is_reported_by_addtype_not_lost(tmp_path):
    # real PowerShell: the C# source cannot compile, so the helper fails; the
    # report must carry ADDTYPE (once: no retry, no inline fallback) with the
    # BCCS reason, not only a bare type-not-found
    s = I.build_script("click", x=1, y=2).replace("public class Inp",
                                                  "public clas Inp")
    rep = _run_pwsh_report(s, tmp_path)
    assert rep.count("ADDTYPE: ") == 1 and "ADDTYPE: BCCS Inp:" in rep, rep
    assert "EXCEPTION" in rep and rep.rstrip().endswith("END")
    ok, text = I.judge("click", I.parse(rep), 0)
    assert not ok and "Add-Type failed" in text


def test_good_csharp_compiles_without_addtype_line(tmp_path):
    # the same script with the real source: Add-Type succeeds, no ADDTYPE
    # line (the later user32 call fails on a non-Windows host: not the point)
    rep = _run_pwsh_report(I.build_script("click", x=1, y=2), tmp_path)
    assert "ADDTYPE" not in rep, rep


# The scheduled task's program and arguments, split as Windows splits /TR.
def _task_argv(start):
    m = re.search(r"^\$cmd = '([^']*)'$", start, re.MULTILINE)
    assert m, "no task command"
    return m.group(1).split()


def test_task_runs_under_a_headless_console_host():
    # a console window of the task's own became the foreground and took the
    # keys meant for the app; the headless host creates no window at all
    import guest_launch as L
    for start in (I.START, L.START):
        argv = _task_argv(start)
        assert argv[:3] == ["conhost.exe", "--headless", "powershell"]
        assert argv[-2:] == ["-File", "@SCRIPT@"]
        assert "-WindowStyle" not in argv


# --- round-trip overhead: scrub fast path, report polling ------------------
def test_scrub_once_happy_path_is_one_guest_call(monkeypatch):
    calls = []

    def ps(s, timeout=0):
        calls.append(s)
        return 0, "CHECKED\n"
    monkeypatch.setattr(I.G, "guest_ps", ps)
    monkeypatch.setattr(I, "_list_procs", lambda: pytest.fail("listed procs"))
    assert I._scrub_once(OUT, SCR) == ([], [])
    assert len(calls) == 1
    assert "schtasks /End" in calls[0] and "schtasks /Delete" in calls[0]
    assert "Remove-Item" in calls[0] and "1..40" not in calls[0]
    assert "Stop-Process" not in calls[0]


def test_scrub_once_left_runs_the_slow_path_for_own_holders_only(monkeypatch):
    calls = []
    procs = [(11, "powershell.exe", f"powershell -File {SCR}"),
             (12, "powershell.exe", "powershell -File C:\\u.ps1")]
    listed = []
    n = {"loop": 0}

    def ps(s, timeout=0):
        calls.append(s)
        if "schtasks /End" in s:
            return 0, f"LEFT {SCR}\nCHECKED\n"
        if "1..40" in s:
            n["loop"] += 1
            return 0, "CHECKED\n"
        return 0, "CHECKED\n"
    monkeypatch.setattr(I.G, "guest_ps", ps)
    monkeypatch.setattr(I, "_list_procs", lambda: listed.append(1) or procs)
    assert I._scrub_once(OUT, SCR) == ([], [])
    assert listed == [1] and n["loop"] == 1
    stops = [c for c in calls if "Stop-Process" in c]
    assert len(stops) == 1 and "-Id 11 " in stops[0] and "12" not in stops[0]


def test_scrub_once_first_call_without_checked_raises(monkeypatch):
    monkeypatch.setattr(I.G, "guest_ps", lambda s, timeout=0: (0, "oops"))
    monkeypatch.setattr(I, "_list_procs", lambda: pytest.fail("listed procs"))
    with pytest.raises(I.G.GuestError, match="task end not confirmed"):
        I._scrub_once(OUT, SCR)


def test_scrub_once_loop_without_checked_raises_cleanup_not_confirmed(
        monkeypatch):
    def ps(s, timeout=0):
        if "schtasks /End" in s:
            return 0, f"LEFT {SCR}\nCHECKED\n"
        if "1..40" in s:
            return 0, ""
        return 0, "CHECKED\n"
    monkeypatch.setattr(I.G, "guest_ps", ps)
    monkeypatch.setattr(I, "_list_procs", lambda: [])
    with pytest.raises(I.G.GuestError, match="cleanup not confirmed"):
        I._scrub_once(OUT, SCR)


def test_session_report_first_read_after_150_ms(monkeypatch):
    sleeps = []
    fake = _FakeGuest(report=b"session=1\nEND\n")
    monkeypatch.setattr(I.G, "guest_ps", fake.guest_ps)
    monkeypatch.setattr(I.G, "guest_read", fake.guest_read)
    monkeypatch.setattr(I.G, "guest_write", fake.guest_write)
    monkeypatch.setattr(I.time, "sleep", sleeps.append)
    assert "END" in I.session_report("start", OUT, SCR, blob=b"x")
    assert sleeps == [0.15]   # was 0.5: the first look comes early


def test_session_report_polls_back_off_to_one_second(monkeypatch):
    sleeps, reads = [], []
    fake = _FakeGuest()

    def read(p):
        reads.append(1)
        if len(reads) < 3:
            raise I.G.GuestError("no report")
        return b"END\n"
    monkeypatch.setattr(I.G, "guest_ps", fake.guest_ps)
    monkeypatch.setattr(I.G, "guest_read", read)
    monkeypatch.setattr(I.G, "guest_write", fake.guest_write)
    monkeypatch.setattr(I.time, "sleep", sleeps.append)
    I.session_report("start", OUT, SCR, blob=b"x")
    assert sleeps == [0.15, 0.15, 0.2]   # was [0.5, 1, 1]
    assert [I._poll_sleep(n) for n in (0, 7, 8, 50)] == [0.15, 0.75, 1.0, 1.0]


def test_normal_click_op_round_trips(monkeypatch):
    """Cleanup of a finished run costs one guest_ps (was three)."""
    fake = _S1Guest(GOOD)
    _s1(monkeypatch, fake)
    cleanup = [s for s in fake.scripts if "schtasks /End" in s
               or "Win32_Process" in s or "Remove-Item" in s]
    assert len(cleanup) == 1


class _Clock:
    def __init__(self):
        self.t = 100.0

    def __call__(self):
        return self.t


def _phases_drive(monkeypatch, capsys, fake, blob, costs):
    clock = _Clock()
    monkeypatch.setattr(I.time, "monotonic", clock)

    def timed(name, fn):
        def run(*a, **k):
            clock.t += costs[name]
            return fn(*a, **k)
        return run
    fake.guest_ps = timed("start", fake.guest_ps)
    fake.guest_read = timed("read", fake.guest_read)
    fake.guest_write = timed("write", fake.guest_write)
    monkeypatch.setattr(I, "scrub_guest", timed("scrub", lambda *a, **k: ""))
    try:
        _drive(monkeypatch, fake, blob=blob)
    finally:
        err = capsys.readouterr().err
    return err


def test_session_report_phase_line_has_ms_per_phase_and_polls(monkeypatch, capsys):
    reads = iter([I.G.GuestError("no"), I.G.GuestError("no"), b"END\n"])

    def read(path):
        v = next(reads)
        if isinstance(v, Exception):
            raise v
        return v
    fake = _FakeGuest()
    fake.guest_read = read
    err = _phases_drive(monkeypatch, capsys, fake, b"x",
                        {"write": 0.5, "start": 0.25, "read": 0.125, "scrub": 0.75})
    assert "phases: write=500 start=250 wait=375 polls=3 scrub=750" in err.splitlines()


def test_session_report_phase_line_without_blob_has_write_zero(monkeypatch, capsys):
    fake = _FakeGuest(report=b"END\n")
    err = _phases_drive(monkeypatch, capsys, fake, None,
                        {"write": 5, "start": 0.5, "read": 0.25, "scrub": 1})
    assert "phases: write=0 start=500 wait=250 polls=1 scrub=1000" in err.splitlines()


def test_session_report_phase_line_survives_a_failed_start(monkeypatch, capsys):
    fake = _FakeGuest()

    def boom(script, timeout=0):
        raise I.G.GuestError("start boom")
    fake.guest_ps = boom
    clock = _Clock()
    monkeypatch.setattr(I.time, "monotonic", clock)
    monkeypatch.setattr(I, "scrub_guest", lambda *a, **k: "")
    with pytest.raises(I.G.GuestError, match="start boom"):
        _drive(monkeypatch, fake, blob=b"x")
    err = capsys.readouterr().err
    assert "phases: write=0 start=0 wait=- polls=0 scrub=0" in err.splitlines()


def _key_scans(tmp_path, calls):
    # real PowerShell compiles the real C#; user32 is replaced through the ScanOf seam (scan = vk + 1000), then
    # the one injector Key(vk, scan, flags) is called by reflection and its wScan read back
    s = I.build_script("key", keys=[(0x11, False), (0x41, False)])
    probe = ("  [Inp]::ScanOf = [Func[uint32,uint32]]{ param($v) [uint32]($v + 1000) }\n"
             "  $m = [Inp].GetMethod('Key', [Reflection.BindingFlags]'NonPublic,Static')\n")
    for vk, scan, flags in calls:
        probe += (f"  $k = $m.Invoke($null, @([uint16]{vk}, [uint16]{scan}, [uint32]{flags}))\n"
                  "  Rep ('SCAN=' + $k.u.ki.wScan)\n")
    s = s.replace("  $sent = [Inp]::Press($vks, $ext)", probe)
    s = s.replace("[void][Inp]::SetProcessDPIAware()", "")   # user32 is not on this host
    rep = _run_pwsh_report(s, tmp_path)
    assert "ADDTYPE" not in rep and "EXCEPTION" not in rep, rep
    return [int(ln[5:]) for ln in rep.splitlines() if ln.startswith("SCAN=")]


def test_virtual_key_carries_the_scan_code_of_its_vk(tmp_path):
    # Ctrl and A by virtual key, extended Delete, a key-up: scan comes from the vk code, never 0
    assert _key_scans(tmp_path, [(0x11, 0, 0), (0x41, 0, 0), (0x2E, 0, 1), (0x41, 0, 2)]) == [1017, 1065, 1046, 1065]


def test_unicode_character_keys_keep_their_own_scan(tmp_path):
    # KEYEVENTF_UNICODE (0x04): the character is in wScan, vk is 0; no scan lookup
    assert _key_scans(tmp_path, [(0, 0x44F, 4), (0, 0x44F, 6)]) == [0x44F, 0x44F]
