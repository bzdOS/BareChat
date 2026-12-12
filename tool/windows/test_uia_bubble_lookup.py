# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_TEST_UIA_BUBBLE_LOOKUP_MODULE
# MODULE: test_uia_bubble_lookup.py
# purpose: uia_reader.bubble_by_text, the one lookup of a message bubble by its
#   text, finds the bubble in the timeline even when a chat-list row on the left
#   holds the same words and comes first in the tree (the run 6260f0ed defect: a
#   right click on the list row opened the room menu). GUARD: the scenario
#   source, parsed as data (ast), reaches box_by_text only through that one
#   function.
# input: none (pytest)
# output: pass/fail
# sideEffects: none
# usedBy: [pytest]
# END_TEST_UIA_BUBBLE_LOOKUP_MODULE
import ast
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import uia_reader as U  # noqa: E402

TEXT = "offline from B"
ROW = (0, 100, 300, 130)
BUBBLE = (700, 300, 1000, 360)


def n(i, name, box, typ="ControlType.Group"):
    return {"id": i, "type": typ, "name": name, "box": box, "offscreen": False}


def tree(with_bubble=True, ids=True):
    nodes = [n("", "", (0, 0, 1280, 700), "ControlType.Pane"),
             # the list row comes FIRST in the node order
             n("chatlist.room-row" if ids else "", "scen-1: " + TEXT, ROW)]
    if with_bubble:
        nodes.append(n("", TEXT, BUBBLE, "ControlType.Text"))
    nodes.append(n("chat.message-list" if ids else "", "", (420, 80, 1280, 620)))
    nodes.append(n("chat.chat-composer-field" if ids else "", "Message...",
                   (430, 630, 1270, 680), "ControlType.Edit"))
    return nodes


def test_bubble_wins_over_list_row_listed_first():
    assert U.bubble_by_text(tree(), TEXT) == (BUBBLE, None)


def test_old_whole_window_lookup_picks_the_list_row():
    """Falsifier: the removed path (box_by_text over the whole read) returns the
    row, which is why the test above fails on the old code."""
    assert U.box_by_text(tree(), TEXT)[0] == ROW


def test_text_only_in_the_list_is_a_miss_with_reason():
    box, why = U.bubble_by_text(tree(with_bubble=False), TEXT)
    assert box is None
    assert "only outside the message timeline" in why


def test_msaa_read_without_ids_uses_the_composer_edge():
    nodes = tree(ids=False)
    assert all(x["id"] == "" for x in nodes)
    assert U.bubble_by_text(nodes, TEXT) == (BUBBLE, None)


def test_msaa_real_geometry_bubble_left_of_the_input_field():
    """Guest 1280x720, MSAA (no ids): list ends x 415, composer controls at
    emoji 486, attach 538, Aa 586, input 610; B's bubble x 512..688 (centre
    600 is left of the input field, right of the emoji button)."""
    row = (0, 100, 300, 120)
    bubble = (512, 300, 688, 350)
    nodes = [n("", "", (0, 0, 1280, 700), "ControlType.Pane"),
             n("", "scen-1: " + TEXT, row),
             n("", TEXT, bubble, "ControlType.Text"),
             n("", "Emoji and stickers", (486, 640, 520, 670), "ControlType.Button"),
             n("", "Attach a file", (538, 640, 572, 670), "ControlType.Button"),
             n("", "Message...", (610, 630, 1100, 680), "ControlType.Edit")]
    assert U.bubble_by_text(nodes, TEXT) == (bubble, None)
    assert U.box_by_text(nodes, TEXT)[0] == row   # the old path: the list row


def test_no_timeline_area_is_a_miss():
    box, why = U.bubble_by_text([n("", "", (0, 0, 10, 10)), n("", TEXT, ROW)], TEXT)
    assert box is None and "no timeline area" in why


def _calls_of(path, helper):
    tree_ = ast.parse(open(path).read())
    found = []

    class V(ast.NodeVisitor):
        def __init__(self):
            self.fn = []

        def visit_FunctionDef(self, node):
            self.fn.append(node.name)
            self.generic_visit(node)
            self.fn.pop()

        def visit_Call(self, node):
            f = node.func
            nm = f.attr if isinstance(f, ast.Attribute) else getattr(f, "id", "")
            if nm == helper:
                found.append(self.fn[-1] if self.fn else "<module>")
            self.generic_visit(node)
    V().visit(tree_)
    return found


def test_guard_box_by_text_only_from_the_one_bubble_function():
    scen = os.path.join(HERE, "stand_scenario.py")
    reader = os.path.join(HERE, "uia_reader.py")
    assert _calls_of(scen, "box_by_text") == []
    assert _calls_of(scen, "peer_point_uia") == []
    assert sorted(_calls_of(reader, "box_by_text")) == ["bubble_by_text", "bubble_by_text"]
    # every bubble point of the scenario goes through the one wrapper
    assert _calls_of(scen, "bubble_by_text") == ["bubble_point_uia"]
