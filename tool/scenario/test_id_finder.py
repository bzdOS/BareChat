#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
"""id_finder: one id-first element finder; name is an explicit MSAA fallback only."""
import os
import sys

import pytest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import id_finder as F  # noqa: E402

ROW = F.semantics_id("chatlist", "room-row")


def node(name, nid=ROW, kind="Button", visible=True, **extra):
    n = {"id": nid, "name": name, "type": kind, "visible": visible, "box": (0, 100, 400, 160)}
    n.update(extra)
    return n


def test_id_comes_from_the_generated_schema():
    assert ROW == "chatlist.room-row"
    with pytest.raises(KeyError):
        F.semantics_id("chatlist", "no-such-id")


def test_room_row_with_a_suffixed_name_is_found_by_id():
    # The 1a22fe33 break: a test that looked the row up by its exact name missed once the app
    # appended a hint to the accessible name. The id is unchanged, so id-first still finds it —
    # the name is not a hit condition on the id path.
    named = "scen-18071535. Открыть чат"  # the tooltip suffix that broke the exact-name lookup
    nodes = [node(named), node("SCEN-1", nid="other"), node("SCEN-2 header", nid="", kind="Text")]
    assert [n for n in nodes if n["name"] == "scen-18071535"] == []  # exact-name lookup is what broke
    hit, why = F.room_row(nodes, "scen-18071535")
    assert why is None and hit is nodes[0]


def test_name_is_never_a_hit_condition_on_the_id_path():
    # One id hit wins even when the name no longer matches at all.
    row = node("a tooltip-changed name")
    hit, why = F.room_row([row], "SCEN-2")
    assert why is None and hit is row
    # Several id hits are reported, not guessed by name.
    nodes = [node("SCEN-1: a"), node("SCEN-2: b")]
    hit, why = F.room_row(nodes, "SCEN-2")
    assert hit is None and "id chatlist.room-row: 2 hit(s)" in why


def test_a_node_without_id_is_a_miss_that_names_the_id_and_the_screen():
    nodes = [node("SCEN-2: b", nid="", kind="Group")]
    hit, why = F.room_row(nodes, "SCEN-2")
    assert hit is None
    assert "id chatlist.room-row: 0 hit(s)" in why
    assert "SCEN-2: b" in why and "screen:" in why


def test_msaa_name_fallback_is_explicit_and_skips_text_nodes():
    row = node("SCEN-2: b", nid="", kind="Group")
    hit, why = F.room_row([row], "SCEN-2", msaa=True)
    assert why is None and hit is row
    header = node("SCEN-2", nid="", kind="Text")
    assert F.room_row([header], "SCEN-2", msaa=True)[0] is None


def test_resource_id_tail_matches_the_generated_id():
    row = node("SCEN-2: b", nid="com.example:id/chatlist.room-row")
    assert F.room_row([row], "SCEN-2")[0] is row


def test_ambiguous_id_hits_are_reported_not_guessed():
    nodes = [node("SCEN-2: a"), node("SCEN-2: b")]
    hit, why = F.room_row(nodes, "SCEN-2")
    assert hit is None and "id chatlist.room-row: 2 hit(s)" in why


def test_miss_is_a_fact_about_the_read_not_a_verdict_on_the_app():
    hit, why = F.room_row([node("unrelated", nid="", kind="Group")], "SCEN-2")
    assert hit is None and why.startswith("id chatlist.room-row:")
    assert "screen: [-|unrelated]" in why
