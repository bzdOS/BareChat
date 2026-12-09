# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_TEST_GUEST_KEEP_AWAKE_MODULE
# MODULE: test_guest_keep_awake.py
# purpose: Test guest_keep_awake.py without a guest: a fake guest that keeps a
#   settings table, applies the setters of the script, and prints the table.
# input: none (pytest)
# output: pass/fail
# sideEffects: none
# usedBy: [pytest]
# END_TEST_GUEST_KEEP_AWAKE_MODULE
import os
import re
import sys

import pytest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import guest_agent as G  # noqa: E402
import guest_keep_awake as K  # noqa: E402

BEFORE = {"monitor_ac": "600", "standby_ac": "1800", "hibernate_ac": "0",
          "ScreenSaveActive": "1", "ScreenSaverIsSecure": "unset",
          "InactivityTimeoutSecs": "900", "DisableLockWorkstation": "unset",
          "NoLockScreen": "unset", "autologon": "yes",
          "LogonUI_s1": "0", "LockApp_s1": "0",
          "DisablePrivacyExperience": "unset", "oobe_s1": "0",
          "oobe_s1_after": "0", "SetUpdateNotificationLevel": "unset",
          "UpdateNotificationLevel": "unset",
          "SetAutoRestartNotificationDisable": "unset",
          "settings_s1": "0", "settings_s1_after": "0"}


class FakeGuest:
    """Applies the script's setters to a table, prints the table."""

    def __init__(self, state=None, stuck=(), oobe_sticks=False,
                 settings_sticks=False):
        self.oobe_sticks = oobe_sticks
        self.settings_sticks = settings_sticks
        self.state = dict(BEFORE if state is None else state)
        self.stuck = set(stuck)   # settings the guest refuses to take
        self.scripts = []

    def ps(self, script, timeout=1800):
        self.scripts.append(script)
        if "$set = $true" in script:
            for name, want in K.WANT.items():
                if name not in self.stuck and self._issues(script, name):
                    self.state[name] = want
            n = self.state.get("oobe_s1", "0")
            closes = self._closes(script, "Get-Oobe")
            if n.isdigit() and int(n) > 0 and closes and not self.oobe_sticks:
                self.state["oobe_s1_after"] = "0"
            else:
                self.state["oobe_s1_after"] = n
            n = self.state.get("settings_s1", "0")
            closes = self._closes(script, "Get-Settings")
            if (n.isdigit() and int(n) > 0 and closes
                    and not self.settings_sticks):
                self.state["settings_s1_after"] = "0"
            else:
                self.state["settings_s1_after"] = n
        out = "".join(f"kv {k}={v}\n" for k, v in self.state.items())
        return 0, out + "END\n"

    @staticmethod
    def _issues(script, name):
        cmd = {"monitor_ac": "powercfg /change monitor-timeout-ac 0",
               "standby_ac": "powercfg /change standby-timeout-ac 0",
               "hibernate_ac": "powercfg /change hibernate-timeout-ac 0"}
        if name in cmd:
            return cmd[name] in script
        want = re.escape(K.WANT[name])
        return re.search(rf"^\s*Set-Reg \$\w+ '{name}' '?{want}'? ", script,
                         re.M) is not None

    @staticmethod
    def _closes(script, getter):
        # the close loop over the getter's processes stops each one
        return re.search(r"foreach \(\$p in @\(" + getter + r"\)\) \{\s*"
                         r"try \{ Stop-Process ", script) is not None


def run(monkeypatch, guest, probe=False):
    monkeypatch.setattr(G, "guest_ps", guest.ps)
    monkeypatch.setattr(sys, "argv", ["guest_keep_awake.py"]
                        + (["--probe"] if probe else []))
    with pytest.raises(SystemExit) as ex:
        K.main()
    return ex.value.code


def test_step_issues_every_setter_and_reads_back(monkeypatch, capsys):
    g = FakeGuest()
    assert run(monkeypatch, g) == 0
    out = capsys.readouterr().out
    assert out.startswith("OK guest_keep_awake: KEEPAWAKE ok")
    s = g.scripts[0]
    for cmd in ("powercfg /change monitor-timeout-ac 0",
                "powercfg /change standby-timeout-ac 0",
                "powercfg /change hibernate-timeout-ac 0",
                "Set-Reg $sys 'InactivityTimeoutSecs' 0",
                "Set-Reg $sys 'DisableLockWorkstation' 1",
                "Set-Reg $pol 'NoLockScreen' 1",
                "Set-Reg $oobe 'DisablePrivacyExperience' 1",
                "'ScreenSaveActive' '0'", "'ScreenSaverIsSecure' '0'"):
        assert cmd in s
    for k, v in K.WANT.items():
        assert g.state[k] == v


def test_step_is_idempotent(monkeypatch, capsys):
    g = FakeGuest(state={**BEFORE, **K.WANT})
    assert run(monkeypatch, g) == 0
    assert "KEEPAWAKE ok" in capsys.readouterr().out


@pytest.mark.parametrize("name", sorted(K.WANT))
def test_mismatched_read_back_fails_and_names_the_setting(
        monkeypatch, capsys, name):
    g = FakeGuest(stuck=[name], state={**BEFORE, name: "bogus"})
    assert run(monkeypatch, g) == 1
    out = capsys.readouterr().out
    assert out.startswith("FAIL guest_keep_awake: not kept:")
    assert name in out and "KEEPAWAKE ok" not in out


def test_probe_changes_nothing(monkeypatch, capsys):
    g = FakeGuest()
    assert run(monkeypatch, g, probe=True) == 0
    assert "$set = $false" in g.scripts[0]
    assert g.state == BEFORE
    assert "kv monitor_ac=600" in capsys.readouterr().out


@pytest.mark.parametrize("proc", ["LogonUI_s1", "LockApp_s1"])
def test_locked_session_is_an_environment_failure(monkeypatch, capsys, proc):
    g = FakeGuest(state={**BEFORE, proc: "1"})
    assert run(monkeypatch, g) == 1
    out = capsys.readouterr().out
    assert "ENVIRONMENT: guest session locked" in out


def test_setup_screen_is_closed_and_reported(monkeypatch, capsys):
    g = FakeGuest(state={**BEFORE, "oobe_s1": "1", "oobe_s1_after": "1"})
    assert run(monkeypatch, g) == 0
    out = capsys.readouterr().out
    assert "KEEPAWAKE ok" in out and "oobe_closed=1" in out


def test_setup_screen_that_will_not_close_is_an_environment_failure(
        monkeypatch, capsys):
    g = FakeGuest(state={**BEFORE, "oobe_s1": "1", "oobe_s1_after": "1"},
                  oobe_sticks=True)
    assert run(monkeypatch, g) == 1
    out = capsys.readouterr().out
    assert "ENVIRONMENT: Windows setup screen" in out
    assert "KEEPAWAKE ok" not in out


def test_probe_does_not_close_the_setup_screen(monkeypatch, capsys):
    before = {**BEFORE, "oobe_s1": "1", "oobe_s1_after": "1"}
    g = FakeGuest(state=before)
    assert run(monkeypatch, g, probe=True) == 1
    out = capsys.readouterr().out
    assert "kv oobe_s1_after=1" in out
    assert g.state == before


def test_unfinished_script_fails(monkeypatch, capsys):
    monkeypatch.setattr(G, "guest_ps", lambda s, timeout=1: (1, "boom"))
    monkeypatch.setattr(sys, "argv", ["guest_keep_awake.py"])
    with pytest.raises(SystemExit) as ex:
        K.main()
    assert ex.value.code == 1
    assert "did not finish" in capsys.readouterr().out


def test_parse_reads_localized_powercfg_by_layout():
    # the PowerShell regex is mirrored here only as documentation of the
    # contract: the script must not depend on English labels
    s = K.build_script(True)
    assert "Current AC Power Setting Index" not in s
    assert "0x([0-9a-fA-F]{8})" in s


def test_autologon_is_reported_never_a_secret():
    s = K.build_script(True)
    assert "DefaultPassword" not in s
    assert "AutoAdminLogon" in s


def test_settings_window_is_closed_and_reported(monkeypatch, capsys):
    g = FakeGuest(state={**BEFORE, "settings_s1": "1",
                         "settings_s1_after": "1"})
    assert run(monkeypatch, g) == 0
    out = capsys.readouterr().out
    assert "KEEPAWAKE ok" in out and "settings_closed=1" in out
    assert g.state["settings_s1_after"] == "0"


def test_settings_window_that_will_not_close_is_an_environment_failure(
        monkeypatch, capsys):
    g = FakeGuest(state={**BEFORE, "settings_s1": "1",
                         "settings_s1_after": "1"}, settings_sticks=True)
    assert run(monkeypatch, g) == 1
    out = capsys.readouterr().out
    assert "ENVIRONMENT: Windows Settings window" in out
    assert "KEEPAWAKE ok" not in out


def test_probe_does_not_close_the_settings_window(monkeypatch, capsys):
    before = {**BEFORE, "settings_s1": "1", "settings_s1_after": "1"}
    g = FakeGuest(state=before)
    assert run(monkeypatch, g, probe=True) == 1
    assert g.state == before


def test_update_notifications_are_turned_off(monkeypatch, capsys):
    g = FakeGuest()
    assert run(monkeypatch, g) == 0
    assert g.state["UpdateNotificationLevel"] == "2"
    assert g.state["SetUpdateNotificationLevel"] == "1"
    assert g.state["SetAutoRestartNotificationDisable"] == "1"
