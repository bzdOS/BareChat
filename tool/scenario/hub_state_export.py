#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_MODULE_HUB_STATE_EXPORT
# MODULE: hub_state_export.py
# purpose: the hub-state producer of the K1-K4 verdict: print hub-<K>.tsv rows from the
#   hub store a fixture created (tasks.json: the projects its tasks name and the roles
#   they are assigned to), independently of the client view that writes tree-<K>.txt.
#   The client reads the hub's registries through the core; this reads the stored tasks
#   in Python - two producers that share no expression, so a view that hides, invents or
#   renames an entry turns the pair red.
# input: hub_state_export.py <hub_dir> [--out PATH]; env BC_HUB_STATE_SPACE overrides the
#   space name the design fixes (the hub store itself carries no space name).
# output: TSV rows "<semantics id>\t<value>" on stdout (or in --out), keys from the
#   schema-generated ids_g; the space row and the registry rows, sorted.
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


# START_HUB_STORE_ROWS
# contract:
#   input: hub_dir - the hub folder a fixture created.
#   output: sorted [(semantics id, value)]: one project-room row per project the stored
#     tasks name, one agent-contact row per assignee they carry. A missing store file is
#     an empty hub, not an error.
# sideEffects: reads the store file only.
def store_rows(hub_dir):
    tasks = []
    try:
        with open(os.path.join(hub_dir, "tasks.json"), encoding="utf-8") as fh:
            data = json.load(fh)
        tasks = [t for t in data.get("tasks", []) if isinstance(t, dict)]
    except (OSError, ValueError):
        tasks = []
    rows = [(HUB_IDS["project-room"], t["project"]) for t in tasks if t.get("project")]
    rows += [(HUB_IDS["agent-contact"], t["assignee"]) for t in tasks if t.get("assignee")]
    return sorted(set(rows))
# END_HUB_STORE_ROWS


def state_rows(hub_dir):
    """All rows of the hub artefact: the space label and the store's registry rows, sorted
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
