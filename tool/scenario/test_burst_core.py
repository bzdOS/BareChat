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


def test_the_schema_stream_stays_in_the_load_band():
    plan = B.plan_from_schema(SCHEMA)
    assert plan["rooms"] == 14
    assert 300 <= plan["per_minute"] <= 600


@pytest.mark.parametrize("value", ["", "rooms=14", "rooms=14 per-minute=0 seconds=8", "rooms=a per-minute=1 seconds=1"])
def test_a_broken_plan_is_refused(value):
    with pytest.raises(B.BurstFail):
        B.parse_plan(value)


def test_a_right_list_has_no_problems():
    assert B.check_list(_state(("!b", LAST["!b"]), ("!a", LAST["!a"])), LAST) == []


@pytest.mark.parametrize("state", [
    _state(("!a", LAST["!a"]), ("!b", LAST["!b"])),  # wrong order
    _state(("!b", "burst message 7"), ("!a", LAST["!a"])),  # stale preview
    _state(("!b", LAST["!b"])),  # a room is missing
    _state(("!b", LAST["!b"]), ("!b", LAST["!b"]), ("!a", LAST["!a"])),  # listed twice
])
def test_a_wrong_list_is_named(state):
    assert B.check_list(state, LAST)
