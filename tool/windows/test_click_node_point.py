# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_TEST_CLICK_NODE_POINT
# purpose: "close the open chat" clicked 38 px below the back arrow of the
#   two-pane chat header (master fab0276b, unread_before_restart: "still open
#   after 3 back clicks"): the chat view's back control is named on several
#   nodes and the smallest box (a sliver or a wrapper at another height) won
#   by area. Fake UIA trees with the rects of the real header; a recording
#   fake sc; no guest. Also a guard: every click site of the Windows harness
#   takes its point from the chosen node's rect.
# END_TEST_CLICK_NODE_POINT
import os
import sys

import pytest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import stand_media as M  # noqa: E402
import stand_scenario as S  # noqa: E402
import uia_reader as U  # noqa: E402
from test_click_in_window import FakeSc, WINDOW, node, pane  # noqa: E402

BACK_NAME = U.arb_names("chatViewShortcutBackToRooms")[0]
# the two-pane header at 1280x720: the arrow at (444, 58), a 48 dp button
BACK_BTN = (420, 34, 468, 82)


def named(typ, name, box, i=""):
    n = node(i, box, typ)
    n["name"] = name
    n["msaa"] = True
    return n


def header_tree(extra):
    """The right pane's header: title (y 50), subtitle (y 71), the back
    Button, plus the extra duplicates Flutter exposes for the same control."""
    return [pane(),
            named("ControlType.Text", "scen-1", (520, 40, 700, 60)),
            named("ControlType.Text", "4 сообщ. · 1 ответ · 2 участника",
                  (520, 62, 760, 80)),
            *extra,
            named("ControlType.Button", BACK_NAME, BACK_BTN)]


# duplicates of the back control with the name of the button
SLIVER = named("ControlType.Group", BACK_NAME, (443, 95, 445, 97))
LOWER_WRAPPER = named("ControlType.Group", BACK_NAME, (420, 72, 468, 120))


def inside(pt, box):
    return box[0] <= pt[0] < box[2] and box[1] <= pt[1] < box[3]


@pytest.fixture(autouse=True)
def _no_sleep(monkeypatch):
    monkeypatch.setattr(S.time, "sleep", lambda s: None)


@pytest.mark.parametrize("dup", [SLIVER, LOWER_WRAPPER],
                         ids=["sliver", "lower-wrapper"])
def test_back_button_of_the_two_pane_header_is_the_clicked_node(dup):
    nodes = header_tree([dup])
    picked, why = U.back_button(nodes)
    assert why is None
    assert "Button" in picked["type"] and picked["box"] == BACK_BTN
    sc = FakeSc([nodes])
    sc.click_back("close the open chat")
    assert sc.clicks == [(444, 58)]
    assert inside(sc.clicks[0], BACK_BTN)


def test_the_old_smallest_pick_would_click_off_the_arrow():
    """Falsifier of the two tests above: the old rule (smallest box of the
    name) picks the sliver at (444, 96), 38 px under the arrow, outside it."""
    nodes = header_tree([SLIVER])
    old = U.smallest_by_name(nodes, U.arb_names("chatViewShortcutBackToRooms"),
                             "back control")[0]
    assert U.node_point(old) == (444, 96)
    assert not inside(U.node_point(old), BACK_BTN)


def test_a_lone_small_control_is_still_found():
    only = named("ControlType.Button", BACK_NAME, (10, 10, 22, 20))
    assert U.back_button([pane(), only])[0] is only


# ---- the guard: every click site lands inside the node it chose -------------

def _msg(text="hello from B"):
    return named("ControlType.Text", text, (700, 300, 900, 340))


def _sites():
    """(site name, nodes, driver(sc) -> point, chosen node)."""
    btn = named("ControlType.Button", BACK_NAME, BACK_BTN)
    other = named("ControlType.Button", "Other", (100, 600, 180, 640))
    msg = _msg()
    out = []
    out.append(("click_back", [pane(), SLIVER, btn],
                lambda sc: (sc.click_back("b"), sc.clicks[-1])[1], btn))
    out.append(("click_uia", [pane(), other],
                lambda sc: (sc.click_uia("u", lambda ns: (ns[1], None)),
                            sc.clicks[-1])[1], other))
    out.append(("click_in_window", [pane(), other],
                lambda sc: sc.click_in_window(
                    "w", lambda ns: (ns[1]["box"], None)), other))
    tl = node("chat.message-list", (500, 100, 1000, 600))
    out.append(("uia_point_in_window (peer bubble)", [pane(), tl, msg],
                lambda sc: S.Scenario.bubble_point_uia(sc, "hello from B"), msg))
    out.append(("stand_media._centre", [pane(), other],
                lambda sc: M._centre(other), other))
    out.append(("stand_media.node_centre", [pane(), btn],
                lambda sc: M.node_centre([pane(), btn], "x.y"), btn))
    return out


def test_every_click_site_clicks_inside_its_node(monkeypatch):
    seen = []
    for site, nodes, drive, chosen in _sites():
        sc = FakeSc([nodes])
        sc.bubble_point_uia = lambda text, step="peer bubble", _s=sc: \
            S.Scenario.bubble_point_uia(_s, text, step)
        if site == "stand_media.node_centre":
            monkeypatch.setattr(
                U, "unique_node_by_id", lambda ns, sid, _c=chosen: (_c, None))
        pt = drive(sc)
        assert inside(pt, chosen["box"]), (site, pt, chosen["box"])
        assert U.node_point(chosen) == pt, site
        seen.append(site)
    assert len(seen) == 6


def test_the_point_is_the_shared_function_of_the_rect():
    n = node("", (421, 35, 468, 83))
    assert U.node_point(n) == U.centre(n["box"]) == S._centre(n["box"])
    assert M._centre(n) == U.node_point(n)
