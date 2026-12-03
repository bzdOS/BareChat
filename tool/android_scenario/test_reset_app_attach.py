# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_TEST_RESET_APP_ATTACH
# purpose: Offline tests of the attach check and the install failure text, with a fake adb.
# input: none. output: pytest result. sideEffects: temp files only.
# END_TEST_RESET_APP_ATTACH

import os
import stat
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import scenario as scn  # noqa: E402

SERIAL = "host.invalid:5555"

# FAKE_LISTED=1 lists the serial; a successful connect creates $FAKE_CONNECTED which lists it too.
FAKE = """#!/bin/sh
echo "$@" >> "$FAKE_LOG"
case "$*" in
  "devices") echo "List of devices attached"
    if [ "$FAKE_LISTED" = 1 ] || [ -f "$FAKE_CONNECTED" ]; then printf '%s\\tdevice\\n' "$FAKE_SERIAL"; fi ;;
  "connect "*) if [ "$FAKE_CONNECT_OK" = 1 ]; then touch "$FAKE_CONNECTED"; echo connected; else echo "failed" >&2; exit 1; fi ;;
  *"uninstall"*) echo Success ;;
  *"pm list packages"*) ;;
  *"pm path"*) echo "package:/data/app/base.apk" ;;
  *"sha256sum"*) sha256sum "$FAKE_APK" | cut -d" " -f1 ;;
  *"install"*) if [ "$FAKE_INSTALL_FAIL" = 1 ]; then echo "error: device offline" >&2; exit 1; fi; echo Success ;;
esac
"""


def setup(tmp_path, monkeypatch, serial, listed, connect_ok, install_fail=False):
    b = tmp_path / "adb"
    b.write_text(FAKE)
    b.chmod(b.stat().st_mode | stat.S_IEXEC)
    apk = tmp_path / "a.apk"
    apk.write_bytes(b"apk")
    monkeypatch.setenv("PATH", str(tmp_path) + os.pathsep + os.environ["PATH"])
    monkeypatch.setenv("FAKE_LOG", str(tmp_path / "log"))
    monkeypatch.setenv("FAKE_CONNECTED", str(tmp_path / "connected"))
    monkeypatch.setenv("FAKE_SERIAL", serial)
    monkeypatch.setenv("FAKE_LISTED", "1" if listed else "0")
    monkeypatch.setenv("FAKE_CONNECT_OK", "1" if connect_ok else "0")
    monkeypatch.setenv("FAKE_INSTALL_FAIL", "1" if install_fail else "0")
    monkeypatch.setenv("FAKE_APK", str(apk))
    monkeypatch.setenv("APK_PATH", str(apk))
    monkeypatch.delenv("APK_SHA256", raising=False)
    return scn.Device(serial, str(tmp_path)), tmp_path / "log"


def test_absent_serial_connects_then_installs(tmp_path, monkeypatch):
    dev, log = setup(tmp_path, monkeypatch, SERIAL, False, True)
    assert scn.install(dev)
    assert not getattr(dev, "reset_failure", "")
    text = log.read_text()
    assert text.count("connect " + SERIAL) == 1
    assert " install -r " in " " + text


def test_absent_serial_connect_fails_names_serial_and_state(tmp_path, monkeypatch):
    dev, log = setup(tmp_path, monkeypatch, SERIAL, False, False)
    assert scn.install(dev) == ""
    assert SERIAL in dev.reset_failure and "absent" in dev.reset_failure
    text = log.read_text()
    assert text.count("connect " + SERIAL) == 1
    assert " install " not in " " + text


def test_install_stderr_and_rc_in_failure(tmp_path, monkeypatch):
    dev, log = setup(tmp_path, monkeypatch, SERIAL, True, True, install_fail=True)
    assert scn.install(dev) == ""
    assert "rc=1" in dev.reset_failure
    assert "error: device offline" in dev.reset_failure


def test_usb_serial_never_connects(tmp_path, monkeypatch):
    dev, log = setup(tmp_path, monkeypatch, "R5CT12345", False, True)
    assert scn.install(dev)
    lines = log.read_text().splitlines()
    assert not [l for l in lines if l.startswith(("connect", "devices"))]
    assert any(" install -r " in " " + l for l in lines)
