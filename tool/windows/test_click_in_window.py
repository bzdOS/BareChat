# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_TEST_CLICK_IN_WINDOW
# purpose: every click of a point taken from a UIA node box lands inside the app
#   window. Flutter keeps cache-extent nodes below the fold in the MSAA tree
#   without an offscreen flag; a centre below the window hit the taskbar (run
#   520e2f05). Fake sc: scripted node lists, recorded gi/click calls; no guest.
# END_TEST_CLICK_IN_WINDOW
import os
import sys

import pytest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import stand_agent as A  # noqa: E402
import stand_scenario as S  # noqa: E402
import uia_reader as U  # noqa: E402

WINDOW = (0, 0, 1280, 720)
BELOW = (400, 780, 880, 840)       # centre (640, 810): under the window
INSIDE = (400, 300, 880, 360)      # centre (640, 330)
BACK_ID = U.semantics_id("app-settings", "back")
MENU_BTN_ID = U.semantics_id("chatlist", "popup-room-options")


def node(i, box, typ="ControlType.Button"):
    return {"id": i, "type": typ, "name": "", "box": box, "offscreen": False,
            "focus": False, "msaa": False, "value": None}


def pane():
    return node("", WINDOW, "ControlType.Pane")


class FakeSc:
    """Scenario's own click helpers over scripted reads. screens[i] is the node
    list after i wheel scrolls; a click may switch to `after_click`."""
    uia_nodes_calls = 0
    uia_point_in_window = S.Scenario.uia_point_in_window
    click_in_window = S.Scenario.click_in_window
    click_uia = S.Scenario.click_uia
    click_back = S.Scenario.click_back
    click_menu_item = S.Scenario.click_menu_item
    menu_item_near = S.Scenario.menu_item_near
    wheel_reveal = S.Scenario.wheel_reveal
    held_nodes = S.Scenario.held_nodes   # this fake never records a read, so nothing is held

    def __init__(self, screens, after_click=None):
        self.screens, self.after_click = screens, after_click
        self.scrolls, self.clicks, self.gi_calls, self.log = 0, [], [], []
        self.closed = False

    def say(self, line):
        self.log.append(line)

    def gi(self, *args):
        self.gi_calls.append(args)
        if args[0] == "scroll":
            self.scrolls += 1

    def click(self, pt, right=False):
        self.clicks.append(pt)
        if self.after_click is not None:
            self.after_click(self, pt)

    def uia_nodes(self, step):
        if self.closed:
            return [pane(), node(MENU_BTN_ID, (1200, 10, 1260, 50))]
        return self.screens[min(self.scrolls, len(self.screens) - 1)]


@pytest.fixture(autouse=True)
def _no_sleep(monkeypatch):
    monkeypatch.setattr(S.time, "sleep", lambda s: None)


def inside_window(pt):
    return WINDOW[0] <= pt[0] < WINDOW[2] and WINDOW[1] <= pt[1] < WINDOW[3]


def pick_back(nodes):
    return U.node_by_id(nodes, BACK_ID)


# -- (a) below the window: scroll, re-read, then click inside ------------------------------
def test_click_uia_scrolls_a_node_below_the_window_into_view():
    sc = FakeSc([[pane(), node(BACK_ID, BELOW)],
                 [pane(), node(BACK_ID, (400, 600, 880, 660))]])
    sc.click_uia("open settings", pick_back)
    assert sc.gi_calls == [("scroll", 640, 360, A.REVEAL_NOTCHES)]
    assert sc.clicks == [(640, 630)]
    assert all(inside_window(p) for p in sc.clicks)


# -- (b) stays outside: StepFail, no click --------------------------------------------------
def test_click_uia_node_that_stays_outside_fails_and_never_clicks():
    sc = FakeSc([[pane(), node(BACK_ID, BELOW)]])
    with pytest.raises(S.StepFail) as e:
        sc.click_uia("open settings", pick_back)
    assert sc.clicks == []
    assert sc.scrolls == A.REVEAL_SCROLLS
    msg = str(e.value)
    assert "open settings" in msg and "(640, 810)" in msg
    assert "(0, 0, 1280, 720)" in msg


# -- (c) inside: click, no scroll -----------------------------------------------------------
def test_click_uia_node_inside_clicks_without_scrolling():
    sc = FakeSc([[pane(), node(BACK_ID, INSIDE)]])
    sc.click_uia("open settings", pick_back)
    assert sc.clicks == [(640, 330)] and sc.gi_calls == []


# -- (d) click_back ------------------------------------------------------------------------
def test_click_back_scrolls_then_clicks_inside():
    sc = FakeSc([[pane(), node(BACK_ID, BELOW)],
                 [pane(), node(BACK_ID, INSIDE)]])
    assert sc.click_back("back") is True
    assert sc.scrolls == 1 and sc.clicks == [(640, 330)]


def test_click_back_outside_for_good_fails_with_no_click():
    sc = FakeSc([[pane(), node(BACK_ID, BELOW)]])
    with pytest.raises(S.StepFail):
        sc.click_back("back")
    assert sc.clicks == []


def test_click_back_inside_clicks_without_scrolling():
    sc = FakeSc([[pane(), node(BACK_ID, INSIDE)]])
    assert sc.click_back("back") is True
    assert sc.gi_calls == [] and sc.clicks == [(640, 330)]


# -- (d) menu item -------------------------------------------------------------------------
ITEM_ID = U.semantics_id(*U.MENU_ITEMS["new_group"][1:3])
BTN = node(MENU_BTN_ID, (1200, 10, 1260, 50))


def _menu_sc(item_screens):
    screens = [[pane(), BTN, node(ITEM_ID, b)] for b in item_screens]

    def after(sc, pt):
        if pt != (1230, 30):          # the item click closes the menu
            sc.closed = True
    return FakeSc(screens, after_click=after)


def test_menu_item_below_the_window_scrolls_then_clicks_inside():
    sc = _menu_sc([BELOW, INSIDE])
    sc.click_menu_item("new_group")
    assert sc.scrolls == 1
    assert sc.clicks == [(1230, 30), (640, 330)]
    assert all(inside_window(p) for p in sc.clicks)


def test_menu_item_that_stays_outside_fails_and_never_clicks_it():
    sc = _menu_sc([BELOW])
    with pytest.raises(S.StepFail):
        sc.click_menu_item("new_group")
    assert sc.clicks == [(1230, 30)]          # only the menu button


def test_menu_item_inside_clicks_without_scrolling():
    sc = _menu_sc([INSIDE])
    sc.click_menu_item("new_group")
    assert sc.gi_calls == [] and sc.clicks == [(1230, 30), (640, 330)]


# -- wheel_reveal: a node below the window is not "present" ---------------------------------
class RevealSc(FakeSc):
    pass


def test_wheel_reveal_scrolls_when_the_node_is_only_below_the_window():
    sc = RevealSc([[pane(), node(BACK_ID, BELOW)],
                   [pane(), node(BACK_ID, INSIDE)]])
    ok = sc.wheel_reveal("reveal", lambda ns: U.node_by_id(ns, BACK_ID)[0]
                         is not None, 3, 5)
    assert ok is True and sc.scrolls == 1


def test_wheel_reveal_returns_at_once_for_a_node_inside():
    sc = RevealSc([[pane(), node(BACK_ID, INSIDE)]])
    assert sc.wheel_reveal("reveal", lambda ns: U.node_by_id(ns, BACK_ID)[0]
                           is not None, 3, 5)
    assert sc.gi_calls == []


# -- a read with no Pane/Window top (real MSAA reads): the screen work area guards ----------
def group(box):
    return node("", box, "ControlType.Group")


def test_no_pane_read_node_on_the_taskbar_scrolls_then_fails_with_no_click():
    sc = FakeSc([[group((0, 0, 1280, 600)), node(BACK_ID, (400, 780, 880, 834))]])
    with pytest.raises(S.StepFail) as e:
        sc.click_uia("agent_setup", pick_back)
    assert sc.clicks == []
    assert sc.scrolls == A.REVEAL_SCROLLS
    assert "(640, 807)" in str(e.value) and "screen work area" in str(e.value)


def test_no_pane_read_node_inside_the_work_area_clicks():
    sc = FakeSc([[group((0, 0, 1280, 600)), node(BACK_ID, (400, 380, 880, 420))]])
    sc.click_uia("agent_setup", pick_back)
    assert sc.clicks == [(640, 400)] and sc.gi_calls == []


def test_no_pane_read_without_the_fallback_would_click_the_taskbar():
    # the reader names a window for a read with no Pane at all
    assert U.window_bounds([group((0, 0, 1280, 600))])[0][0] == "screen work area"
    assert U.window_bounds([pane()])[0][0] == "window from the read"


# -- a room row below the fold of the chat list (master d068b7ed, Windows red) -----------------
ROW_ID = U.semantics_id("chatlist", "room-row")
LIST_X = (0, 480)                  # the list pane; the wheel acts on what lies under it


class ListSc(FakeSc):
    """The row starts at y=700..780 (centre 740, window bottom 720) and moves up
    `step` px per wheel scroll, but only when the wheel is over the list pane."""
    def __init__(self, step, extra=()):
        super().__init__([[]])
        self.step, self.extra, self.moved = step, list(extra), 0

    def gi(self, *args):
        super().gi(*args)
        if args[0] == "scroll" and LIST_X[0] <= args[1] < LIST_X[1]:
            self.moved += self.step

    def uia_nodes(self, step):
        y = 700 - self.moved
        return [pane(), *self.extra, node(ROW_ID, (20, y, 460, y + 80))]


def pick_row(nodes):
    # the FIRST row of the read (the pick over the full list, in tree order)
    for n in nodes:
        if n["id"] == ROW_ID:
            return n, None
    return None, "no row"


def test_row_below_the_fold_moves_up_with_wheel_scrolls_and_is_clicked_inside():
    sc = ListSc(step=10)
    sc.click_uia("room row", pick_row)
    assert sc.scrolls == 3 and sc.moved == 30
    assert all(g[1] < LIST_X[1] for g in sc.gi_calls)     # wheel over the list column
    assert sc.clicks and all(inside_window(p) for p in sc.clicks)


def test_row_that_never_comes_into_view_fails_with_the_true_scroll_count():
    sc = ListSc(step=0)
    with pytest.raises(S.StepFail) as e:
        sc.click_uia("room row", pick_row)
    assert sc.clicks == [] and sc.scrolls == A.REVEAL_SCROLLS
    assert f"after {A.REVEAL_SCROLLS} scrolls" in str(e.value)


def test_row_still_out_after_fewer_scrolls_reports_that_count():
    sc = ListSc(step=10)
    sc.wheel_reveal = lambda step, present, scrolls, notches, **kw: (
        S.Scenario.wheel_reveal(sc, step, present, 1, notches, **kw))
    with pytest.raises(S.StepFail) as e:
        sc.click_uia("room row", pick_row)
    assert sc.scrolls == 1 and "after 1 scrolls" in str(e.value)


def test_another_matching_node_inside_does_not_stop_the_scroll_loop():
    # locate() takes the FIRST match of the full read: the out-of-window node;
    # a filtered read would show only the inside one and stop at once
    other = node(ROW_ID, (20, 300, 460, 380))
    sc = ListSc(step=10)
    sc.uia_nodes = lambda step, base=sc.uia_nodes: (
        lambda ns: [ns[0], ns[1], other])(base(step))
    sc.click_uia("room row", pick_row)
    assert sc.scrolls == 3
    assert all(inside_window(p) for p in sc.clicks)
