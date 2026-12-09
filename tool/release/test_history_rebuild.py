#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_TEST_HISTORY_REBUILD_MODULE
# MODULE: test_history_rebuild.py
# purpose: Behaviour tests of history_rebuild.py on a synthetic repository
#   (root import, several fake days, a commit and its undo, draft commits, a
#   requirement series, a side-branch merge, subjects with a task id and a
#   co-author line): grouping, linear rebuilt chain, same final tree, kept
#   root, identity and dates, clean messages, and no ref created by build.
# input: pytest; git on PATH; a temp directory per test.
# output: pass/fail.
# sideEffects: git init and commits inside pytest's tmp_path only.
# usedBy: [pytest]
# END_TEST_HISTORY_REBUILD_MODULE
"""Tests for history_rebuild.py."""
import os
import subprocess
import sys

import pytest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import history_rebuild as hr  # noqa: E402

HOSTID = "plan" + "ck-2126"
MACID = "mac" + "book-pro-395"
FOREIGN = "someone@example.org"


def g(repo, *a, env=None, inp=None):
    e = dict(os.environ)
    e.update(env or {})
    return subprocess.run(["git", "-C", str(repo)] + list(a), capture_output=True, text=True,
                          env=e, input=inp, check=True).stdout


class Repo:
    def __init__(self, path):
        self.path = path
        self.n = 0
        g(path, "init", "-q", "-b", "master")
        g(path, "config", "user.name", "Someone Else")
        g(path, "config", "user.email", FOREIGN)
        g(path, "config", "commit.gpgsign", "false")

    def commit(self, subject, files, day, body="", hour=10):
        for name, text in files.items():
            full = self.path / name
            full.parent.mkdir(parents=True, exist_ok=True)
            if text is None:
                full.unlink()
            else:
                full.write_text(text)
        g(self.path, "add", "-A")
        self.n += 1
        d = "2026-03-%02dT%02d:00:00+00:00" % (day, hour)
        msg = subject + ("\n\n" + body if body else "")
        g(self.path, "commit", "-q", "--allow-empty", "-F", "-", inp=msg,
          env={"GIT_AUTHOR_DATE": d, "GIT_COMMITTER_DATE": d})


@pytest.fixture
def repo(tmp_path):
    r = Repo(tmp_path)
    r.commit("Import FluffyChat fork", {"README.md": "fork\n", "lib/a.dart": "a0\n"}, 1)
    c = 0

    def ed(subject, path, day, body=""):
        nonlocal c
        c += 1
        r.commit(subject, {path: "v%d\n" % c}, day, body, hour=8 + c % 10)

    # day 2: area core, hot file, a commit and its undo
    ed("Core: add room sync loop for " + HOSTID, "core/src/lib.rs", 2)
    ed("Core: add retry (" + MACID + ")", "core/src/lib.rs", 2,
       body="Co-Authored-By: Claude Opus <noreply@anthropic.com>")
    r.commit("Add experimental flag", {"core/flag.txt": "on\n"}, 2)
    r.commit("Revert \"Add experimental flag\"", {"core/flag.txt": None}, 2)
    ed("wip", "core/src/lib.rs", 2)
    # day 3: ui area plus a REQ series spanning two days
    ed("UI: chat header shows member count", "ui/chat.dart", 3)
    ed("REQ-CHAT-001: typing indicator model", "ui/typing.dart", 3)
    ed("typo", "ui/typing.dart", 3)
    ed("REQ-CHAT-001: typing indicator view", "tool/typing_view.py", 4)
    ed("REQ-CHAT-001: typing indicator tests", "test/typing_test.py", 4)
    # day 5: side branch merged as a unit
    g(r.path, "checkout", "-q", "-b", "side")
    ed("Side: first step of task branch", "side/one.txt", 5)
    ed("Side: second step of task branch", "side/two.txt", 5)
    g(r.path, "checkout", "-q", "master")
    ed("Docs: update roadmap", "docs/roadmap.md", 5)
    g(r.path, "merge", "-q", "--no-ff", "side", "-m", "Merge task branch side",
      env={"GIT_AUTHOR_DATE": "2026-03-05T20:00:00+00:00",
           "GIT_COMMITTER_DATE": "2026-03-05T20:00:00+00:00"})
    # days 6-9: many small edits in several areas
    for i in range(24):
        area = ["core/src/lib.rs", "ui/chat.dart", "tool/x.py", "docs/n.md"][i % 4]
        ed("Change %d in %s" % (i, area.split("/")[0]), area, 6 + i // 6)
    return r


def old_chain(repo):
    return g(repo.path, "rev-list", "--first-parent", "--reverse", "master").split()


def sets_of(repo):
    commits = hr.read_commits(str(repo.path), "master")
    return commits, hr.initial_sets(commits)


def test_plan_groups_by_meaning(repo):
    commits, sets = sets_of(repo)
    subj = lambda s: [commits[i]["subject"] for i in range(s["lo"], s["hi"] + 1)]
    # day 2 core edits, flag, undo, wip are one set: noise folds into neighbour
    core = [s for s in sets if "Core: add room sync loop" in subj(s)[0] or
            any("room sync loop" in x for x in subj(s))][0]
    assert len(subj(core)) == 5
    assert any(x.startswith("Revert") for x in subj(core))
    assert "wip" in subj(core)
    # REQ series spans two days in one set, typo folded into it
    req = [s for s in sets if any("typing indicator view" in x for x in subj(s))][0]
    assert any("typing indicator model" in x for x in subj(req))
    assert any("typing indicator tests" in x for x in subj(req))
    assert "typo" in subj(req)
    # the first-parent merge is its own unit and the side commits are not listed
    merged = [s for s in sets if any(x.startswith("Merge task branch") for x in subj(s))][0]
    assert not any("Side:" in x for x in subj(merged))
    # root is never inside a set
    assert all(s["lo"] >= 1 for s in sets)


def run_build(repo):
    before = g(repo.path, "for-each-ref")
    p = hr.plan(str(repo.path), "master", 3)
    parent = None
    out = subprocess.run([sys.executable, hr.__file__, "build", "--repo", str(repo.path),
                          "--rev", "master", "--top", "3"], capture_output=True, text=True)
    after = g(repo.path, "for-each-ref")
    assert before == after, "build must create no ref"
    sha = [l.split()[-1] for l in out.stdout.splitlines() if l.startswith("final commit:")][0]
    return sha, out, p


def test_build_chain_tree_identity_messages(repo):
    sha, out, p = run_build(repo)
    root = old_chain(repo)[0]
    chain = g(repo.path, "rev-list", "--first-parent", "--reverse", sha).split()
    assert chain[0] == root                                   # root kept as is
    assert g(repo.path, "rev-list", "--merges", sha).strip() == ""   # linear
    assert len(chain) < len(old_chain(repo))
    assert g(repo.path, "rev-parse", sha + "^{tree}") == g(repo.path, "rev-parse", "master^{tree}")
    assert subprocess.run(["git", "-C", str(repo.path), "diff", "--quiet", "master", sha]).returncode == 0
    assert "git diff --quiet master <final>" in out.stdout
    assert "last tree == head tree" in out.stdout
    # identity and dates for every rebuilt commit after the root
    sets = p["sets"]
    commits = p["commits"]
    for rc, s in zip(chain[1:], sets):
        fmt = g(repo.path, "show", "-s", "--format=%an|%ae|%cn|%ce|%aI|%cI", rc).strip()
        an, ae, cn, ce, ad, cd = fmt.split("|")
        assert (an, ae, cn, ce) == ("Andrey Bodrov", "ap.bodrov@gmail.com") * 2
        want = commits[s["hi"]]["date"]
        assert ad == want and cd == want
        # tree of the set's last original commit
        assert g(repo.path, "rev-parse", rc + "^{tree}").strip() == commits[s["hi"]]["tree"]
    # messages
    for rc in chain[1:]:
        msg = g(repo.path, "show", "-s", "--format=%B", rc)
        summary = msg.splitlines()[0]
        assert len(summary) <= 72
        assert not hr.FORBIDDEN.search(summary)
        low = msg.lower()
        for bad in ("co-authored", HOSTID, MACID, "claude", "opus", "anthropic", FOREIGN,
                    "plan" + "ck", "mac" + "book"):
            assert bad.lower() not in low, (bad, msg)


def test_undone_change_vanishes(repo):
    sha, _, _ = run_build(repo)
    chain = g(repo.path, "rev-list", "--first-parent", "--reverse", sha).split()
    # the flag file was added and removed in one set: no rebuilt commit touches it
    for rc in chain:
        files = g(repo.path, "diff-tree", "--no-commit-id", "--name-only", "-r", rc).split()
        assert "core/flag.txt" not in files


def test_plan_exit_codes_and_table(repo):
    out = subprocess.run([sys.executable, hr.__file__, "plan", "--repo", str(repo.path)],
                         capture_output=True, text=True)
    # the synthetic repo is far below 150 commits: the range check must fail
    assert out.returncode == 1
    assert "total commits in 150..400" in out.stdout
    line = [l for l in out.stdout.splitlines() if l.startswith("total commits")][0]
    assert "FAIL" in line
    assert "last tree == head tree" in out.stdout
    assert "core/src/lib.rs" in out.stdout
    ok = [l for l in out.stdout.splitlines() if l.startswith("last tree")][0]
    assert "OK" in ok


def test_range_check_passes_when_in_range(monkeypatch, repo):
    monkeypatch.setattr(hr, "MIN_TOTAL", 2)
    monkeypatch.setattr(hr, "TARGET_TOTAL", 30)
    p = hr.plan(str(repo.path), "master", 3)
    total = len(p["sets"]) + 1
    head = g(repo.path, "rev-parse", "master^{tree}").strip()
    rows, res = hr.checks(total, p["top"], p["old"], p["new"], [m[0] for m in p["msgs"]],
                          p["commits"][p["sets"][-1]["hi"]]["tree"], head)
    assert all(ok for _, ok, _ in res), res


def test_checker_falsified_both_ways():
    old = {"f": 100}
    rows, res = hr.checks(200, ["f"], old, {"f": 21}, ["Fine"], "a", "a")
    assert not res[1][1]                      # 21*5 > 100 fails
    rows, res = hr.checks(200, ["f"], old, {"f": 20}, ["Fine"], "a", "a")
    assert all(ok for _, ok, _ in res)
    for word in ("Add wip", "Fix TYPO", "Reverts it", "fixup! x"):
        _, res = hr.checks(200, ["f"], old, {"f": 1}, [word], "a", "a")
        assert not res[2][1], word
    _, res = hr.checks(200, ["f"], old, {"f": 1}, ["x"], "a", "b")
    assert not res[3][1]
    _, res = hr.checks(149, ["f"], old, {"f": 1}, ["x"], "a", "a")
    assert not res[0][1]
    _, res = hr.checks(401, ["f"], old, {"f": 1}, ["x"], "a", "a")
    assert not res[0][1]


def test_clean_text_unit():
    t = hr.clean_text("Fix thing (%s) by Claude Opus; REQ-ROOM-030 kept <%s>\nCo-Authored-By: X <a@b.c>"
                      % (HOSTID, FOREIGN))
    assert HOSTID not in t and "Claude" not in t and FOREIGN not in t
    assert "Co-Authored" not in t and "REQ-ROOM-030" in t
    assert "revert" not in hr.clean_text("Revert the change, typo and wip fixup").lower()
