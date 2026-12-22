#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_TEST_COMPARE_KCONFIGS
# MODULE: test_compare_kconfigs.py
# purpose: the "equal" verdict compares identities, not allocations: identical
#   trees are green, one changed field is red and named, a project alias with
#   another domain is the same project, task ids renumbered by another hub are
#   the same tasks - and without the normalization the alias case is red
#   (falsification: the normalization is what makes it green).
# input: none. output: pass/fail. sideEffects: temp files only.
# usedBy: [pytest]
# END_TEST_COMPARE_KCONFIGS
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import compare_kconfigs as C  # noqa: E402


def tree(directory, name, rows):
    os.makedirs(str(directory), exist_ok=True)
    path = os.path.join(str(directory), name)
    with open(path, "w", encoding="utf-8") as fh:
        for sid, value in rows:
            fh.write("%s|%s\n" % (sid, value))
    return path


def run(capsys, *directories):
    rc = C.main([str(d) for d in directories])
    return rc, capsys.readouterr().out


def test_identical_trees_are_equal(tmp_path, capsys):
    rows = [("fleet-hub.space", "Флот"), ("fleet-hub.sync", "synced")]
    one = tmp_path / "one"
    two = tmp_path / "two"
    tree(one, "tree-k1.txt", rows)
    tree(two, "tree-k4.txt", rows)
    rc, out = run(capsys, one, two)
    assert rc == 0
    assert "OK" in out


def test_two_trees_in_one_dir_are_compared(tmp_path, capsys):
    rows = [("fleet-hub.space", "Флот")]
    tree(tmp_path, "tree-k1.txt", rows)
    tree(tmp_path, "tree-k3.txt", [("fleet-hub.space", "другое")])
    rc, out = run(capsys, tmp_path)
    assert rc == 1
    assert "fleet-hub.space" in out


def test_one_changed_field_is_red_and_named(tmp_path, capsys):
    one = tmp_path / "one"
    two = tmp_path / "two"
    tree(one, "tree-k1.txt", [("fleet-hub.space", "Флот"), ("fleet-hub.sync", "synced")])
    tree(two, "tree-k3.txt", [("fleet-hub.space", "Флот"), ("fleet-hub.sync", "offline")])
    rc, out = run(capsys, one, two)
    assert rc == 1
    assert "fleet-hub.sync" in out
    assert "'synced'" in out and "'offline'" in out


def test_a_missing_row_is_red_and_named(tmp_path, capsys):
    one = tmp_path / "one"
    two = tmp_path / "two"
    tree(one, "tree-k1.txt", [("fleet-hub.space", "Флот"), ("fleet-hub.sync", "synced")])
    tree(two, "tree-k3.txt", [("fleet-hub.space", "Флот")])
    rc, out = run(capsys, one, two)
    assert rc == 1
    assert "fleet-hub.sync" in out
    assert "only in" in out


def test_project_alias_domain_is_not_an_identity(tmp_path, capsys):
    one = tmp_path / "one"
    two = tmp_path / "two"
    tree(one, "tree-k1.txt", [("fleet-hub.project-room", "alpha"),
                             ("fleet-hub.task-card", "node-1 baseline task")])
    tree(two, "tree-k3.txt", [("fleet-hub.project-room", "#proj-alpha:hubd"),
                             ("fleet-hub.task-card", "node-1 baseline task")])
    rc, out = run(capsys, one, two)
    assert rc == 0, out


def test_another_project_slug_is_red(tmp_path, capsys):
    one = tmp_path / "one"
    two = tmp_path / "two"
    tree(one, "tree-k1.txt", [("fleet-hub.project-room", "#proj-alpha:hubd")])
    tree(two, "tree-k3.txt", [("fleet-hub.project-room", "beta")])
    rc, out = run(capsys, one, two)
    assert rc == 1
    assert "fleet-hub.project-room" in out


def test_task_ids_are_allocations_not_identities(tmp_path, capsys):
    one = tmp_path / "one"
    two = tmp_path / "two"
    tree(one, "tree-k1.txt", [("fleet-hub.task-card", "node-1 baseline task"),
                             ("fleet-hub.task-status", "node-1 high")])
    tree(two, "tree-k3.txt", [("fleet-hub.task-card", "7 baseline task"),
                             ("fleet-hub.task-status", "7 high")])
    rc, out = run(capsys, one, two)
    assert rc == 0, out


def test_task_id_references_follow_the_map(tmp_path, capsys):
    one = tmp_path / "one"
    two = tmp_path / "two"
    tree(one, "tree-k1.txt", [("fleet-hub.task-thread", "node-1 + task #node-1: baseline")])
    tree(two, "tree-k3.txt", [("fleet-hub.task-thread", "9 + task #9: baseline")])
    rc, out = run(capsys, one, two)
    assert rc == 0, out


def test_an_extra_task_is_red(tmp_path, capsys):
    one = tmp_path / "one"
    two = tmp_path / "two"
    tree(one, "tree-k1.txt", [("fleet-hub.task-card", "node-1 baseline task")])
    tree(two, "tree-k3.txt", [("fleet-hub.task-card", "7 baseline task"),
                             ("fleet-hub.task-card", "8 late task")])
    rc, out = run(capsys, one, two)
    assert rc == 1
    assert "fleet-hub.task-card" in out


def test_without_normalization_the_alias_case_is_red(tmp_path, capsys, monkeypatch):
    one = tmp_path / "one"
    two = tmp_path / "two"
    tree(one, "tree-k1.txt", [("fleet-hub.project-room", "alpha")])
    tree(two, "tree-k3.txt", [("fleet-hub.project-room", "#proj-alpha:hubd")])
    monkeypatch.setattr(C, "normalize_tree", lambda rows: rows)
    rc, out = run(capsys, one, two)
    assert rc == 1
    assert "fleet-hub.project-room" in out


def test_a_dir_without_a_tree_is_a_usage_error(tmp_path, capsys):
    rc = C.main([str(tmp_path)])
    assert rc == 2
    assert "no tree" in capsys.readouterr().err


def test_no_arguments_is_usage(capsys):
    assert C.main([]) == 2
    assert "usage" in capsys.readouterr().err
