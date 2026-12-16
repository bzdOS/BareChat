# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_TEST_HUB_STATE_EXPORT
# MODULE: test_hub_state_export.py
# purpose: the store side of the K verdict: hub-<K>.tsv comes from the stored tasks,
#   independently of the client view, and the pairwise verdict is green only while
#   the two agree - an entry the store has and the view never read is red.
# input: none. output: pass/fail. sideEffects: temp files only.
# usedBy: [pytest]
# END_TEST_HUB_STATE_EXPORT
import json
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import hub_state_export as E  # noqa: E402
import verify_kconfig as K  # noqa: E402

IDS = E.HUB_IDS


def write_store(hub_dir, tasks):
    with open(os.path.join(str(hub_dir), "tasks.json"), "w", encoding="utf-8") as fh:
        json.dump({"tasks": tasks}, fh)


def write_pair(hub_dir, tree_rows, hub_rows):
    with open(os.path.join(str(hub_dir), "tree-k3.txt"), "w", encoding="utf-8") as fh:
        for key, value in tree_rows:
            fh.write("%s|%s\n" % (key, value))
    with open(os.path.join(str(hub_dir), "hub-k3.tsv"), "w", encoding="utf-8") as fh:
        for key, value in hub_rows:
            fh.write("%s\t%s\n" % (key, value))


def test_store_rows_read_the_stored_tasks():
    import tempfile
    with tempfile.TemporaryDirectory() as d:
        write_store(d, [
            {"project": "p1", "assignee": "r1"},
            {"project": "p1", "assignee": None},
            {"project": None, "assignee": "r2"},
        ])
        assert E.store_rows(d) == sorted([
            (IDS["project-room"], "p1"),
            (IDS["agent-contact"], "r1"),
            (IDS["agent-contact"], "r2"),
        ])


def test_a_missing_store_is_an_empty_hub():
    import tempfile
    with tempfile.TemporaryDirectory() as d:
        assert E.store_rows(d) == []


def test_state_rows_carry_the_space_label():
    import tempfile
    with tempfile.TemporaryDirectory() as d:
        write_store(d, [{"project": "p1", "assignee": "r1"}])
        assert E.state_rows(d) == sorted([
            (IDS["space"], E.SPACE_NAME),
            (IDS["project-room"], "p1"),
            (IDS["agent-contact"], "r1"),
        ])


def test_agreeing_producers_are_green_and_a_store_only_entry_is_red():
    import tempfile
    with tempfile.TemporaryDirectory() as d:
        write_store(d, [{"project": "p1", "assignee": "r1"}])
        hub_rows = E.state_rows(d)
        # the client read exactly what the store holds: green
        write_pair(d, [row for row in hub_rows], hub_rows)
        assert K.verify_config("k3", d) == 0
        # a task changed the catalog after the client observed it: the store has an
        # entry the tree never read, and the verdict must name it
        write_store(d, [{"project": "p1", "assignee": "r1"},
                        {"project": "late", "assignee": "late-role"}])
        write_pair(d, hub_rows, E.state_rows(d))
        assert K.verify_config("k3", d) == 1
        out = K.pair_diff(
            "".join("%s|%s\n" % r for r in hub_rows),
            "".join("%s\t%s\n" % r for r in E.state_rows(d)))
        assert "late" in out and "only hub" in out
