# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_TEST_GUEST_PUSH_PRUNE_MODULE
# MODULE: test_guest_push_prune.py
# purpose: Test guest_push.push_tree --prune (stale guest files under the given
#   prefixes are deleted, nothing else) and that guest_build passes the
#   directories parsed from the commit's own core_source_id.cmake.
# input: none (pytest; needs git; fake guest = dict of path -> bytes)
# output: pass/fail
# sideEffects: [temporary git repositories under pytest's tmp_path]
# usedBy: [pytest]
# END_TEST_GUEST_PUSH_PRUNE_MODULE
import os
import subprocess
import sys
from types import SimpleNamespace

import pytest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import guest_agent as G  # noqa: E402
import guest_build as B  # noqa: E402
import guest_push as P  # noqa: E402

GD = "E:\\bc-gb"
CMAKE = "set(_dirs native/barechat_core native/ffi-core native/vendor)\n"
FILES = {
    "native/core_source_id.cmake": CMAKE.encode(),
    "native/barechat_core/src/lib.rs": b"fn a() {}\n",
    "native/ffi-core/ffi.rs": b"fn b() {}\n",
    "native/vendor/dep/x.rs": b"fn c() {}\n",
    "lib/main.dart": b"void main() {}\n",
}


def make_repo(root, files):
    repo = str(root)
    for p, data in files.items():
        full = os.path.join(repo, p)
        os.makedirs(os.path.dirname(full), exist_ok=True)
        with open(full, "wb") as f:
            f.write(data)
    g = ["git", "-C", repo, "-c", "user.name=t", "-c", "user.email=t@t"]
    subprocess.run(g[:3] + ["init", "-q"], check=True)
    subprocess.run(g + ["add", "-A"], check=True)
    subprocess.run(g + ["commit", "-q", "-m", "c"], check=True)
    return repo, subprocess.run(g[:3] + ["rev-parse", "HEAD"], check=True,
                                capture_output=True, text=True).stdout.strip()


def gp(rel):
    return GD + "\\" + rel.replace("/", "\\")


class FakeGuest:
    """Dict filesystem behind the guest_agent / guest_push entry points."""

    def __init__(self, monkeypatch):
        self.fs = {}
        self.undeletable = set()
        self.deleted = []
        monkeypatch.setattr(G, "guest_tmp", lambda: "E:\\tmp")
        monkeypatch.setattr(G, "guest_mkdirs", lambda *d: None)
        monkeypatch.setattr(G, "guest_write", self.write)
        monkeypatch.setattr(G, "guest_ps", self.ps)
        monkeypatch.setattr(P, "guest_hashes", self.hashes)
        monkeypatch.setattr(P, "ensure_dirs", lambda dirs: list(dirs))

    def write(self, path, blob, retries=3):
        self.fs[path] = blob

    def hashes(self, paths):
        import hashlib
        return {p: (hashlib.sha256(self.fs[p]).hexdigest()
                    if p in self.fs else None) for p in paths}

    def ps(self, script, timeout=1800):
        lst = next(l for l in script.split("'") if l.endswith(".txt"))
        lines = self.fs[lst].decode().split("\n")
        lines = [l for l in lines if l]
        if script.startswith("# prune-list"):
            hit = [p for p in self.fs
                   if any(p.startswith(d + "\\") for d in lines)]
            return 0, "\n".join(hit) + "\n"
        assert script.startswith("# prune-delete"), script
        for p in lines:
            self.deleted.append(p)
            if p not in self.undeletable:
                self.fs.pop(p, None)
        return 0, ""

    def seed_tree(self, files):
        for n, d in files.items():
            self.fs[gp(n)] = d


@pytest.fixture
def guest(monkeypatch):
    return FakeGuest(monkeypatch)


def ns(repo, commit, prune=None):
    return SimpleNamespace(repo=repo, rev=commit, guest_dir=GD, paths=[],
                           prune=prune)


PRUNE = ["native/barechat_core", "native/ffi-core", "native/vendor"]
STALE = gp("native/barechat_core/examples/repro_send.rs")


def test_stale_file_under_prefix_is_deleted_tracked_untouched(tmp_path, guest):
    repo, c = make_repo(tmp_path / "r", FILES)
    guest.seed_tree(FILES)
    guest.fs[STALE] = b"old"
    out = P.push_tree(ns(repo, c, PRUNE))
    assert out.endswith(", 1 stale removed")
    assert STALE not in guest.fs
    assert guest.deleted == [STALE]
    for n, d in FILES.items():
        assert guest.fs[gp(n)] == d


def test_stale_file_outside_prefixes_is_never_deleted(tmp_path, guest):
    repo, c = make_repo(tmp_path / "r", FILES)
    guest.seed_tree(FILES)
    other = gp("build/x.obj")
    guest.fs[other] = b"obj"
    guest.fs[gp("lib/old.dart")] = b"old"
    out = P.push_tree(ns(repo, c, PRUNE))
    assert out.endswith(", 0 stale removed")
    assert other in guest.fs and gp("lib/old.dart") in guest.fs
    assert guest.deleted == []


def test_empty_prune_deletes_nothing(tmp_path, guest):
    repo, c = make_repo(tmp_path / "r", FILES)
    guest.seed_tree(FILES)
    guest.fs[STALE] = b"old"
    out = P.push_tree(ns(repo, c, []))
    assert "stale" not in out
    assert STALE in guest.fs and guest.deleted == []
    P.push_tree(SimpleNamespace(repo=repo, rev=c, guest_dir=GD, paths=[]))
    assert STALE in guest.fs


@pytest.mark.parametrize("bad", ["", "/abs", "a/../b", "not/in/tree", "..",
                                 "native/barechat_core/src/lib.rs"])
def test_bad_prefix_is_refused_and_nothing_deleted(tmp_path, guest, bad):
    repo, c = make_repo(tmp_path / "r", FILES)
    guest.seed_tree(FILES)
    guest.fs[STALE] = b"old"
    with pytest.raises(G.GuestError):
        P.push_tree(ns(repo, c, [PRUNE[0], bad]))
    assert STALE in guest.fs and guest.deleted == []


def test_stale_file_that_survives_deletion_is_an_error(tmp_path, guest):
    repo, c = make_repo(tmp_path / "r", FILES)
    guest.seed_tree(FILES)
    guest.fs[STALE] = b"old"
    guest.undeletable.add(STALE)
    with pytest.raises(G.GuestError, match="stale file"):
        P.push_tree(ns(repo, c, PRUNE))


@pytest.mark.parametrize("cmake,want", [
    (CMAKE, PRUNE),
    ("# c\nset(_dirs native/a\n  native/b)\n", ["native/a", "native/b"]),
])
def test_guest_build_passes_dirs_parsed_from_the_commits_cmake(
        tmp_path, monkeypatch, cmake, want):
    files = dict(FILES, **{"native/core_source_id.cmake": cmake.encode()})
    repo, c = make_repo(tmp_path / "r", files)
    got = {}

    class Stop(Exception):
        pass

    def push_tree(n):
        got["prune"] = n.prune
        raise Stop()
    monkeypatch.setattr(P, "push_core", lambda n: "core")
    monkeypatch.setattr(P, "push_tree", push_tree)
    monkeypatch.setattr(B, "retry_busy", lambda f: f())
    a = B.make_parser().parse_args(
        ["--repo", repo, "--rev", c, "--core-id", "x", "--publish-dir", ""])
    with pytest.raises(Stop):
        B.run_build(a)
    assert got["prune"] == want
