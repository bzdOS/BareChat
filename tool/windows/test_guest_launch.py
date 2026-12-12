# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_TEST_GUEST_LAUNCH_MODULE
# MODULE: test_guest_launch.py
# purpose: guest_launch.py FAIL on an unfinished session-1 script carries the
#   task's LastTaskResult, state and whether script and report existed.
# intent: A stub of the guest layer where the session-1 report never appears.
# input: none (pytest)
# output: pass/fail
# sideEffects: none
# usedBy: [pytest]
# END_TEST_GUEST_LAUNCH_MODULE
import os
import sys

import pytest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import guest_agent as G  # noqa: E402
import guest_launch as L  # noqa: E402

DIAG_OUT = ("state=Ready\nlast_task_result=267011 (0x41303)\n"
            "script_exists=True\nreport_exists=False\n")


def _run(monkeypatch, capsys, diag_raises=False):
    clock = [1000.0]
    monkeypatch.setattr(L.time, "time", lambda: clock[0])
    monkeypatch.setattr(L.time, "sleep", lambda s: clock.__setitem__(0, clock[0] + s))

    def guest_ps(script, timeout=1800):
        if "last_task_result=" in script:
            if diag_raises:
                raise G.GuestError("agent gone")
            return 0, DIAG_OUT
        return 0, "SUCCESS\n"

    def guest_read(path):
        raise G.GuestError("no such file")

    monkeypatch.setattr(G, "guest_ps", guest_ps)
    monkeypatch.setattr(G, "guest_read", guest_read)
    monkeypatch.setattr(G, "guest_write", lambda p, b: None)
    monkeypatch.setattr(G, "guest_mkdirs", lambda p: None)
    monkeypatch.setattr(G, "guest_tmp", lambda: "C:\\t")
    monkeypatch.setattr(sys, "argv", ["guest_launch.py", "--exe",
                        "C:\\a\\x.exe", "--frame", "/dev/null",
                        "--run-as", "D\\u"])
    with pytest.raises(SystemExit) as e:
        L.main()
    assert e.value.code == 1
    return capsys.readouterr().out


def test_unfinished_fail_carries_task_facts(monkeypatch, capsys):
    out = _run(monkeypatch, capsys)
    assert "did not finish" in out
    assert "last_task_result=267011 (0x41303)" in out
    assert "state=Ready" in out
    assert "script_exists=True" in out and "report_exists=False" in out


def test_diagnosis_failure_does_not_hide_fail(monkeypatch, capsys):
    out = _run(monkeypatch, capsys, diag_raises=True)
    assert "did not finish" in out and "diagnosis unavailable" in out


def _stage(monkeypatch, capsys, start_rc, start_text):
    seen = []

    def guest_ps(script, timeout=1800):
        seen.append(script)
        if "/Create" in script:
            return start_rc, start_text
        return 0, ""

    monkeypatch.setattr(G, "guest_ps", guest_ps)
    monkeypatch.setattr(G, "guest_write", lambda p, b: None)
    monkeypatch.setattr(G, "guest_mkdirs", lambda p: None)
    monkeypatch.setattr(G, "guest_tmp", lambda: "C:\\t")
    monkeypatch.setattr(L.time, "sleep", lambda s: None)
    monkeypatch.setattr(sys, "argv", ["guest_launch.py", "--exe",
                        "C:\\a\\x.exe", "--frame", "/dev/null",
                        "--run-as", "D\\u"])
    with pytest.raises(SystemExit) as e:
        L.main()
    return e.value.code, capsys.readouterr().out, seen


def test_never_ran_task_fails_at_once(monkeypatch, capsys):
    code, out, seen = _stage(monkeypatch, capsys, 6, "SUCCESS\nTaskName: x\n")
    assert code == 1
    assert "never ran" in out and "TaskName: x" in out
    assert "did not finish" not in out   # no waiting for the report


def test_start_script_checks_last_run_time_after_run(monkeypatch, capsys):
    _, _, seen = _stage(monkeypatch, capsys, 6, "x")
    start = [s for s in seen if "/Create" in s][0]
    assert start.index("/Run") < start.index("LastRunTime")
    assert "exit 6" in start


# Real Russian `schtasks /Query /V /FO LIST` tail as the guest console (cp866) emits it.
RU_QUERY = ("Имя задачи: \\bc-guest-launch\nСостояние: Готово\n"
            "Остановить, если выполняется: Отключено\n")


def test_decode_guest_bytes_cp866_utf8_and_garbage():
    assert L.decode_guest_bytes(RU_QUERY.encode("cp866")) == RU_QUERY
    assert L.decode_guest_bytes(RU_QUERY.encode("utf-8")) == RU_QUERY
    assert isinstance(L.decode_guest_bytes(b"\xff\xfe\x00\x81"), str)


def _never_ran_text(raw):
    import base64
    return ("SUCCESS\nguest_diag last_result=0x41303 last_run=1999-11-30T00:00:00 "
            "logon=Interactive run_as=D\\u state=Ready explorer=none\n"
            "guest_query_b64=" + base64.b64encode(raw).decode() + "\n")


def test_never_ran_fail_is_compact_ascii_and_full_text_is_printed(monkeypatch, capsys):
    code, out, _ = _stage(monkeypatch, capsys, 6,
                          _never_ran_text(RU_QUERY.encode("cp866")))
    lines = out.strip().splitlines()
    assert code == 1
    assert lines[-1].startswith("FAIL guest_launch: session-1 task never ran")
    last = lines[-1]
    assert last.isascii()
    for k in ("state=Ready", "last_result=0x41303", "last_run=1999",
              "logon=Interactive", "run_as=D\\u", "explorer=none"):
        assert k in last
    assert "diagnosis: Состояние: Готово" in out      # decoded, not mojibake
    assert "Остановить, если выполняется: Отключено" in out
    assert "\ufffd" not in out


def test_start_script_emits_compact_facts_and_utf8_query():
    start = L.START
    assert "guest_diag" in start and "guest_query_b64=" in start
    assert "explorer" in start and "Principal.LogonType" in start


def _never_ran_start():
    return L.START[L.START.index("if (-not $ran)"):]


def test_diagnosis_probes_are_individually_bounded():
    br = _never_ran_start()
    assert "Wait-Job $j -Timeout $sec" in br and "'timeout'" in br
    assert "Invoke-CimMethod" not in br and "Get-CimInstance" not in br
    import re
    bounds = re.findall(r"\} (\d+)\n", br)
    assert len(bounds) == 3 and sum(int(b) for b in bounds) < 60
    assert L.LAUNCH_TIMEOUT == 120 and sum(int(b) for b in bounds) < L.LAUNCH_TIMEOUT


def test_guest_diag_is_emitted_before_the_slow_probes():
    br = _never_ran_start()
    first = br.index("Write-Output ($line + ' explorer=pending')")
    assert first < br.index("Get-Process -Name explorer")
    assert first < br.index("schtasks /Query")


def test_start_exec_timeout_fails_distinctly_with_partial(monkeypatch, capsys):
    class Err(G.GuestError):
        pass

    def guest_ps(script, timeout=1800):
        if "/Create" in script:
            e = Err("guest process 7 did not finish in 120s")
            e.partial = "guest_diag state=Ready last_result=0x41303 explorer=pending\n"
            raise e
        return 0, ""
    monkeypatch.setattr(G, "guest_ps", guest_ps)
    monkeypatch.setattr(G, "guest_write", lambda p, b: None)
    monkeypatch.setattr(G, "guest_mkdirs", lambda p: None)
    monkeypatch.setattr(G, "guest_tmp", lambda: "C:\\t")
    monkeypatch.setattr(sys, "argv", ["guest_launch.py", "--exe",
                        "C:\\a\\x.exe", "--frame", "/dev/null", "--run-as", "D\\u"])
    with pytest.raises(SystemExit):
        L.main()
    out = capsys.readouterr().out
    assert "diagnosis timed out" in out and "state=Ready" in out
    assert "explorer=pending" in out


def _captured_start(monkeypatch, capsys, rc):
    import guest_launch as L
    seen = []

    def guest_ps(script, timeout=1800):
        seen.append(script)
        if "Invoke-Sch /Create" in script and rc == 7:
            return 7, "NO_SESSION1_USER\n"
        return 0, ""
    monkeypatch.setattr(G, "guest_ps", guest_ps)
    monkeypatch.setattr(G, "guest_write", lambda p, b: None)
    monkeypatch.setattr(G, "guest_mkdirs", lambda p: None)
    monkeypatch.setattr(G, "guest_tmp", lambda: "C:\\t")
    # a configured bare name must not reach the script
    monkeypatch.setattr(sys, "argv", ["guest_launch.py", "--exe",
                        "C:\\a\\x.exe", "--frame", "/dev/null",
                        "--run-as", "fakebare"])
    with pytest.raises(SystemExit):
        L.main()
    start = [x for x in seen if "Invoke-Sch /Create" in x]
    return (start or seen)[0], capsys.readouterr().out


def test_ru_comes_from_session1_explorer_owner(monkeypatch, capsys):
    s, _ = _captured_start(monkeypatch, capsys, 7)
    assert "-Name explorer -IncludeUserName" in s
    assert "$_.SessionId -gt 0" in s and "SessionId -eq 1" not in s
    assert "/RU $ru /IT" in s and "$ru = Get-SessionUser" in s
    assert "fakebare" not in s and "@RUNAS@" not in s


def test_no_session1_user_fails_distinctly(monkeypatch, capsys):
    s, out = _captured_start(monkeypatch, capsys, 7)
    assert "if (-not $ru)" in s and "exit 7" in s
    # the guard comes before the task is registered
    assert s.index("exit 7") < s.index("Invoke-Sch /Create")
    assert "no interactive user (no explorer.exe in any user session)" in out


def test_retry_loop_never_disposes_bitmap_that_is_saved():
    s = L.LAUNCH
    loop = s[s.index("foreach ($try in 1..4)"):s.index("$bmp.Save(")]
    disposes = [l.strip() for l in loop.splitlines() if "$bmp.Dispose()" in l]
    assert disposes, "retry loop no longer disposes the bitmap"
    # every Dispose in the loop is guarded: the last try keeps its bitmap
    assert all(d.startswith("if ($try -lt 4)") for d in disposes), disposes


def test_launch_script_has_each_bounded_evidence_probe_and_scrub():
    import re
    s = L.LAUNCH
    assert "barechat-launch.log" in s and "Select-Object -Last $n" in s and "80" in s
    assert "-RedirectStandardOutput" in s and "-RedirectStandardError" in s
    assert "$q.Modules" in s and "d3d|dxgi|libEGL|libGLESv2|opengl|vulkan" in s
    assert "Win32_VideoController" in s and "DriverVersion" in s
    assert "Wait-Job $j -Timeout $sec" in s
    # every probe call carries its time bound
    bounds = re.findall(r"\} (\d+) @\(", s)
    assert sorted(int(b) for b in bounds) == [8, 8, 10, 15]
    assert sum(int(b) for b in bounds) <= L.EVIDENCE_BUDGET
    # the scrub drops account names and tokens
    assert "bc_[a-z]+_[a-z0-9]" in s
    for w in ("access_token", "password", "Bearer"):
        assert w in s
    # evidence is taken both when the app died and when it is alive
    assert s.count("Collect-Evidence $p") == 2


def test_evidence_lines_reach_output_and_secrets_are_scrubbed(monkeypatch, capsys):
    import hashlib
    report = ("pid=1\nalive=1\nsession=1\nhwnd=100\nframe_size=10x10\n"
              "frame_black=1\nframe_sha256=" + hashlib.sha256(b"png").hexdigest() + "\n"
              "evidence: module d3d11.dll\n"
              "evidence: video_adapter Name=Basic DriverVersion=1.0\n"
              "evidence: user bc_alice_x1 joined\n"
              "evidence: Authorization: Bearer abc\n"
              "evidence: password=1\nEND\n")

    def guest_read(path):
        return b"png" if path.endswith("frame.png") else report.encode()

    monkeypatch.setattr(L.time, "sleep", lambda s: None)
    monkeypatch.setattr(G, "guest_ps", lambda script, timeout=1800: (0, ""))
    monkeypatch.setattr(G, "guest_read", guest_read)
    monkeypatch.setattr(G, "guest_write", lambda p, b: None)
    monkeypatch.setattr(G, "guest_mkdirs", lambda p: None)
    monkeypatch.setattr(G, "guest_tmp", lambda: "C:\\t")
    monkeypatch.setattr(sys, "argv", ["guest_launch.py", "--exe",
                        "C:\\a\\x.exe", "--frame", "/dev/null", "--run-as", "D\\u"])
    with pytest.raises(SystemExit):
        L.main()
    out = capsys.readouterr().out
    assert "evidence: module d3d11.dll" in out
    assert "evidence: video_adapter Name=Basic" in out
    for bad in ("bc_alice_x1", "Bearer", "password"):
        assert bad not in out


def test_all_black_frame_is_reported_not_an_exception(monkeypatch, capsys):
    report = ("pid=1\nalive=1\nsession=1\nhwnd=100\nframe_size=10x10\n"
              "frame_black=1\nframe_sha256=" + __import__("hashlib").sha256(b"png").hexdigest()
              + "\nEND\n")

    def guest_read(path):
        return b"png" if path.endswith("frame.png") else report.encode()

    monkeypatch.setattr(L.time, "sleep", lambda s: None)
    monkeypatch.setattr(G, "guest_ps", lambda script, timeout=1800: (0, ""))
    monkeypatch.setattr(G, "guest_read", guest_read)
    monkeypatch.setattr(G, "guest_write", lambda p, b: None)
    monkeypatch.setattr(G, "guest_mkdirs", lambda p: None)
    monkeypatch.setattr(G, "guest_tmp", lambda: "C:\\t")
    monkeypatch.setattr(sys, "argv", ["guest_launch.py", "--exe",
                        "C:\\a\\x.exe", "--frame", "/dev/null",
                        "--run-as", "D\\u"])
    with pytest.raises(SystemExit):
        L.main()
    out = capsys.readouterr().out
    assert "ALL BLACK" in out and "frame_black=1" in out
    assert "raised" not in out and "EXCEPTION" not in out


def _capture_verdict(monkeypatch, capsys, black, locked, lockapp=None):
    sha = __import__("hashlib").sha256(b"png").hexdigest()
    report = ("pid=1\nalive=1\nsession=1\nhwnd=100\nframe_size=10x10\n"
              f"frame_black={black}\n"
              + ("" if locked is None else f"locked={locked}\n")
              + ("" if lockapp is None else f"lockapp={lockapp}\n")
              + "frame_sha256=" + sha + "\nEND\n")
    monkeypatch.setattr(L.time, "sleep", lambda s: None)
    monkeypatch.setattr(G, "guest_ps", lambda script, timeout=1800: (0, ""))
    monkeypatch.setattr(G, "guest_read",
                        lambda p: b"png" if p.endswith("frame.png") else report.encode())
    monkeypatch.setattr(G, "guest_write", lambda p, b: None)
    monkeypatch.setattr(G, "guest_mkdirs", lambda p: None)
    monkeypatch.setattr(G, "guest_tmp", lambda: "C:\\t")
    monkeypatch.setattr(sys, "argv", ["guest_launch.py", "--exe",
                        "C:\\a\\x.exe", "--frame", "/dev/null",
                        "--run-as", "D\\u"])
    with pytest.raises(SystemExit) as e:
        L.main()
    return e.value.code, capsys.readouterr().out


def test_black_frame_with_locked_session_is_environment_not_app_fail(monkeypatch, capsys):
    code, out = _capture_verdict(monkeypatch, capsys, 1, 1)
    assert code == 1
    assert ("ENVIRONMENT: guest session locked at capture (LogonUI in "
            "session 1); the app was not judged") in out
    assert "ALL BLACK" not in out.splitlines()[-1]


def test_black_frame_with_lockapp_lock_screen_is_environment(monkeypatch, capsys):
    # the clock lock screen is LockApp.exe, with no LogonUI process at all
    code, out = _capture_verdict(monkeypatch, capsys, 1, 0, lockapp=1)
    assert code == 1 and "ENVIRONMENT: guest session locked at capture" in out


def test_black_frame_with_open_session_stays_app_fail(monkeypatch, capsys):
    code, out = _capture_verdict(monkeypatch, capsys, 1, 0)
    assert code == 1
    assert "ENVIRONMENT" not in out and "ALL BLACK" in out.splitlines()[-1]


def test_black_frame_without_lock_field_stays_app_fail(monkeypatch, capsys):
    code, out = _capture_verdict(monkeypatch, capsys, 1, None)
    assert code == 1 and "ENVIRONMENT" not in out and "ALL BLACK" in out


def test_lit_frame_with_locked_session_is_still_ok(monkeypatch, capsys):
    code, out = _capture_verdict(monkeypatch, capsys, 0, 1)
    assert code == 0 and "ENVIRONMENT" not in out


def test_launch_script_reports_lock_state_after_capture():
    s = L.LAUNCH
    assert "Rep ('locked=' + @(Get-Process LogonUI" in s
    assert "SessionId -eq $mySess" in s and "SessionId -eq 1" not in s
    assert "Rep ('lockapp=' + @(Get-Process LockApp" in s
    assert s.index("frame_error=timeout") < s.index("Rep ('locked='")


def _launch_without_session_line(monkeypatch, capsys, answers):
    sha = __import__("hashlib").sha256(b"png").hexdigest()
    report = ("pid=12072\nalive=1\nhwnd=100\nframe_size=10x10\n"
              "frame_black=0\nframe_sha256=" + sha + "\nEND\n")
    calls = []

    def guest_ps(script, timeout=1800):
        if "SessionId" in script and "Get-Process -Id 12072" in script:
            calls.append(script)
            return answers[min(len(calls) - 1, len(answers) - 1)]
        return 0, ""

    monkeypatch.setattr(L.time, "sleep", lambda s: None)
    monkeypatch.setattr(G, "guest_ps", guest_ps)
    monkeypatch.setattr(G, "guest_read",
                        lambda p: b"png" if p.endswith("frame.png") else report.encode())
    monkeypatch.setattr(G, "guest_write", lambda p, b: None)
    monkeypatch.setattr(G, "guest_mkdirs", lambda p: None)
    monkeypatch.setattr(G, "guest_tmp", lambda: "C:\\t")
    monkeypatch.setattr(sys, "argv", ["guest_launch.py", "--exe",
                        "C:\\a\\x.exe", "--frame", "/dev/null",
                        "--run-as", "D\\u"])
    with pytest.raises(SystemExit) as e:
        L.main()
    return e.value.code, capsys.readouterr().out, calls


def test_missing_session_line_is_read_from_guest(monkeypatch, capsys):
    code, out, calls = _launch_without_session_line(
        monkeypatch, capsys, [(1, ""), (0, "1\r\n")])
    assert code == 0 and len(calls) == 2
    assert "session None" not in out and "could not be read" not in out


def test_unreadable_session_fails_distinctly(monkeypatch, capsys):
    code, out, calls = _launch_without_session_line(
        monkeypatch, capsys, [(0, "")])
    assert code != 0 and "session of pid 12072 could not be read" in out
    assert "not the user session" not in out


def test_session_read_as_other_than_1_fails(monkeypatch, capsys):
    code, out, _ = _launch_without_session_line(monkeypatch, capsys, [(0, "0")])
    assert code != 0 and "runs in session 0, not the user session" in out


def test_launch_template_has_rust_log_slot_before_start_process():
    assert L.LAUNCH.index("@RUSTLOG@") < L.LAUNCH.index("Start-Process")


def test_default_rust_log_line_present():
    built = L.LAUNCH.replace("@RUSTLOG@", L.rust_log_lines(L.RUST_LOG_FILTER))
    assert "$env:RUST_LOG = 'matrix_sdk=info,barechat_core=info'" in built
    assert "rust_log=" in built


def test_empty_rust_log_inserts_nothing():
    assert L.rust_log_lines("") == ""
    built = L.LAUNCH.replace("@RUSTLOG@", L.rust_log_lines(""))
    assert "RUST_LOG" not in built


def test_rust_log_quote_cannot_break_out():
    line = L.rust_log_lines("a\'; Remove-Item x; \'")
    assert "$env:RUST_LOG = \'a\'\'; Remove-Item x; \'\'\'" in line


def _verdict_run(monkeypatch, capsys, report):
    """Run main() with a guest whose session-1 report is `report`; returns (script written to the guest, output)."""
    written = []
    monkeypatch.setattr(G, "guest_ps", lambda script, timeout=1800: (0, ""))
    monkeypatch.setattr(G, "guest_write", lambda p, b: written.append(b.decode("utf-8-sig")))
    monkeypatch.setattr(G, "guest_mkdirs", lambda p: None)
    monkeypatch.setattr(G, "guest_tmp", lambda: "C:\\t")
    monkeypatch.setattr(G, "guest_read", lambda p: report.encode())
    monkeypatch.setattr(G, "in_user_session", lambda *a: True)
    monkeypatch.setattr(L.time, "sleep", lambda s: None)
    monkeypatch.setattr(sys, "argv", ["guest_launch.py", "--exe", "C:\\a\\x.exe", "--frame", "/dev/null",
                                      "--wait", "15", "--run-as", "D\\u"])
    with pytest.raises(SystemExit):
        L.main()
    return written, capsys.readouterr().out


def test_launch_script_polls_up_to_the_wait_ceiling_not_a_fixed_sleep(monkeypatch, capsys):
    written, _ = _verdict_run(monkeypatch, capsys, "pid=1\nalive=0\nexitcode=1\nEND\n")
    script = written[0]
    assert "$wait = 15" in script and "Start-Sleep -Seconds $wait" not in script
    assert f"Wait-Window $p $wait {L.WINDOW_SETTLE}" in script and "waited=" in script


def test_verdict_reports_the_real_wait_not_the_ceiling(monkeypatch, capsys):
    _, out = _verdict_run(monkeypatch, capsys, "pid=1\nwaited=2.5\nalive=0\nexitcode=1\nEND\n")
    assert "was not alive after 2.5s" in out and "after 15s" not in out


def test_verdict_falls_back_to_the_ceiling_without_a_waited_line(monkeypatch, capsys):
    _, out = _verdict_run(monkeypatch, capsys, "pid=1\nalive=0\nexitcode=1\nEND\n")
    assert "was not alive after 15s" in out


def _wait_window(wait, settle, window_at=None, exit_at=None):
    """Run the guest's Wait-Window in pwsh against a fake process whose Refresh() counts calls: the main window
    shows from refresh `window_at`, the process has exited from refresh `exit_at`. -> (seconds, exited)."""
    import shutil
    import subprocess
    exe = shutil.which("pwsh")
    if not exe:
        pytest.skip("no pwsh")
    big = 10 ** 6
    script = (
        L.WAIT_WINDOW_PS +
        f"$p = [pscustomobject]@{{n=0; HasExited=$false; MainWindowHandle=[IntPtr]::Zero}}\n"
        f"$p | Add-Member -MemberType ScriptMethod -Name Refresh -Value {{ $this.n++; "
        f"if ($this.n -ge {window_at if window_at is not None else big}) {{ $this.MainWindowHandle = [IntPtr]42 }}; "
        f"if ($this.n -ge {exit_at if exit_at is not None else big}) {{ $this.HasExited = $true }} }}\n"
        f"$w = Wait-Window $p {wait} {settle}\n"
        "'W=' + $w + ' EXITED=' + $p.HasExited\n")
    out = subprocess.run([exe, "-NoProfile", "-Command", script], capture_output=True, text=True, timeout=60)
    assert "W=" in out.stdout, out.stdout + out.stderr
    w, ex = out.stdout.split("W=")[1].split()[:2]
    return float(w), ex == "EXITED=True"


def test_wait_window_leaves_settle_seconds_after_the_window_shows():
    secs, exited = _wait_window(wait=10, settle=1, window_at=3)   # window at ~1 s, settle to ~2 s
    assert 1.5 <= secs <= 3.5 and not exited


def test_wait_window_without_a_window_waits_up_to_the_ceiling():
    secs, exited = _wait_window(wait=2, settle=1)
    assert 2.0 <= secs <= 3.0 and not exited


def test_wait_window_never_goes_beyond_the_ceiling_even_inside_the_settle():
    secs, exited = _wait_window(wait=1, settle=30, window_at=1)
    assert 1.0 <= secs <= 2.0 and not exited


def test_wait_window_exit_during_the_settle_is_seen_as_exited():
    secs, exited = _wait_window(wait=10, settle=30, window_at=2, exit_at=4)
    assert exited and secs <= 3.0
