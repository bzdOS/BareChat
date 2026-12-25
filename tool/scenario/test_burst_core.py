# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# The stream plan comes from the schema and the list check after it tells a right list from a wrong one.
import os

import pytest

import burst_core as B

SCHEMA = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "schema", "barechat.xml")


def _state(*rows):
    return {"sections": {"active": [{"id": rid, "preview": {"text": text}} for rid, text in rows]}}


LAST = {"!a": "burst message 8", "!b": "burst message 9"}
STAMPS = {"!a": 1000, "!b": 2000}


def test_the_schema_stream_stays_in_the_load_band():
    plan = B.plan_from_schema(SCHEMA)
    assert plan["rooms"] == 14
    assert 300 <= plan["per_minute"] <= 600


@pytest.mark.parametrize("value", ["", "rooms=14", "rooms=14 per-minute=0 seconds=8", "rooms=a per-minute=1 seconds=1"])
def test_a_broken_plan_is_refused(value):
    with pytest.raises(B.BurstFail):
        B.parse_plan(value)


def test_a_right_list_has_no_problems():
    assert B.check_list(_state(("!b", LAST["!b"]), ("!a", LAST["!a"])), LAST, STAMPS) == []


def test_the_server_stamps_order_the_rooms_not_the_numbers():
    # taken from a red run under load: message 48 reached the server before message 46
    last = {"!x": "burst message 46", "!y": "burst message 47", "!z": "burst message 48"}
    stamps = {"!x": 443, "!y": 266, "!z": 108}
    state = _state(*[(rid, last[rid]) for rid in ("!x", "!y", "!z")])
    assert B.check_list(state, last, stamps) == []
    by_number = _state(*[(rid, last[rid]) for rid in ("!z", "!y", "!x")])
    assert B.check_list(by_number, last, stamps)


def test_a_room_without_a_server_stamp_is_named():
    state = _state(("!b", LAST["!b"]), ("!a", LAST["!a"]))
    assert B.check_list(state, LAST, {"!b": 2000, "!a": None})


@pytest.mark.parametrize("state", [
    _state(("!a", LAST["!a"]), ("!b", LAST["!b"])),  # wrong order
    _state(("!b", "burst message 7"), ("!a", LAST["!a"])),  # stale preview
    _state(("!b", LAST["!b"])),  # a room is missing
    _state(("!b", LAST["!b"]), ("!b", LAST["!b"]), ("!a", LAST["!a"])),  # listed twice
])
def test_a_wrong_list_is_named(state):
    assert B.check_list(state, LAST, STAMPS)
