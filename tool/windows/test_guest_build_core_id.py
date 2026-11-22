# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_TEST_GUEST_BUILD_CORE_ID_MODULE
# MODULE: test_guest_build_core_id.py
# purpose: Test how guest_build.py gets the core id: worked out from the
#   revision's sources when --core-id is absent, a missing core is refused with
#   the build command, an explicit --core-id is used as given.
# input: none (pytest; needs git and cmake)
# output: pass/fail
# sideEffects: [temporary git repositories under pytest's tmp_path]
# usedBy: [pytest]
# END_TEST_GUEST_BUILD_CORE_ID_MODULE
import hashlib
import os
import subprocess
import sys

import pytest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import guest_agent as G  # noqa: E402
import guest_build as B  # noqa: E402
import guest_push as P  # noqa: E402

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.path.join(HERE, "..", "..", "native", "core_source_id.cmake")
FILES = {
    "native/barechat_core/src/lib.rs": b"fn a() {}\n",
    "native/barechat_core/Cargo.toml": b"[package]\n",
    "native/ffi-core/ffi.rs": b"fn b() {}\n",
    "native/vendor/dep/x.rs": b"fn c() {}\n",
}


# CONTRACT: files -> the id by the documented rule, written independently of
# the cmake script: sha256 over sorted "<path> TAB <sha256 of content> LF"
def expected_id(files):
    text = "".join(f"{p}\t{hashlib.sha256(files[p]).hexdigest()}\n"
                   for p in sorted(files))
    return hashlib.sha256(text.encode()).hexdigest()


def make_repo(root, files):
    repo = str(root)
    with open(SCRIPT, "rb") as f:
        allf = dict(files, **{"native/core_source_id.cmake": f.read()})
    allf["unrelated/readme.txt"] = b"not part of the core\n"
    for p, data in allf.items():
        full = os.path.join(repo, p)
        os.makedirs(os.path.dirname(full), exist_ok=True)
        with open(full, "wb") as f:
            f.write(data)
    g = ["git", "-C", repo, "-c", "user.name=t", "-c", "user.email=t@t"]
    subprocess.run(g[:3] + ["init", "-q"], check=True)
    subprocess.run(g + ["add", "-A"], check=True)
    subprocess.run(g + ["commit", "-q", "-m", "c"], check=True)
    out = subprocess.run(g[:3] + ["rev-parse", "HEAD"], check=True,
                         capture_output=True, text=True)
    return repo, out.stdout.strip()


def args(repo, store, *extra):
    return B.make_parser().parse_args(
        ["--repo", repo, "--rev", "HEAD", "--core-store", store,
         "--publish-dir", ""] + list(extra))


class Stop(Exception):
    pass


@pytest.fixture
def seen(monkeypatch):
    got = {}

    def push_core(ns):
        got["core_id"] = ns.core_id
        raise Stop()
    monkeypatch.setattr(P, "push_core", push_core)
    return got


def test_id_matches_the_rule_on_fake_sources(tmp_path):
    repo, commit = make_repo(tmp_path / "r", FILES)
    assert B.core_source_id(repo, commit) == expected_id(FILES)


def test_id_follows_the_revision_not_the_worktree(tmp_path):
    repo, commit = make_repo(tmp_path / "r", FILES)
    with open(os.path.join(repo, "native/ffi-core/ffi.rs"), "wb") as f:
        f.write(b"changed\n")
    assert B.core_source_id(repo, commit) == expected_id(FILES)
    other = dict(FILES, **{"native/ffi-core/ffi.rs": b"changed\n"})
    assert expected_id(other) != expected_id(FILES)


def test_missing_core_names_the_build_command(tmp_path, seen):
    repo, _ = make_repo(tmp_path / "r", FILES)
    store = str(tmp_path / "store")
    with pytest.raises(G.GuestError) as e:
        B.run_build(args(repo, store))
    msg = str(e.value)
    assert expected_id(FILES) in msg
    assert "scripts/build-core.sh x86_64-pc-windows-gnu --candidate" in msg
    assert seen == {}


def test_present_core_is_pushed_under_the_worked_out_id(tmp_path, seen):
    repo, _ = make_repo(tmp_path / "r", FILES)
    store = str(tmp_path / "store")
    cid = expected_id(FILES)
    os.makedirs(os.path.join(store, "core", "x86_64-pc-windows-gnu", cid))
    with pytest.raises(Stop):
        B.run_build(args(repo, store))
    assert seen["core_id"] == cid


def test_explicit_core_id_is_used_as_given(tmp_path, seen):
    repo, _ = make_repo(tmp_path / "r", FILES)
    store = str(tmp_path / "store")
    with pytest.raises(Stop):
        B.run_build(args(repo, store, "--core-id", "override"))
    assert seen["core_id"] == "override"
