# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""The unread step closes an open chat by the ids of tool/scenario/unread_steps.json, never by "the row is
listed". Fake two-pane tree: the room row on the left AND the chat header on the right.
Run: python3 -m pytest -q -p no:cacheprovider tool/scenario/test_unread_steps_shared.py
"""
import json
import os
import sys

import pytest

HERE = os.path.dirname(os.path.abspath(__file__))
TOOL = os.path.dirname(HERE)
sys.path.insert(0, os.path.join(TOOL, "windows"))
import stand_scenario as S  # noqa: E402
import uia_reader as U  # noqa: E402

with open(os.path.join(HERE, "unread_steps.json"), encoding="utf-8") as _f:
    SHARED = json.load(_f)
KEYS_G = os.path.join(TOOL, "..", "lib", "barechat", "ui", "generated", "keys.g.dart")
ROOM = "scen-1"


def test_the_ids_are_the_ones_the_app_sets():
    with open(KEYS_G, encoding="utf-8") as fh:
        keys = fh.read()
    for i in SHARED["chat_open_ids"]:
        assert "'%s'" % i in keys, i


def node(i, name, box):
    return {"id": i, "type": "ControlType.Button", "name": name, "box": box,
            "offscreen": False, "focus": False, "msaa": False, "value": None}


PANE = {"id": "", "type": "ControlType.Pane", "name": "", "box": (0, 0, 1280, 720),
        "offscreen": False, "focus": False, "msaa": False, "value": None}
ROW = node(U.semantics_id("chatlist", "room-row"), ROOM, (72, 600, 415, 660))
HEADER = node(U.semantics_id("chat", "chat-header-room-name"), "Room settings: " + ROOM,
              (440, 40, 900, 80))
BACK = node(U.semantics_id("room-settings", "back"), "", (440, 10, 480, 30))


class Stop(Exception):
    pass


def make(two_pane_closes_after_back=True):
    sc = S.Scenario.__new__(S.Scenario)
    sc.room, sc.run, sc.backs, sc.opened = ROOM, "r", 0, True
    sc.frame_a = lambda *a, **k: None
    sc.say = lambda *a: None
    sc.click_back = lambda *a, **k: (setattr(sc, "backs", sc.backs + 1),
                                     setattr(sc, "opened", not two_pane_closes_after_back))
    sc.uia_nodes = lambda step: [PANE, ROW, BACK] + ([HEADER] if sc.opened else [])

    def room_event_ids():
        raise Stop         # reached only after the chat was closed (or failed)
    sc.room_event_ids = room_event_ids
    return sc


@pytest.fixture(autouse=True)
def _no_sleep(monkeypatch):
    monkeypatch.setattr(S.time, "sleep", lambda s: None)


def test_two_pane_row_listed_and_header_present_clicks_back_before_b_sends():
    sc = make()
    with pytest.raises(Stop):
        sc.unread_before_restart()
    assert sc.backs == 1 and sc.opened is False


def test_chat_closed_already_clicks_nothing():
    sc = make()
    sc.opened = False
    with pytest.raises(Stop):
        sc.unread_before_restart()
    assert sc.backs == 0


def test_chat_that_never_closes_fails_after_max_back():
    sc = make(two_pane_closes_after_back=False)
    with pytest.raises(S.StepFail, match="still open"):
        sc.unread_before_restart()
    assert sc.backs == SHARED["max_back"]
