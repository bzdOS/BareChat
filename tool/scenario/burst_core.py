#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_BURST_CORE
# MODULE: burst_core.py
# purpose: The message stream the chat list is loaded with, read from one place (the schema step
#   `chat-burst`), and the core-side check of the list after it: every room is listed once, shows the
#   last message the peer sent into it, and the rooms stand newest first by the server's stamps of
#   those messages. The peer sends into the rooms at once, so under load the server receives them
#   in another order than they are numbered: the numbers say nothing about which room is newer.
# API: parse_plan(value) -> {"rooms", "per_minute", "seconds"}; plan_from_schema(path) -> the same,
#   from the scenario step of the schema; check_list(state, last, stamps) -> list of problems (empty = right);
#   class BurstFail(RuntimeError)
# input: the step value "rooms=N per-minute=N seconds=N"; `state` of bc_console chat-list;
#   `last` {room id: last body sent} and `stamps` {room id: its origin_server_ts} of bc_console burst.
# usedBy: tool/scenario/headless_runner.py (ConsoleDriver.do), tool/scenario/chat_burst_load.py,
#   tool/scenario/test_burst_core.py.
# END_BURST_CORE
import xml.etree.ElementTree as ET

PLAN_KEYS = ("rooms", "per-minute", "seconds")


class BurstFail(RuntimeError):
    """The stream could not be planned, or the chat list after it is not what was sent."""


def parse_plan(value):
    got = dict(part.partition("=")[::2] for part in (value or "").split())
    if sorted(got) != sorted(PLAN_KEYS) or not all(v.isdigit() and int(v) > 0 for v in got.values()):
        raise BurstFail("chat-burst value must be 'rooms=N per-minute=N seconds=N', got %r" % value)
    return {"rooms": int(got["rooms"]), "per_minute": int(got["per-minute"]), "seconds": int(got["seconds"])}


def plan_from_schema(path):
    for step in ET.parse(path).getroot().iter():
        if step.tag.endswith("step") and step.get("action") == "chat-burst":
            return parse_plan(step.get("value"))
    raise BurstFail("no chat-burst step in %s" % path)


def check_list(state, last, stamps):
    sections = (state or {}).get("sections") or {}
    listed = [row for name in ("favourites", "active", "inactive") for row in sections.get(name) or []]
    rows = [row for row in listed if row.get("id") in last]
    ids = [row["id"] for row in rows]
    problems = ["room %s is listed %d times" % (rid, ids.count(rid)) for rid in last if ids.count(rid) != 1]
    for row in rows:
        shown = (row.get("preview") or {}).get("text")
        if shown != last[row["id"]]:
            problems.append("room %s shows %r, sent %r" % (row["id"], shown, last[row["id"]]))
    times = [stamps.get(rid) for rid in ids]
    if None in times:
        problems.append("no server stamp for %d of the rooms" % times.count(None))
    elif times != sorted(times, reverse=True):
        shown = [(int(last[rid].rsplit(" ", 1)[-1]), t - min(times)) for rid, t in zip(ids, times)]
        problems.append("rooms are not newest first, (message, ms after the oldest): %s" % shown)
    return problems
