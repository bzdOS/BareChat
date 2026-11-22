# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_TEST_RESET_APP
# purpose: Offline tests of the app reset before a run, with a fake adb that records calls.
# input: none. output: pytest result. sideEffects: temp files only.
# END_TEST_RESET_APP

import os
import stat
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import scenario as scn  # noqa: E402

FAKE = """#!/bin/sh
echo "$@" >> "$FAKE_LOG"
case "$*" in
  *"uninstall"*) echo "$FAKE_UNINSTALL" ;;
  *"pm list packages"*) if [ -f "$FAKE_STATE" ]; then echo "package:$FAKE_PKG"; fi ;;
  *"pm clear"*) echo "$FAKE_CLEAR"; [ "$FAKE_CLEAR" = Success ] && rm -f "$FAKE_STATE" ;;
esac
"""


def setup(tmp_path, monkeypatch, uninstall_removes, clear):
    b = tmp_path / "adb"
    b.write_text(FAKE)
    b.chmod(b.stat().st_mode | stat.S_IEXEC)
    state = tmp_path / "installed"
    state.write_text("x")
    monkeypatch.setenv("PATH", str(tmp_path) + os.pathsep + os.environ["PATH"])
    monkeypatch.setenv("FAKE_LOG", str(tmp_path / "log"))
    monkeypatch.setenv("FAKE_STATE", str(state))
    monkeypatch.setenv("FAKE_PKG", scn.PKG)
    monkeypatch.setenv("FAKE_CLEAR", clear)
    monkeypatch.setenv("FAKE_UNINSTALL", "Success" if uninstall_removes else "Failure")
    if uninstall_removes:  # uninstall really removes the package
        (tmp_path / "adb").write_text(FAKE.replace('echo "$FAKE_UNINSTALL" ;;', 'echo "$FAKE_UNINSTALL"; rm -f "$FAKE_STATE" ;;'))
    return scn.Device("fake", str(tmp_path)), tmp_path / "log"


def test_clean_path_no_clear(tmp_path, monkeypatch):
    dev, log = setup(tmp_path, monkeypatch, True, "Success")
    assert scn.reset_app(dev) == ""
    assert "pm clear" not in log.read_text()


def test_uninstall_fails_pm_clear_issued(tmp_path, monkeypatch):
    dev, log = setup(tmp_path, monkeypatch, False, "Success")
    assert scn.reset_app(dev) == ""
    assert "pm clear " + scn.PKG in log.read_text()


def test_reset_unproven_fails_with_reason(tmp_path, monkeypatch):
    dev, log = setup(tmp_path, monkeypatch, False, "Failed")
    why = scn.reset_app(dev)
    assert why and scn.PKG in why


def test_install_flags_unproven_reset(tmp_path, monkeypatch):
    dev, log = setup(tmp_path, monkeypatch, False, "Failed")
    apk = tmp_path / "a.apk"
    apk.write_bytes(b"apk")
    monkeypatch.setenv("APK_PATH", str(apk))
    monkeypatch.delenv("APK_SHA256", raising=False)
    assert scn.install(dev) == ""
    assert dev.reset_failure
    assert " install " not in " " + log.read_text()
