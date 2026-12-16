# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_ROOM_DETAILS_CORE_MODULE
# MODULE: room_details_core.py
# purpose: The one path that opens a room's details page from the chat header on every stand harness, and the
#   one judgement of whether the page is shown (by semantics ids of room_details.json, never by text). Pure
#   functions over lists of ids; the platform passes tap/read/settle callables.
# input: ids on screen (list of str).
# output: bool / id / reason text ('' = ok).
# END_ROOM_DETAILS_CORE_MODULE
import json
import os

HERE = os.path.dirname(os.path.abspath(__file__))
with open(os.path.join(HERE, "room_details.json"), encoding="utf-8") as _fh:
    SPEC = json.load(_fh)


def details_shown(ids):
    """True when an id that exists only on the room details page is on screen."""
    have = set(ids)
    return any(i in have for i in SPEC["details_ids"])


def opener(ids):
    """The id of the chat header control that opens the details, or None when none is on screen."""
    have = set(ids)
    for i in SPEC["opener_ids"]:
        if i in have:
            return i
    return None


def screen_summary(ids):
    """'chat|<ids>' when an id of the open chat is on screen, else 'other|<ids>' (ids sorted, at most 12)."""
    have = sorted(set(i for i in ids if i))
    kind = "chat" if any(i in SPEC["chat_ids"] for i in have) else "other"
    return "%s|%s" % (kind, ",".join(have[:12]))


# A screen with neither the opener nor the details is a transition left by the previous step, and it can
# outlast ONE bounded wait of the harness: autobuild on ad5623f3, step media_autosave_gallery, the read and
# the first settle both saw only 'content,navigationBarBackground', and the next dump was the full chat
# (the earlier 4b3b91b4 run needed one settle). The wait is the harness's own bounded settle, repeated up
# to SETTLE_ROUNDS while no opener and no details shows; nothing is tapped meanwhile, and as soon as the
# chat or the details appears the wait ends.
SETTLE_ROUNDS = 5


def open_details(tap, read_ids, settle):
    """Open the details page with ONE tap on the header opener; '' when the page is shown, else the reason.
    tap(opener_id) taps it; read_ids() -> ids on screen now; settle(pred) -> ids after waiting (the harness's
    existing bound) until pred(ids) holds. No retry of the tap: a second tap on an unknown screen could hit
    anything. The wait before the tap is repeated (SETTLE_ROUNDS) but each round is the harness's own bound:
    a transition may outlast one round, and waiting is the only safe thing on a screen that is neither the
    chat nor the details."""
    ids = read_ids()
    if details_shown(ids):
        return ""
    rounds = 0
    while opener(ids) is None and rounds < SETTLE_ROUNDS:
        ids = settle(lambda x: details_shown(x) or opener(x) is not None)
        rounds += 1
        if details_shown(ids):
            return ""
    op = opener(ids)
    if op is None:
        return "room details opener not on screen (screen: %s)" % screen_summary(ids)
    tap(op)
    ids = settle(details_shown)
    if details_shown(ids):
        return ""
    return "room details did not open after the header tap (screen: %s)" % screen_summary(ids)
