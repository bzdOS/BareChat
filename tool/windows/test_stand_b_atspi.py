# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_TEST_STAND_B_ATSPI_MODULE
# MODULE: test_stand_b_atspi.py
# purpose: Side B's lookups go through wl_semantics.py on B's own session bus:
#   how B is started (AT-SPI bridge on), the exact command line and
#   environment of every lookup, a hit and a miss per verb. No frame, OCR or
#   coordinate read decides anything here.
# input: none (pytest)
# output: pass/fail
# END_TEST_STAND_B_ATSPI_MODULE
import os
import subprocess
import sys

import pytest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import stand_scenario as S  # noqa: E402
from uia_fake import FakeAtspi  # noqa: E402


@pytest.fixture(autouse=True)
def _no_sleep(monkeypatch):
    clock = [0.0]
    monkeypatch.setattr(S.time, "sleep", lambda s: clock.__setitem__(0, clock[0] + s))
    real = S.time.time
    monkeypatch.setattr(S.time, "time", lambda: real() + clock[0])


def _sc(monkeypatch, at=None, **cfg):
    at = at or FakeAtspi(pid="777")
    sc = S.Scenario.__new__(S.Scenario)
    sc.env = {"PATH": "/usr/bin"}
    sc.cfg = {"sync_wait": 1, "STAND_HOMESERVER": "http://10.0.0.7:8448", **cfg}
    sc.room, sc.ub, sc.run = "scen-1", "b1", "r1"
    sc.notes = []
    sc.say = sc.notes.append
    sc.frame_b = lambda name: name
    sc.xdo = lambda *a, **k: None
    at.attach(monkeypatch, sc, S)
    return sc, at


# -- how B is started, how its tree is reached --------------------------------
def test_b_start_env_turns_the_bridge_on_and_drops_no_at_bridge():
    env = S.b_start_env({"NO_AT_BRIDGE": "1", "GTK_MODULES": "x", "HOME": "/h"})
    assert env["GTK_MODULES"] == "gail:atk-bridge"
    assert "NO_AT_BRIDGE" not in env and env["HOME"] == "/h"


def test_b_join_launches_stand_session_with_the_bridge_env_and_keeps_its_pid(
        tmp_path, monkeypatch):
    sc, at = _sc(monkeypatch, STAND_LINUX_BUNDLE="/bundle")
    sc.env["NO_AT_BRIDGE"] = "1"
    sc.out = str(tmp_path)
    sc.owned = {}
    launched = []

    def run(cmd, **k):
        launched.append((list(cmd), k.get("env")))
        return subprocess.CompletedProcess(cmd, 0, "display=:200 pid=4321\n", "")
    monkeypatch.setattr(S.subprocess, "run", run)
    monkeypatch.setattr(S, "proc_start", lambda pid: "t0")
    sc.find_xvfb = lambda: None
    sc.b_sign_in = lambda: None
    sc.await_b = lambda *a, **k: None
    sc.b_act = sc.b_act_id = lambda *a, **k: None
    sc.type_b = lambda *a, **k: None
    sc.b_accept_and_open = lambda: None
    sc.b_join()
    cmd, env = launched[0]
    assert cmd[0].endswith("tool/linux/stand_session.sh")
    assert cmd[1] == "/bundle" and cmd[3] == sc.disp
    assert env["GTK_MODULES"] == "gail:atk-bridge"
    assert "NO_AT_BRIDGE" not in env
    assert sc.pid_b == 4321           # the app itself: wl_semantics --pid


def test_b_join_without_a_pid_line_fails_the_start(tmp_path, monkeypatch):
    sc, _ = _sc(monkeypatch, STAND_LINUX_BUNDLE="/bundle")
    sc.out, sc.owned = str(tmp_path), {}
    monkeypatch.setattr(S.subprocess, "run", lambda cmd, **k:
                        subprocess.CompletedProcess(cmd, 0, "display=:200\n", ""))
    with pytest.raises(S.StepFail, match="side B did not start"):
        sc.b_join()


@pytest.mark.parametrize("call", [
    lambda sc: sc.b_has("x", "Message"),
    lambda sc: sc.b_act("x", "Message"),
    lambda sc: sc.b_field("x", "Message"),
    lambda sc: sc.b_text(),
    lambda sc: sc.b_send(),
])
def test_every_b_call_uses_bs_pid_for_its_bus_and_bs_display(monkeypatch, call):
    sc, at = _sc(monkeypatch)
    at.add("Message", "text")
    at.add("Send", "push button", (0, 0, 10, 10))
    call(sc)
    cmd, env = at.calls[-1]
    assert cmd[0] == sys.executable and cmd[1] == S.WL_SEMANTICS
    assert cmd[cmd.index("--pid") + 1] == "777"
    assert env["DISPLAY"] == ":99"


# -- a hit and a miss per lookup ----------------------------------------------
def test_b_has_hit_and_miss(monkeypatch):
    sc, at = _sc(monkeypatch)
    at.add("Search rooms", "text", ident=S.B_SEARCH_ID)
    assert sc.b_has_id("list", S.B_SEARCH_ID) is True
    assert sc.b_has("composer", S.B_COMPOSER_NEEDLE) is False


def test_b_id_lookup_matches_the_id_never_the_name(monkeypatch):  # the id route only; the search field itself is found by the Linux locator, test_stand_b_search_locator.py
    sc, at = _sc(monkeypatch)
    at.add("Search rooms", "text")                    # the right name, no id: not the field
    assert sc.b_has_id("list", S.B_SEARCH_ID) is False
    with pytest.raises(S.StepFail, match=r"AT-SPI missed 'id chatlist.search-field'.*rc 1"):
        sc.b_act_id("B room search", S.B_SEARCH_ID, role="text")
    at.add("Chats", "text", ident=S.B_SEARCH_ID)      # another name, the id: the field
    sc.b_act_id("B room search", S.B_SEARCH_ID, role="text")
    assert at.acted == ["Chats"]
    cmd = at.calls[-1][0]
    assert cmd[cmd.index("--id") + 1] == "chatlist.search-field" and "--regex" not in cmd


def test_b_has_on_an_unreadable_tree_fails_with_reason_and_rc(monkeypatch):
    sc, _ = _sc(monkeypatch, FakeAtspi(available=False))
    with pytest.raises(S.StepFail, match=r"no accessibility bus.*rc 2"):
        sc.b_has_id("list", S.B_SEARCH_ID)


def test_b_act_hit_acts_and_miss_fails(monkeypatch):
    sc, at = _sc(monkeypatch)
    at.add("Accept", "push button")
    sc.b_act("invite", S.B_ACCEPT_NEEDLE)
    assert at.acted == ["Accept"]
    with pytest.raises(S.StepFail, match=r"AT-SPI missed.*rc 1"):
        sc.b_act("composer", S.B_COMPOSER_NEEDLE)


def test_b_field_hit_returns_the_text_and_miss_fails(monkeypatch):
    sc, at = _sc(monkeypatch)
    at.add("Message", "text", text="hello")
    assert sc.b_field("composer", S.B_COMPOSER_NEEDLE, role="text") == "hello"
    with pytest.raises(S.StepFail, match=r"AT-SPI missed.*rc 1"):
        sc.b_field("search", r"^no-such-field$")


def test_b_text_hit_is_lowercase_names_and_a_dead_bus_fails(monkeypatch):
    sc, at = _sc(monkeypatch)
    at.add("Hello World")
    assert "hello world" in sc.b_text()
    sc2, _ = _sc(monkeypatch, FakeAtspi(available=False))
    with pytest.raises(S.StepFail, match="rc 2"):
        sc2.b_text()


def test_b_call_that_times_out_is_rc_124_and_a_stepfail(monkeypatch):
    sc, _ = _sc(monkeypatch)

    def slow(cmd, **k):
        raise subprocess.TimeoutExpired(cmd, 1)
    monkeypatch.setattr(S.subprocess, "run", slow)
    with pytest.raises(S.StepFail, match="rc 124"):
        sc.b_has("list", "x")


# -- B's flows ------------------------------------------------------------------
def test_b_accept_and_open_hit_accepts_then_opens_the_room(monkeypatch):
    sc, at = _sc(monkeypatch)
    at.add("Accept", "push button")
    at.add("scen-1", "push button")

    def accepted(node):
        if node["name"] == "Accept":
            at.drop(lambda n: n["name"] == "Accept")
        elif node["name"] == "scen-1":
            at.add("Message", "text")
    at.on_act = accepted
    sc.b_accept_and_open()
    assert at.acted == ["Accept", "scen-1"]


def test_b_accept_and_open_miss_fails_when_no_invite_ever_shows(monkeypatch):
    sc, at = _sc(monkeypatch)
    at.add("scen-1", "push button")
    with pytest.raises(S.StepFail, match="invite button never showed"):
        sc.b_accept_and_open()
    assert at.acted == []


def test_b_sign_in_refuses_to_type_the_secret_when_the_field_is_not_focused(
        monkeypatch):
    sc, at = _sc(monkeypatch)
    typed = []
    sc.xdo = lambda *a, **k: typed.append((a, k.get("stdin")))
    sc.type_b = lambda *a, **k: typed.append(("type", a))
    sc.secret = lambda s: "SECRET"
    sc.b_focus = lambda: None
    at.add("Homeserver", "text", text="10.0.0.7:8448")
    at.add("Username", "text", text="bc_win_b1")
    at.add("Password", "text", focused=False)
    with pytest.raises(S.StepFail, match=S.PROBE_REFUSED):
        sc.b_sign_in()
    assert not any(a and a[0] == "type" and "SECRET" in repr(a) for a in typed)
    assert not any(s == "SECRET" for _, s in typed if not isinstance(_, str))


def test_b_sign_in_types_the_secret_once_the_password_field_is_focused(
        monkeypatch):
    sc, at = _sc(monkeypatch)
    typed = []
    sc.xdo = lambda *a, **k: typed.append(k.get("stdin"))
    sc.type_b = lambda *a, **k: None
    sc.secret = lambda s: "SECRET"
    sc.b_focus = lambda: None
    at.add("Homeserver", "text", text="10.0.0.7:8448")
    at.add("Username", "text", text="bc_win_b1")
    at.add("Password", "text", focused=True)

    def entered(node):
        pass
    sc.await_signin = lambda view: None
    sc.b_sign_in()
    assert "SECRET" in typed
