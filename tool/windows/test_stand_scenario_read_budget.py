# SPDX-License-Identifier: AGPL-3.0-or-later
"""Guest round trips the scenario no longer makes, counted through fakes (reads, closes, clicks):
 - the first look of a poll (await_frame, stand_agent.wait) takes the held read when nothing was sent to the app
   since and it is at most HELD_READ_MAX s old; every later look reads afresh;
 - click_back takes the Back control from the held read;
 - start_app does not close an app that a close or a reset already proved gone."""
import os
import sys

import pytest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import stand_scenario as S  # noqa: E402
import stand_agent  # noqa: E402
import uia_reader  # noqa: E402

ENV = {**{k: "x" for k in S.REQUIRED_ENV}, "STAND_PAIR_SUFFIX": "p1"}
WIN = (0, 0, 1280, 700)


def node(name, box, typ="ControlType.Button", ident=""):
    return {"id": ident, "name": name, "type": typ, "box": box, "value": None, "focus": False, "msaa": False,
            "enabled": True, "offscreen": False}


def tree(*extra):
    return [node("window", WIN, "ControlType.Window"), *extra]


SEND = node("Send", (600, 600, 700, 650))


class Clock:
    t = 1000.0

    def __call__(self):
        return self.t


@pytest.fixture()
def world(tmp_path, monkeypatch):
    clock = Clock()
    monkeypatch.setattr(S.time, "monotonic", clock)
    monkeypatch.setattr(S.time, "sleep", lambda s: None)
    sc = S.Scenario({**ENV, "STAND_OUT": str(tmp_path / "o"), "sync_wait": 1})
    sc.state = {"reads": 0, "trees": [tree(SEND)], "calls": []}

    def read_tree(ps, log=None):
        sc.state["reads"] += 1
        t = sc.state["trees"]
        return t[min(sc.state["reads"], len(t)) - 1]
    monkeypatch.setattr(uia_reader, "read_tree", read_tree)

    def run(cmd, **kw):
        sc.state["calls"].append((os.path.basename(cmd[1]), cmd[2] if len(cmd) > 2 else ""))
        return type("R", (), {"returncode": 0, "stdout": "OK done\n", "stderr": ""})()
    monkeypatch.setattr(S.subprocess, "run", run)
    monkeypatch.setattr(sc, "ps", lambda script: (0, "rules=0"))   # the firewall sweep: no guest is reached
    return sc, clock


def has_send(sc):
    return lambda path: any(n["name"] == "Send" for n in sc.uia_nodes("send"))


def await_send(sc):
    sc.await_frame(lambda: "frame", has_send(sc), "no send", "send")


def test_await_frame_first_look_takes_the_held_read(world):
    sc, clock = world
    sc.uia_nodes("proof")
    await_send(sc)
    assert sc.state["reads"] == 1


def test_await_frame_without_a_held_read_reads_once(world):
    sc, clock = world
    await_send(sc)
    assert sc.state["reads"] == 1


def test_await_frame_later_looks_read_afresh(world):
    sc, clock = world
    sc.state["trees"] = [tree(), tree(), tree(SEND)]
    sc.uia_nodes("proof")            # read 1: no Send
    await_send(sc)                   # first look: held (no Send) -> wait -> fresh read 2 (no Send) -> read 3
    assert sc.state["reads"] == 3


@pytest.mark.parametrize("verb", ["click", "type", "key", "scroll"])
def test_await_frame_after_an_input_reads_afresh(world, verb):
    sc, clock = world
    sc.uia_nodes("proof")
    sc.gi(verb, 1, 2)
    await_send(sc)
    assert sc.state["reads"] == 2


def test_await_frame_does_not_take_an_old_read(world):
    sc, clock = world
    sc.uia_nodes("proof")
    clock.t += S.HELD_READ_MAX + 0.1
    await_send(sc)
    assert sc.state["reads"] == 2


def test_reuse_does_not_leak_out_of_the_poll(world):
    sc, clock = world
    sc.uia_nodes("proof")
    await_send(sc)
    sc.uia_nodes("a check outside any poll")
    assert sc.state["reads"] == 2


def test_agent_wait_first_look_takes_the_held_read(world):
    sc, clock = world
    sc.uia_nodes("proof")
    got = stand_agent.wait(sc, "frame", "step", lambda n: bool(n), "tree")
    assert sc.state["reads"] == 1 and got == sc.state["trees"][0]


def test_agent_wait_later_looks_read_afresh(world):
    sc, clock = world
    sc.state["trees"] = [tree(), tree(), tree(SEND)]
    sc.uia_nodes("proof")
    stand_agent.wait(sc, "frame", "step", lambda n: any(x["name"] == "Send" for x in n), "send", timeout=30)
    assert sc.state["reads"] == 3


BACK = node("Back", (20, 50, 60, 90), ident="settings.back")


def test_click_back_takes_the_control_from_the_held_read(world, monkeypatch):
    sc, clock = world
    monkeypatch.setattr(uia_reader, "back_button",
                        lambda nodes: next(((n, None) for n in nodes if n["name"] == "Back"), (None, "no back")))
    sc.state["trees"] = [tree(BACK)]
    sc.uia_nodes("proof")
    assert sc.click_back("back") is True
    assert sc.state["reads"] == 1
    assert sum(1 for c in sc.state["calls"] if c == ("guest_input.py", "click")) == 1


def test_click_back_reads_when_the_held_read_lacks_the_control(world, monkeypatch):
    sc, clock = world
    monkeypatch.setattr(uia_reader, "back_button",
                        lambda nodes: next(((n, None) for n in nodes if n["name"] == "Back"), (None, "no back")))
    sc.state["trees"] = [tree(), tree(BACK)]
    sc.uia_nodes("proof")
    assert sc.click_back("back") is True
    assert sc.state["reads"] == 2


def closes(sc):
    return [c for c in sc.state["calls"] if c == ("guest_input.py", "close")]


def launches(sc):
    return [c for c in sc.state["calls"] if c[0] == "guest_launch.py"]


def test_start_app_closes_a_running_app_first(world):
    sc, clock = world
    sc.start_app()
    assert len(closes(sc)) == 1 and len(launches(sc)) == 1


def test_start_app_does_not_close_after_a_reset_proved_it_gone(world):
    sc, clock = world
    sc.reset_app()
    n = len(closes(sc))
    sc.start_app()
    assert len(closes(sc)) == n and len(launches(sc)) == 1


def test_restart_closes_the_app_once(world):
    sc, clock = world
    sc.start_app()
    before = len(closes(sc))
    sc.await_frame = lambda *a, **k: None
    sc.restart()
    assert len(closes(sc)) - before == 1


def test_a_second_start_closes_again(world):
    sc, clock = world
    sc.reset_app()
    sc.start_app()
    n = len(closes(sc))
    sc.start_app()
    assert len(closes(sc)) == n + 1


def test_wheel_reveal_takes_the_held_read_and_scrolls_nothing_when_the_node_is_there(world):
    sc, clock = world
    sc.uia_nodes("proof")
    assert sc.wheel_reveal("page", lambda n: any(x["name"] == "Send" for x in n), 1, 5) is True
    assert sc.state["reads"] == 1
    assert [c for c in sc.state["calls"] if c == ("guest_input.py", "scroll")] == []


def test_wheel_reveal_without_a_held_read_reads_once(world):
    sc, clock = world
    assert sc.wheel_reveal("page", lambda n: any(x["name"] == "Send" for x in n), 1, 5) is True
    assert sc.state["reads"] == 1


def test_wheel_reveal_after_an_input_reads_afresh(world):
    sc, clock = world
    sc.uia_nodes("proof")
    sc.gi("click", 1, 2)
    sc.wheel_reveal("page", lambda n: any(x["name"] == "Send" for x in n), 1, 5)
    assert sc.state["reads"] == 2
