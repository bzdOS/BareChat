# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_TEST_ROW_IN_VIEW
# purpose: a read of something INSIDE a chat-list row (preview, unread badge) happens only once the row lies fully
#   inside the app window: a row clipped at the bottom of a long list is found, but its preview node is cut off
#   (autobuild red 5481e014, e2ee_preview_after_restart "0 hits"). Fake tree: the row starts half below the window
#   and moves up with each wheel scroll over the list column.
# END_TEST_ROW_IN_VIEW
import os
import sys

import pytest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import stand_agent as A  # noqa: E402
import stand_scenario as S  # noqa: E402
import uia_reader as U  # noqa: E402

ROOM = "scen-1"
ROW_ID = U.semantics_id("chatlist", "room-row")
PREVIEW_ID = U.semantics_id("chatlist", "room-preview")


def node(i, name, box, typ="ControlType.Button"):
    return {"id": i, "type": typ, "name": name, "box": box, "offscreen": False,
            "focus": False, "msaa": False, "value": None}


class Sc(S.Scenario):
    def __init__(self, moves=True, px=30):
        self.room, self.px, self.moves, self.moved, self.log = ROOM, px, moves, 0, []
        self.scrolls = 0

    def say(self, line):
        self.log.append(line)

    def frame_a(self, *a, **k):
        pass

    def gi(self, *args):
        if args[0] == "scroll":
            self.scrolls += 1
            if self.moves and args[1] < 480:      # the wheel acts on the list column only
                self.moved += self.px

    def uia_nodes(self, step):
        top = 600 - self.moved                      # row box top; window bottom is 664
        nodes = [node("", "", (8, 31, 1272, 664), "ControlType.Pane"),
                 node("", "", (72, 40, 415, 660), "ControlType.List"),
                 node(ROW_ID, ROOM, (72, top, 415, top + 80))]
        # the preview line is cut off by the window while the row is clipped
        if top + 60 <= 664:
            nodes.append(node(PREVIEW_ID, "reply from A", (90, top + 40, 400, top + 60), "ControlType.Text"))
        return nodes


@pytest.fixture(autouse=True)
def _no_sleep(monkeypatch):
    monkeypatch.setattr(S.time, "sleep", lambda s: None)


def test_preview_of_a_half_clipped_row_is_read_after_the_row_is_scrolled_into_view():
    sc = Sc()
    sc.e2ee_preview_after_restart()
    assert sc.scrolls >= 1 and sc.moved >= 16          # box bottom 680 -> inside 664
    assert any("preview: reply from A" in m for m in sc.log)


def test_row_already_inside_is_read_without_a_scroll():
    sc = Sc()
    sc.moved = 100
    nodes, row = sc.room_row_in_view("row")
    assert sc.scrolls == 0 and row is not None


def test_row_that_never_comes_into_view_fails_with_the_true_count():
    sc = Sc(moves=False)
    with pytest.raises(S.StepFail) as e:
        sc.room_row_in_view("row")
    assert sc.scrolls == A.REVEAL_SCROLLS
    assert f"after {A.REVEAL_SCROLLS} scrolls" in str(e.value)


def test_row_missing_is_none_when_not_required():
    sc = Sc()
    sc.uia_nodes = lambda step: [node("", "", (8, 31, 1272, 664), "ControlType.Pane")]
    assert sc.room_row_in_view("row", must=False)[1] is None
    with pytest.raises(S.StepFail):
        sc.room_row_in_view("row")
