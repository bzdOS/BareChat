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
            {"id": "n-1", "text": "one", "importance": "high", "project": "p1", "assignee": "r1"},
            {"id": "n-2", "text": "two", "importance": "normal", "project": "p1", "assignee": None},
            {"project": None, "assignee": "r2"},
        ])
        assert E.store_rows(d) == sorted([
            (IDS["project-room"], "p1"),
            (IDS["agent-contact"], "r1"),
            (IDS["agent-contact"], "r2"),
            (IDS["task-card"], "n-1 one"),
            (IDS["task-card"], "n-2 two"),
            (IDS["task-status"], "n-1 high"),
            (IDS["task-status"], "n-2 normal"),
            (IDS["sync"], "offline"),
        ])


def test_task_events_of_the_core_are_folded_in_time_order():
    import tempfile
    with tempfile.TemporaryDirectory() as d:
        with open(os.path.join(d, "tasks.n1.events.jsonl"), "w", encoding="utf-8") as fh:
            for event in (
                    {"ev": "add", "id": "n1-1", "ts": "1", "t": {"id": "n1-1", "text": "one",
                                                               "importance": "normal", "project": "p1"}},
                    {"ev": "set", "id": "n1-1", "ts": "2", "patch": {"importance": "high"}}):
                fh.write(json.dumps(event) + "\n")
        rows = E.store_rows(d)
        assert (IDS["task-status"], "n1-1 high") in rows
        assert (IDS["task-status"], "n1-1 normal") not in rows
        assert (IDS["project-room"], "p1") in rows


def test_a_project_card_without_tasks_is_a_room():
    import tempfile
    with tempfile.TemporaryDirectory() as d:
        os.makedirs(os.path.join(d, "projects", "history"))
        with open(os.path.join(d, "projects", "home.md"), "w", encoding="utf-8") as fh:
            fh.write("# Home\n")
        assert (IDS["project-room"], "home") in E.store_rows(d)
        assert (IDS["project-room"], "history") not in E.store_rows(d)


def test_a_missing_store_is_an_empty_hub():
    import tempfile
    with tempfile.TemporaryDirectory() as d:
        assert E.store_rows(d) == [(IDS["sync"], "offline")]


def test_state_rows_carry_the_space_label():
    import tempfile
    with tempfile.TemporaryDirectory() as d:
        write_store(d, [{"id": "n-1", "text": "one", "project": "p1", "assignee": "r1"}])
        assert E.state_rows(d) == sorted([
            (IDS["space"], E.SPACE_NAME),
            (IDS["project-room"], "p1"),
            (IDS["agent-contact"], "r1"),
            (IDS["task-card"], "n-1 one"),
            (IDS["task-status"], "n-1 "),
            (IDS["sync"], "offline"),
        ])


def test_journal_and_queue_make_thread_board_and_steps():
    import tempfile
    with tempfile.TemporaryDirectory() as d:
        write_store(d, [{"id": "n-1", "text": "one", "importance": "normal"}])
        with open(os.path.join(d, "journal.n.jsonl"), "w", encoding="utf-8") as fh:
            fh.write('{"kind": "task", "text": "+ task #n-1: one"}\n')
            fh.write('{"kind": "decision", "text": "approved - go"}\n')
        os.mkdir(os.path.join(d, "queues"))
        with open(os.path.join(d, "queues/r.n.queue.md"), "w", encoding="utf-8") as fh:
            fh.write("\n## 2026-01-01 00:00 . from owner\nhello\n")
        rows = E.store_rows(d)
        assert (IDS["task-thread"], "n-1 + task #n-1: one") in rows
        assert (IDS["hub-board"], "approved - go") in rows
        assert (IDS["agent-step"], "hello") in rows


def test_a_sync_marker_is_the_sync_field():
    import tempfile
    with tempfile.TemporaryDirectory() as d:
        with open(os.path.join(d, ".sync-status"), "w", encoding="utf-8") as fh:
            fh.write("synced\n")
        assert (IDS["sync"], "synced") in E.store_rows(d)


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
        assert "('fleet-hub.project-room', 'late') x1" in out.split("extra in hub")[1]


# A record held twice by the store: the client view collapses it, the verdict must not.
def test_a_seeded_duplicate_reddens_the_verdict(capsys):
    import tempfile
    task = {"id": "n-1", "text": "one", "importance": "normal", "project": "p1", "assignee": "r1"}
    decision = '{"kind": "decision", "text": "approved - go"}\n'
    block = "\n## 2026-01-01 00:00 . from owner\nhello\n"
    seeds = {
        "task": (IDS["task-card"], "n-1 one"),
        "journal": (IDS["hub-board"], "approved - go"),
        "queue": (IDS["agent-step"], "hello"),
    }
    for part, row in seeds.items():
        with tempfile.TemporaryDirectory() as d:
            write_store(d, [task])
            os.mkdir(os.path.join(d, "queues"))
            with open(os.path.join(d, "journal.n.jsonl"), "w", encoding="utf-8") as fh:
                fh.write(decision)
            with open(os.path.join(d, "queues/r.n.queue.md"), "w", encoding="utf-8") as fh:
                fh.write(block)
            once = E.state_rows(d)
            write_pair(d, once, once)
            assert K.verify_config("k3", d) == 0, part
            if part == "task":
                write_store(d, [task, task])
            elif part == "journal":
                with open(os.path.join(d, "journal.n.jsonl"), "a", encoding="utf-8") as fh:
                    fh.write(decision)
            else:
                with open(os.path.join(d, "queues/r.n.queue.md"), "a", encoding="utf-8") as fh:
                    fh.write(block)
            twice = E.state_rows(d)
            assert twice.count(row) == 2, part
            # the view still shows the record once
            write_pair(d, once, twice)
            capsys.readouterr()
            assert K.verify_config("k3", d) == 1, part
            out = capsys.readouterr().out
            named = "%r x1" % (row,)
            assert "red: line count differs" in out, part
            assert "extra in tree []" in out and named in out.split("extra in hub")[1], out


# The tree side keeps what the view shows: a row the client shows twice reaches the verdict.
def test_the_tree_artefact_keeps_a_row_shown_twice():
    import tempfile

    import headless_runner as R
    rows = [(IDS["project-room"], "p1"), (IDS["project-room"], "p1")]
    drv = R.ConsoleDriver.__new__(R.ConsoleDriver)
    drv._hub_rows = lambda: list(rows)
    drv.record_all()
    with tempfile.TemporaryDirectory() as d:
        with open(R.write_tree("k3", drv.hub_rows, d), encoding="utf-8") as fh:
            assert fh.read() == "%s|p1\n%s|p1\n" % (IDS["project-room"], IDS["project-room"])
