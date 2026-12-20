#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_MODULE_COMPARE_KCONFIGS
# MODULE: compare_kconfigs.py
# purpose: The "equal" verdict of the K1-K4 acceptance: the trees the headless
#   runner writes from the client view (tree-<K>.txt, one `semantics-id|value`
#   row per line) are compared pairwise after identity normalization. A project
#   is its canonical-alias slug (#proj-<slug>:<domain> is the same project as
#   the registry key <slug>), and a hub task id is an allocation, not an
#   identity: every hub numbers its own tasks, so ids are replaced by stable
#   placeholders in first-appearance order before the comparison.
# input: compare_kconfigs.py <tree dir> [<tree dir> ...]; every tree-*.txt in
#   every directory is one tree (what headless_runner.py already writes).
# output: exit 0 and one OK line when every pair of trees is equal; otherwise
#   the name of the first difference (tree pair, semantics field, both values)
#   on stdout and exit 1. A directory without a tree is a usage error, exit 2.
# sideEffects: none; reads tree files only.
# END_MODULE_COMPARE_KCONFIGS
import os
import re
import sys

# The fleet-hub rows whose value starts with the task id it belongs to
# (task-card "id text", task-status "id importance", task-thread "id note").
ID_ROWS = ("fleet-hub.task-card", "fleet-hub.task-status", "fleet-hub.task-thread")

# The canonical project identity is #proj-<slug>; the domain after it is the
# node's address, not the project. The registry rows carry the slug alone.
PROJECT_ALIAS = re.compile(
    r"#proj-([A-Za-z0-9][A-Za-z0-9._-]*)(?::[A-Za-z0-9][A-Za-z0-9.-]*(?::\d+)?)?")
# A hub task reference in text: #<id>. Ids end in a number, which keeps a
# markdown-style "#heading" out of the id map.
TASK_REF = re.compile(r"#([A-Za-z0-9_-]*\d[A-Za-z0-9_-]*)")
# The id at the start of an id-leading row value.
LEADING_ID = re.compile(r"^([A-Za-z0-9][A-Za-z0-9_-]*)(?=\s|$)")


# START_COMPARE_READ
# contract:
#   input: a tree file path.
#   output: [(semantics id, value)] in file order; an empty line is not a row,
#     a line without a separator is a field with an empty value.
# sideEffects: reads the file only.
def read_rows(path):
    rows = []
    with open(path, encoding="utf-8") as fh:
        for line in fh:
            line = line.rstrip("\n")
            if not line:
                continue
            sid, _, value = line.partition("|")
            rows.append((sid, value))
    return rows
# END_COMPARE_READ


# START_COMPARE_TREE_FILES
# contract:
#   input: a directory.
#   output: the sorted tree-*.txt paths it holds (the runner's tree artefact
#     names); nothing when the path is not a directory or holds no tree.
# sideEffects: reads the directory only.
def tree_files(directory):
    if not os.path.isdir(directory):
        return []
    return sorted(os.path.join(directory, name) for name in os.listdir(directory)
                  if name.startswith("tree-") and name.endswith(".txt"))
# END_COMPARE_TREE_FILES


# START_COMPARE_NORMALIZE
# contract:
#   input: [(semantics id, value)] of one tree.
#   output: the same rows with the identities normalized: #proj-<slug>:<domain>
#     becomes <slug>, and every hub task id (the leading token of an id-leading
#     row and every #<id> reference) becomes task-<n>, numbered by first
#     appearance. Two trees of the same content on hubs that allocated other
#     ids normalize to the same rows; an id map is per tree, never shared.
# sideEffects: none.
def _place(id_map, token):
    if token not in id_map:
        id_map[token] = "task-%d" % (len(id_map) + 1)
    return id_map[token]


def normalize_tree(rows):
    id_map = {}
    out = []
    for sid, value in rows:
        value = PROJECT_ALIAS.sub(lambda m: m.group(1), value)
        if sid in ID_ROWS:
            m = LEADING_ID.match(value)
            if m:
                token = m.group(1)
                value = _place(id_map, token) + value[len(token):]
        value = TASK_REF.sub(lambda m: "#" + _place(id_map, m.group(1)), value)
        out.append((sid, value))
    return out
# END_COMPARE_NORMALIZE


# START_COMPARE_DIFF
# contract:
#   input: two named normalized trees.
#   output: None when they are equal row by row, else one line naming the first
#     difference: the tree pair, the semantics field and both values (or the
#     side that has an extra row).
# sideEffects: none.
def first_diff(name_a, rows_a, name_b, rows_b):
    for i in range(max(len(rows_a), len(rows_b))):
        if i >= len(rows_a) or i >= len(rows_b):
            name, rows = (name_b, rows_b) if i >= len(rows_a) else (name_a, rows_a)
            sid, value = rows[i]
            return "%s vs %s: %s: only in %s: %r" % (
                name_a, name_b, sid, name, value)
        (sid_a, value_a), (sid_b, value_b) = rows_a[i], rows_b[i]
        if (sid_a, value_a) != (sid_b, value_b):
            field = sid_a if sid_a == sid_b else "%s|%s" % (sid_a, sid_b)
            return "%s vs %s: %s: %r != %r" % (
                name_a, name_b, field, value_a, value_b)
    return None
# END_COMPARE_DIFF


# START_COMPARE_MAIN
# contract:
#   input: N directory arguments holding tree-<K>.txt artefacts.
#   output: 2 with a usage line when a directory holds no tree; 1 with the first
#     difference; 0 with an OK line when every pair of trees is equal.
# sideEffects: none.
def compare(directories):
    trees = []
    for directory in directories:
        files = tree_files(directory)
        if not files:
            print("compare_kconfigs: no tree-*.txt in %s" % directory, file=sys.stderr)
            return 2
        for path in files:
            trees.append((path, normalize_tree(read_rows(path))))
    for i, (name_a, rows_a) in enumerate(trees):
        for name_b, rows_b in trees[i + 1:]:
            why = first_diff(name_a, rows_a, name_b, rows_b)
            if why:
                print(why)
                return 1
    print("compare_kconfigs: OK (%d tree(s) equal)" % len(trees))
    return 0


def main(argv=None):
    args = list(sys.argv[1:] if argv is None else argv)
    if not args:
        print("usage: compare_kconfigs.py <tree dir> [<tree dir> ...]", file=sys.stderr)
        return 2
    return compare(args)
# END_COMPARE_MAIN


if __name__ == "__main__":
    sys.exit(main())
