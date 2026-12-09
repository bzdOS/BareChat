# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_TEST_HISTORY_CHECK_MODULE
# MODULE: test_history_check.py
# purpose: Behaviour tests of history_check.py on a tiny throwaway repository
#   with stub check commands (reuse by subtree id, failure listing, resume,
#   timeout, --only).
# input: none (builds everything under pytest tmp_path)
# output: pytest verdict
# sideEffects: runs git and sh in tmp_path only
# usedBy: [release procedure]
# END_TEST_HISTORY_CHECK_MODULE
import os
import subprocess
import sys

import pytest

TOOL = os.path.join(os.path.dirname(os.path.abspath(__file__)), "history_check.py")
ENV = dict(os.environ, GIT_AUTHOR_NAME="t", GIT_AUTHOR_EMAIL="t@e", GIT_COMMITTER_NAME="t",
           GIT_COMMITTER_EMAIL="t@e")


def git(repo, *a):
    return subprocess.run(["git", "-C", str(repo), *a], check=True, capture_output=True,
                          text=True, env=ENV).stdout.strip()


def commit(repo, msg, files):
    for path, content in files.items():
        p = repo / path
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_text(content)
    git(repo, "add", "-A")
    git(repo, "commit", "-q", "-m", msg)
    return git(repo, "rev-parse", "HEAD")


@pytest.fixture
def chain(tmp_path):
    repo = tmp_path / "clone"
    repo.mkdir()
    git(repo, "init", "-q")
    shas = [
        commit(repo, "c0 base", {"native/barechat_core/a.rs": "0", "lib/a.dart": "0", "pubspec.yaml": "n"}),
        commit(repo, "c1 lib only", {"lib/a.dart": "1"}),
        commit(repo, "c2 core change", {"native/barechat_core/a.rs": "2"}),
        commit(repo, "c3 docs", {"README": "x"}),
        commit(repo, "c4 lib again", {"lib/a.dart": "4"}),
    ]
    return tmp_path, repo, shas


def run(tmp, repo, shas, *extra, counter="cnt"):
    cnt = tmp / counter
    args = [sys.executable, TOOL, "--clone", str(repo), "--tip", shas[-1],
            "--results", str(tmp / "res.tsv"),
            "--cargo-cmd", "sh -c 'echo c >> %s.cargo; test ! -f BROKEN'" % cnt,
            "--analyze-cmd", "sh -c 'echo a >> %s.an; test ! -f lib/BROKEN'" % cnt,
            "--pub-cmd", "true", *extra]
    p = subprocess.run(args, capture_output=True, text=True)
    return p


def count(tmp, kind, counter="cnt"):
    f = tmp / ("%s.%s" % (counter, kind))
    return len(f.read_text().split()) if f.exists() else 0


def rows(tmp):
    out = []
    for line in (tmp / "res.tsv").read_text().splitlines()[1:]:
        out.append(line.split("\t"))
    return out


def test_all_clean_reuses_unchanged_subtrees(chain):
    tmp, repo, shas = chain
    p = run(tmp, repo, shas)
    assert p.returncode == 0, p.stdout + p.stderr
    # cargo dir changes at c0 and c2 only; analyze inputs change at c0,c1,c4 (c2,c3 reuse)
    assert count(tmp, "cargo") == 2
    assert count(tmp, "an") == 3
    cargo = {r[0]: r for r in rows(tmp) if r[2] == "cargo"}
    assert [cargo[s][4] for s in shas] == [
        "ran", "reused:" + shas[0][:12], "ran", "reused:" + shas[2][:12], "reused:" + shas[2][:12]]
    assert all(r[3] == "ok" for r in rows(tmp))


def test_broken_commit_fails_and_is_listed(chain):
    tmp, repo, shas = chain
    repo2 = repo
    # rebuild the chain with a broken core at c2
    git(repo2, "checkout", "-q", "--detach", shas[1])
    b = commit(repo2, "c2 broken core", {"native/barechat_core/BROKEN": "x"})
    git(repo2, "checkout", "-q", "--detach", b)
    p = run(tmp, repo, [shas[0], shas[1], b])
    assert p.returncode == 1, p.stdout + p.stderr
    bad = [r for r in rows(tmp) if r[2] == "cargo" and r[3] == "fail"]
    assert [r[0] for r in bad] == [b]
    assert "c2 broken core" in p.stdout and b[:12] in p.stdout


def test_resume_does_not_rerun(chain):
    tmp, repo, shas = chain
    p = run(tmp, repo, shas, "--limit", "2")
    assert p.returncode == 0, p.stdout + p.stderr
    assert (count(tmp, "cargo"), count(tmp, "an")) == (1, 2)
    first = len(rows(tmp))
    p = run(tmp, repo, shas)
    assert p.returncode == 0, p.stdout + p.stderr
    # only c2 (core) and c4 (lib) are new work; c0, c1 were not rerun
    assert (count(tmp, "cargo"), count(tmp, "an")) == (2, 3)
    assert len(rows(tmp)) == 10 and first == 4
    assert len({(r[0], r[2]) for r in rows(tmp)}) == 10


def test_timeout_is_fail_with_reason(chain):
    tmp, repo, shas = chain
    p = run(tmp, repo, shas, "--only", "cargo", "--limit", "1", "--cargo-cmd", "sleep 5",
            "--timeout", "1")
    assert p.returncode == 1, p.stdout + p.stderr
    r = rows(tmp)
    assert len(r) == 1 and r[0][3] == "fail"
    assert "timeout" in p.stdout
    log = (tmp / "res.tsv.d" / (shas[0][:12] + "-cargo.log")).read_text()
    assert "reason: timeout" in log


def test_only_analyze_writes_no_cargo_rows(chain):
    tmp, repo, shas = chain
    p = run(tmp, repo, shas, "--only", "analyze")
    assert p.returncode == 0, p.stdout + p.stderr
    assert rows(tmp) and all(r[2] == "analyze" for r in rows(tmp))
    assert count(tmp, "cargo") == 0
