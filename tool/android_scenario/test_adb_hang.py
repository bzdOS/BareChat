# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_TEST_ADB_HANG
# purpose: A host adb call that times out is a named FAIL ("adb <words> hung <N>s"), never a traceback.
# input: none. output: pytest result. sideEffects: temp files only.
# END_TEST_ADB_HANG

import os
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import pytest  # noqa: E402
import scenario as scn  # noqa: E402

SERIAL = "127.0.0.1:5555"


def fake_run(hang_words, state="device"):
    """subprocess.run stand-in: raises TimeoutExpired when hang_words is a sublist of argv."""
    calls = []

    def run(argv, **kw):
        calls.append(list(argv))
        if any(argv[i:i + len(hang_words)] == hang_words for i in range(len(argv))):
            raise subprocess.TimeoutExpired(argv, kw.get("timeout", 0))
        out = b""
        if argv[1:] == ["devices"]:
            out = ("List of devices attached\n%s\t%s\n" % (SERIAL, state)).encode()
        elif "install" in argv:
            out = b"Success\n"
        return subprocess.CompletedProcess(argv, 0, out, b"")
    return run, calls


def test_ensure_attached_reports_hung_devices(tmp_path, monkeypatch):
    run, _ = fake_run(["devices"])
    monkeypatch.setattr(subprocess, "run", run)
    why = scn.Device(SERIAL, str(tmp_path)).ensure_attached()
    assert "adb devices hung 60s" in why


def test_ensure_attached_reports_hung_connect(tmp_path, monkeypatch):
    run, _ = fake_run(["connect"], state="offline")
    monkeypatch.setattr(subprocess, "run", run)
    why = scn.Device(SERIAL, str(tmp_path)).ensure_attached()
    assert "adb connect 127.0.0.1:5555 hung 60s" in why


def test_wrappers_raise_adbhung_not_timeoutexpired(tmp_path, monkeypatch):
    run, _ = fake_run(["shell"])
    monkeypatch.setattr(subprocess, "run", run)
    d = scn.Device(SERIAL, str(tmp_path))
    for call in (lambda: d.adb("shell", "ls"), lambda: d.adb_full("shell", "ls"), lambda: d.adb_stdin("ls")):
        with pytest.raises(scn.AdbHung) as ei:
            call()
        assert "hung 120s" in str(ei.value) and "adb shell" in str(ei.value)
        assert SERIAL not in str(ei.value)


def env(tmp_path, monkeypatch):
    apk = tmp_path / "a.apk"
    apk.write_bytes(b"apk")
    monkeypatch.setenv("STAND_HOMESERVER", "http://127.0.0.1:1")
    monkeypatch.setenv("STAND_ACCOUNTS_FILE", str(tmp_path / "acc"))
    monkeypatch.setenv("BC_CONSOLE_BIN", "/bin/true")
    monkeypatch.setenv("ANDROID_SERIAL", SERIAL)
    monkeypatch.setenv("APK_PATH", str(apk))
    monkeypatch.delenv("APK_SHA256", raising=False)
    out = tmp_path / "out"
    out.mkdir()
    return str(out)


def test_run_main_hung_devices_prints_reset_app_fail(tmp_path, monkeypatch, capsys):
    out = env(tmp_path, monkeypatch)
    run, _ = fake_run(["devices"])
    monkeypatch.setattr(subprocess, "run", run)
    assert scn.run_main(str(tmp_path), out) == 1
    text = capsys.readouterr().out
    assert "FAIL reset_app adb devices hung 60s" in text
    assert "SCENARIO: FAIL" in text and "failed=reset_app" in text


def test_run_main_hung_install_is_named_fail(tmp_path, monkeypatch, capsys):
    out = env(tmp_path, monkeypatch)
    run, _ = fake_run(["install"])
    monkeypatch.setattr(subprocess, "run", run)
    assert scn.run_main(str(tmp_path), out) == 1
    text = capsys.readouterr().out
    assert "FAIL adb install -r hung 120s" in text
    assert "SCENARIO: FAIL" in text and "failed=adb" in text
