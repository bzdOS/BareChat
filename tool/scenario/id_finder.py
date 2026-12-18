#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_ID_FINDER
# MODULE: id_finder.py
# purpose: The one id-first finder of a screen element over the generated semantics ids (generated/ids_g.py).
#   A node is found by its semantics id; an accessible name is only an EXPLICIT fallback, switched on by the
#   caller for a reader that exports no id (MSAA/AT-SPI), and never a hit condition on its own. A miss names
#   the id and the nodes that were on screen; it is a fact about the read, never a verdict about the app.
# input: a list of node dicts (id/rid/semantics_id, name/desc, visible, type/cls) and a semantics id or a
#   (group, key) pair resolved through the generated ids.
# output: (node, None) on a hit; (None, reason) on a miss.
# API: semantics_id(group, key) -> str; find(nodes, sid, *, name=None, msaa=False, visible_only=True);
#   room_row(nodes, room, *, msaa=False) -> (node, None)|(None, reason); screen_summary(nodes) -> str.
# usedBy: tool/scenario tests; a platform reader passes its own nodes through room_row/find.
# END_ID_FINDER
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "generated"))
import ids_g  # noqa: E402

SEMANTICS_IDS = ids_g.SEMANTICS_IDS


def semantics_id(group, key):
    """The generated id of (group, key). KeyError is deliberate: no silent default."""
    return SEMANTICS_IDS[group][key]


def _node_id(node):
    for field in ("id", "semantics_id", "rid"):
        value = node.get(field)
        if value:
            return str(value)
    return ""


def _node_name(node):
    for field in ("name", "desc"):
        value = node.get(field)
        if value:
            return str(value)
    return ""


def _node_visible(node):
    return bool(node.get("visible", True))


def _node_type(node):
    return str(node.get("type") or node.get("cls") or "")


def _id_match(node_id, sid):
    """An exact generated id, or that id as the tail of a resource-id path."""
    if not node_id:
        return False
    return node_id == sid or node_id.endswith("." + sid) or node_id.endswith("/" + sid)


def _name_match(name, want):
    """Want is the whole name or its start up to a boundary (a suffix the app adds is fine)."""
    low, needle = name.strip().lower(), want.strip().lower()
    return low == needle or any(low.startswith(needle + sep) for sep in (":", ",", " "))


def screen_summary(nodes, limit=12):
    """What was on screen: up to `limit` visible nodes as '<id>|<name>'."""
    shown = []
    for node in nodes:
        if not _node_visible(node):
            continue
        shown.append("%s|%s" % (_node_id(node) or "-", _node_name(node)[:60]))
        if len(shown) == limit:
            break
    return "[%s]" % "; ".join(shown)


def _miss(sid, name, id_hits, narrowed, fallback, nodes):
    reason = "id %s: %d hit(s)" % (sid, id_hits)
    if name is not None:
        reason += "; name /%s/: %d of them" % (name, narrowed)
    if fallback is not None:
        reason += "; MSAA name fallback: %d hit(s)" % fallback
    return None, "%s; screen: %s" % (reason, screen_summary(nodes))


def find(nodes, sid, *, name=None, msaa=False, visible_only=True):
    """Find a node by semantics id; return (node, None) or (None, reason).

    `sid` is a generated id string or a (group, key) pair. `name`, when given,
    only narrows the nodes already matched by id — it never makes a hit by itself.
    Only when the caller explicitly passes `msaa=True` (a reader with no ids) may
    a visible, id-less, non-Text/Edit node of that name be a fallback hit."""
    if isinstance(sid, (tuple, list)):
        sid = semantics_id(sid[0], sid[1])
    pool = [n for n in nodes if not visible_only or _node_visible(n)]
    id_hits = [n for n in pool if _id_match(_node_id(n), sid)]
    cand = id_hits
    if name is not None:
        cand = [n for n in cand if _name_match(_node_name(n), name)]
    if len(cand) == 1:
        return cand[0], None
    fallback = None
    if msaa and not id_hits and name is not None:
        fb = [n for n in pool if not _node_id(n) and _name_match(_node_name(n), name)
              and _node_type(n) not in ("Text", "Edit", "EditText")]
        if len(fb) == 1:
            return fb[0], None
        fallback = len(fb)
    return _miss(sid, name, len(id_hits), len(cand), fallback, nodes)


def room_row(nodes, room, *, msaa=False, visible_only=True):
    """The chat-list row of `room`, by the generated id chatlist.room-row."""
    return find(nodes, semantics_id("chatlist", "room-row"),
                name=room, msaa=msaa, visible_only=visible_only)
