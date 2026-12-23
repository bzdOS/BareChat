#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_MODULE_HUB_STATE_EXPORT
# MODULE: hub_state_export.py
# purpose: the hub-state producer of the K1-K4 verdict: print hub-<K>.tsv rows from the
#   hub state a fixture created (tasks.json and the task events, the journal, the queue
#   files and the sync marker), independently of the client view that writes tree-<K>.txt. The client reads
#   the hub through the core; this reads the same hub state in Python with its own
#   parsers - two producers that share no expression, so a view that hides, invents or
#   renames an entry turns the pair red.
# input: hub_state_export.py <hub_dir> [--out PATH]; env BC_HUB_STATE_SPACE overrides the
#   space name the design fixes (the hub store itself carries no space name).
# output: TSV rows "<semantics id>\t<value>" on stdout (or in --out), keys from the
#   schema-generated ids_g; the space row and the store rows, sorted. A project room or an
#   agent contact is one row per name; a stored record repeated in the store stays repeated.
# sideEffects: reads the store; writes only the --out file when asked.
# END_MODULE_HUB_STATE_EXPORT
import argparse
import json
import os
import sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "generated"))
from ids_g import SEMANTICS_IDS  # noqa: E402

HUB_IDS = SEMANTICS_IDS["fleet-hub"]

# The fleet space name the design fixes (design-k1k4-1981.md И1: пространство «Флот»).
# The hub store has no space name of its own to read: this is the expected value the
# client's space label is checked against, not a second source for the registry rows.
SPACE_NAME = os.environ.get("BC_HUB_STATE_SPACE", "Флот")


def _task_events(hub_dir):
    """Events of the task mirrors (tasks.<node>.events.jsonl) of every node, oldest first."""
    events = []
    try:
        names = sorted(n for n in os.listdir(hub_dir)
                       if n.startswith("tasks.") and n.endswith(".events.jsonl"))
    except OSError:
        return events
    for name in names:
        try:
            with open(os.path.join(hub_dir, name), encoding="utf-8") as fh:
                for line in fh:
                    try:
                        e = json.loads(line)
                    except ValueError:
                        continue
                    if isinstance(e, dict):
                        events.append(e)
        except OSError:
            continue
    return sorted(events, key=lambda e: str(e.get("ts") or ""))


def _tasks(hub_dir):
    """The stored tasks: tasks.json, and for the ids it does not hold the task events folded
    in order (an "add" carries the whole task `t`, a "set" only the changed fields `patch`)."""
    try:
        with open(os.path.join(hub_dir, "tasks.json"), encoding="utf-8") as fh:
            data = json.load(fh)
        stored = [t for t in data.get("tasks", []) if isinstance(t, dict)]
    except (OSError, ValueError):
        stored = []
    held = {str(t.get("id") or "") for t in stored}
    folded = {}
    for e in _task_events(hub_dir):
        t, patch = e.get("t"), e.get("patch")
        if isinstance(t, dict) and t.get("id"):
            folded[str(t["id"])] = dict(t)
        elif isinstance(patch, dict) and str(e.get("id")) in folded:
            folded[str(e["id"])].update(patch)
    return stored + [t for tid, t in sorted(folded.items()) if tid not in held]


def _project_cards(hub_dir):
    """Slugs of the project cards (projects/<slug>.md): a project with no task yet is
    still a project of the hub (the hub's own home project is one)."""
    try:
        with os.scandir(os.path.join(hub_dir, "projects")) as entries:
            return [e.name[:-len(".md")] for e in entries
                    if e.is_file() and e.name.endswith(".md") and e.name != ".md"]
    except OSError:
        return []


def _journal(hub_dir):
    """Journal entries of the hub, oldest file first; the local-only life journal is skipped."""
    rows = []
    try:
        names = sorted(n for n in os.listdir(hub_dir)
                       if n.startswith("journal") and n.endswith(".jsonl")
                       and n != "journal.life.jsonl")
    except OSError:
        return rows
    for name in names:
        try:
            with open(os.path.join(hub_dir, name), encoding="utf-8") as fh:
                for line in fh:
                    try:
                        e = json.loads(line)
                    except ValueError:
                        continue
                    if isinstance(e, dict) and e.get("text"):
                        rows.append((str(e.get("kind") or ""), str(e["text"])))
        except OSError:
            continue
    return sorted(rows)


def _queue_texts(hub_dir):
    """The message texts of the queue files: a block starts at a `## ` header, its text is the
    non-empty lines after it, joined by newlines (the same block shape the client core parses).
    One entry per block: a repeated block is returned repeated."""
    texts = []
    qdir = os.path.join(hub_dir, "queues")
    try:
        names = sorted(os.listdir(qdir))
    except OSError:
        return []
    for name in names:
        if not name.endswith(".queue.md"):
            continue
        try:
            with open(os.path.join(qdir, name), encoding="utf-8") as fh:
                lines = fh.read().splitlines()
        except OSError:
            continue
        block = None
        for line in lines:
            if line.startswith("## "):
                if block:
                    texts.append("\n".join(block))
                block = []
            elif block is not None and line.strip():
                block.append(line)
        if block:
            texts.append("\n".join(block))
    return sorted(texts)


def _names_task(text, task_id):
    """True when text names the task as `#<id>`, a token: #n-1 matches, #n-10 does not."""
    needle = "#" + task_id
    at = text.find(needle)
    while at >= 0:
        rest = text[at + len(needle):]
        if not rest[:1].isdigit():
            return True
        at = text.find(needle, at + len(needle))
    return False


def _sync(hub_dir):
    try:
        with open(os.path.join(hub_dir, ".sync-status"), encoding="utf-8") as fh:
            text = fh.read().strip()
        return text or "offline"
    except OSError:
        return "offline"


# START_HUB_STORE_ROWS
# contract:
#   input: hub_dir - the hub folder a fixture created.
#   output: sorted [(semantics id, value)]: one project-room row per distinct project a card
#     or a stored task names, one agent-contact row per distinct assignee; then, as a multiset,
#     one task-card and one task-status row per stored task, one thread row per journal line
#     naming a task, one row per decision line and per queue block, and the sync field. A
#     record the store holds twice is two rows, so the verdict sees a view that collapses it.
#     A missing file is an empty part of the hub, not an error.
# sideEffects: reads the store, journal and queue files only.
def store_rows(hub_dir):
    tasks = _tasks(hub_dir)
    journal = _journal(hub_dir)
    # Names, not records: many tasks name the same project or assignee.
    names = {(HUB_IDS["project-room"], t["project"]) for t in tasks if t.get("project")}
    names |= {(HUB_IDS["project-room"], slug) for slug in _project_cards(hub_dir)}
    names |= {(HUB_IDS["agent-contact"], t["assignee"]) for t in tasks if t.get("assignee")}
    rows = list(names)
    for t in tasks:
        tid = str(t.get("id") or "")
        if not tid:
            continue
        rows.append((HUB_IDS["task-card"], "%s %s" % (tid, t.get("text") or "")))
        rows.append((HUB_IDS["task-status"], "%s %s" % (tid, t.get("importance") or "")))
        rows += [(HUB_IDS["task-thread"], "%s %s" % (tid, text))
                 for kind, text in journal if _names_task(text, tid)]
    rows += [(HUB_IDS["hub-board"], text) for kind, text in journal if kind == "decision"]
    rows += [(HUB_IDS["agent-step"], text) for text in _queue_texts(hub_dir)]
    rows.append((HUB_IDS["sync"], _sync(hub_dir)))
    return sorted(rows)
# END_HUB_STORE_ROWS


def state_rows(hub_dir):
    """All rows of the hub artefact: the space label and the store's rows, sorted
    like the client's tree so the pairwise verdict compares data, not write order."""
    return sorted([(HUB_IDS["space"], SPACE_NAME)] + store_rows(hub_dir))


def main(argv=None):
    ap = argparse.ArgumentParser(description="Export the K verdict's hub artefact rows.")
    ap.add_argument("hub_dir")
    ap.add_argument("--out", default=None)
    ns = ap.parse_args(argv)
    text = "".join("%s\t%s\n" % row for row in state_rows(ns.hub_dir))
    if ns.out:
        with open(ns.out, "w", encoding="utf-8") as fh:
            fh.write(text)
    else:
        sys.stdout.write(text)
    return 0


if __name__ == "__main__":
    sys.exit(main())
