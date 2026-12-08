# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_TEST_UIA_READER_VIEWPORT
# purpose: uia_reader.viewport_bounds / outside_bounds: a node the tree lists
#   as on screen but lying outside the window or the chat list is reported.
# END_TEST_UIA_READER_VIEWPORT
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import uia_reader as U  # noqa: E402


def n(i, box, typ="ControlType.Pane"):
    return {"id": i, "type": typ, "name": "", "box": box, "offscreen": False}


TREE = [n("", (0, 0, 1000, 800)), n("chat.message-list", (0, 100, 1000, 700)),
        n("x", (10, 10, 20, 20))]


def test_bounds_window_and_list():
    b = U.viewport_bounds(TREE, "chat.message-list")
    assert b == [("window", (0, 0, 1000, 800)), ("chat list", (0, 100, 1000, 700))]


def test_inside_and_outside():
    b = U.viewport_bounds(TREE, "chat.message-list")
    assert U.outside_bounds((500, 300), b) is None
    assert U.outside_bounds((500, 750), b)[0] == "chat list"
    assert U.outside_bounds((500, 900), b)[0] == "window"


def test_two_lists_not_trusted():
    t = TREE + [n("chat.message-list", (0, 0, 5, 5))]
    assert [x[0] for x in U.viewport_bounds(t, "chat.message-list")] == ["window"]
