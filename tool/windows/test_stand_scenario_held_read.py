# SPDX-License-Identifier: AGPL-3.0-or-later
"""A click takes its point from the UIA read made a moment ago when nothing was sent to the app since: the number
of guest UIA reads of a read -> click sequence, counted through a fake reader (before this change: one more read
per click)."""
import os
import sys

import pytest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import stand_scenario as S  # noqa: E402
import uia_reader  # noqa: E402

ENV = {**{k: "x" for k in S.REQUIRED_ENV}, "STAND_PAIR_SUFFIX": "p1"}
WIN = (0, 0, 1280, 700)


def node(name, box, typ="ControlType.Button"):
    return {"id": "", "name": name, "type": typ, "box": box, "value": None, "focus": False, "msaa": False,
            "enabled": True, "offscreen": False}


def tree(*extra):
    return [node("window", WIN, "ControlType.Window"), *extra]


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
    sc.state = {"reads": 0, "trees": [tree(node("Send", (600, 600, 700, 650)))], "calls": []}

    def read_tree(ps, log=None):
        sc.state["reads"] += 1
        t = sc.state["trees"]
        return t[min(sc.state["reads"], len(t)) - 1]
    monkeypatch.setattr(uia_reader, "read_tree", read_tree)

    def run(cmd, **kw):
        sc.state["calls"].append((cmd[1], cmd[2]))
        return type("R", (), {"returncode": 0, "stdout": "OK done\n", "stderr": ""})()
    monkeypatch.setattr(S.subprocess, "run", run)
    return sc, clock


def send_pick(nodes):
    n = [x for x in nodes if x["name"] == "Send"]
    return (n[0], None) if n else (None, "no Send")


def clicks(sc):
    return [c for c in sc.state["calls"] if c[0].endswith("guest_input.py") and c[1] == "click"]


def test_click_after_a_read_reuses_that_read(world):
    sc, clock = world
    sc.uia_nodes("proof")
    sc.click_uia("send", send_pick)
    assert sc.state["reads"] == 1 and len(clicks(sc)) == 1


def test_click_without_a_read_before_reads_once(world):
    sc, clock = world
    sc.click_uia("send", send_pick)
    assert sc.state["reads"] == 1


def test_screenshot_between_keeps_the_read(world):
    sc, clock = world
    sc.uia_nodes("proof")
    sc.frame_a("evidence")
    sc.click_uia("send", send_pick)
    assert sc.state["reads"] == 1


@pytest.mark.parametrize("verb", ["click", "type", "key", "scroll"])
def test_input_between_forces_a_fresh_read(world, verb):
    sc, clock = world
    sc.uia_nodes("proof")
    sc.gi(verb, 1, 2)
    sc.click_uia("send", send_pick)
    assert sc.state["reads"] == 2


def test_an_old_read_is_not_reused(world):
    sc, clock = world
    sc.uia_nodes("proof")
    clock.t += S.HELD_READ_MAX + 0.1
    sc.click_uia("send", send_pick)
    assert sc.state["reads"] == 2


def test_a_read_is_reused_once(world):
    sc, clock = world
    sc.uia_nodes("proof")
    sc.click_uia("send", send_pick)
    sc.click_uia("send", send_pick)   # the first click sent input: its own fresh read
    assert sc.state["reads"] == 2


def test_the_held_tree_lacking_the_node_falls_back_to_a_fresh_read(world):
    sc, clock = world
    sc.state["trees"] = [tree(), tree(node("Send", (600, 600, 700, 650)))]
    sc.uia_nodes("proof")
    sc.click_uia("send", send_pick)
    assert sc.state["reads"] == 2 and len(clicks(sc)) == 1


def test_click_point_comes_from_the_held_tree(world):
    sc, clock = world
    sc.uia_nodes("proof")
    pt = sc.click_in_window("send", lambda nodes: S._node_box(send_pick(nodes)))
    assert pt == (650, 625)


def test_a_point_outside_the_window_still_fails_without_a_click(world):
    sc, clock = world
    sc.state["trees"] = [tree(node("Send", (600, 900, 700, 950)))] * 20
    sc.uia_nodes("proof")
    with pytest.raises(S.StepFail):
        sc.click_uia("send", send_pick)
    assert clicks(sc) == []


def test_click_back_reads_once(world):
    sc, clock = world
    sc.state["trees"] = [tree(node("Назад", (10, 10, 60, 50)))]
    monkey = uia_reader.back_button
    uia_reader.back_button = lambda nodes: send_pick_named(nodes, "Назад")
    try:
        assert sc.click_back("back") is True
    finally:
        uia_reader.back_button = monkey
    assert sc.state["reads"] == 1 and len(clicks(sc)) == 1


def send_pick_named(nodes, name):
    n = [x for x in nodes if x["name"] == name]
    return (n[0], None) if n else (None, "none")
