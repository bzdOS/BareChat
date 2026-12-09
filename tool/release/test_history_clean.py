# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Behaviour tests for history_clean.py on a tiny synthetic repository."""
import hashlib
import lzma
import os
import re
import subprocess
import sys

import pytest

TOOL = os.path.join(os.path.dirname(os.path.abspath(__file__)), "history_clean.py")
ENV = dict(os.environ, GIT_CONFIG_GLOBAL="/dev/null", GIT_CONFIG_SYSTEM="/dev/null",
           PYTHONDONTWRITEBYTECODE="1")
DEP = "dependabot[bot] <49699333+dependabot[bot]@users.noreply.github.com>"
ROLE = "Role Agent <agent@role.invalid>"


def git(repo, *args, ident=ROLE, inp=None):
    name, email = ident.rstrip(">").split(" <")
    env = dict(ENV, GIT_AUTHOR_NAME=name, GIT_AUTHOR_EMAIL=email,
               GIT_COMMITTER_NAME=name, GIT_COMMITTER_EMAIL=email)
    p = subprocess.run(["git", "-C", str(repo), "-c", "user.name=t", "-c", "user.email=t@t.invalid"]
                       + list(args), capture_output=True, env=env, input=inp)
    assert p.returncode == 0, p.stderr.decode()
    return p.stdout.decode()


def commit(repo, files, msg, ident=ROLE):
    for name, data in files.items():
        (repo / name).write_bytes(data)
        git(repo, "add", name)
    git(repo, "commit", "-q", "-m", msg, ident=ident)


def make_source(tmp_path, binary=b"\0\1\2 clean bytes", extra_file=None):
    repo = tmp_path / "src"
    repo.mkdir()
    git(repo, "init", "-q", "-b", "master")
    commit(repo, {"README.txt": b"hello node-1234 at 10.9.8.7\n"}, "Start node-1234")
    commit(repo, {"blob.bin": binary, "b.txt": b"plain\n"},
           "Add blob\n\nbody mentions node-1234\n\nCo-authored-by: Bot <b@x.invalid>\n"
           "CO-AUTHORED-BY: Other <o@x.invalid>\n")
    commit(repo, {"dep.txt": b"bump\n"}, "Bump a dependency", ident=DEP)
    files = {"README.txt": b"hello node-1234 at 10.9.8.7\nmore\n"}
    if extra_file:
        files.update(extra_file)
    commit(repo, files, "Final change")
    return repo, git(repo, "rev-parse", "HEAD").strip()


def write_inputs(tmp_path, patterns=("node-\\d+", "10\\.9\\.8\\.7")):
    pat = tmp_path / "patterns.txt"
    pat.write_text("# comment\n\n" + "\n".join(patterns) + "\n")
    rep = tmp_path / "replace.txt"
    rep.write_text("node-1234==>node-XXXX\nregex:10\\.\\d+\\.\\d+\\.\\d+==>10.0.0.1\n")
    return pat, rep


def run_tool(repo, tip, tmp_path, pat, rep, out=None, extra=()):
    out = out or tmp_path / "clean.git"
    p = subprocess.run([sys.executable, TOOL, "--repo", str(repo), "--tip", tip, "--out", str(out),
                        "--patterns", str(pat), "--replace", str(rep), "--keep-email", "dependabot",
                        *extra], capture_output=True, text=True, env=ENV)
    return p, out


def test_happy_path(tmp_path):
    repo, tip = make_source(tmp_path)
    pat, rep = write_inputs(tmp_path)
    p, out = run_tool(repo, tip, tmp_path, pat, rep)
    assert p.returncode == 0, p.stdout + p.stderr
    assert "FAIL" not in p.stdout
    assert p.stdout.count(" OK ") == 6
    idents = set(git(out, "log", "--all", "--format=%an <%ae>|%cn <%ce>").split())
    lines = git(out, "log", "--all", "--format=%an <%ae>|%cn <%ce>").strip().splitlines()
    assert len(lines) == 4 and idents
    owner = "Andrey Bodrov <ap.bodrov@gmail.com>"
    assert sum(1 for l in lines if "dependabot" in l) == 1
    assert all(l == owner + "|" + owner for l in lines if "dependabot" not in l)
    msgs = git(out, "log", "--all", "--format=%B")
    assert "o-authored-by" not in msgs.lower()
    assert "node-XXXX" in msgs and "node-1234" not in msgs
    readme = git(out, "show", "master:README.txt")
    assert "node-XXXX" in readme and "10.0.0.1" in readme and "10.9.8.7" not in readme
    assert git(out, "for-each-ref").count("\n") == 1          # only refs/heads/master
    rows = (tmp_path / "clean.git-sha-map.tsv").read_text().splitlines()[1:]
    assert len(rows) == 4
    old = git(repo, "rev-list", tip).split()
    assert {r.split("\t")[0] for r in rows} == set(old)
    assert git(repo, "rev-parse", "master").strip() == tip      # source untouched


def test_pattern_not_covered_fails(tmp_path):
    repo, tip = make_source(tmp_path, extra_file={"s.txt": b"has secret-word here\n"})
    pat, rep = write_inputs(tmp_path, ("node-\\d+", "secret-word"))
    p, _ = run_tool(repo, tip, tmp_path, pat, rep)
    assert p.returncode == 1
    assert "zero pattern hits" in p.stdout and "FAIL" in p.stdout
    assert "patterns line 4: 1 hit(s) in s.txt" in p.stdout
    assert "secret-word" not in p.stdout                      # matched text never printed


def test_binary_blob_hit_fails_by_path(tmp_path):
    repo, tip = make_source(tmp_path, binary=b"\0\1 node-1234 \2")
    pat, rep = write_inputs(tmp_path)
    p, _ = run_tool(repo, tip, tmp_path, pat, rep)
    assert p.returncode == 1
    assert "binary blobs with a hit" in p.stdout and "blob.bin" in p.stdout
    assert "node-1234" not in p.stdout


def test_token_inside_compressed_blob_fails(tmp_path):
    packed = lzma.compress(b"\0header\0 deploy on node-1234 \0" * 50)
    repo, tip = make_source(tmp_path, binary=packed)
    pat, rep = write_inputs(tmp_path)
    p, _ = run_tool(repo, tip, tmp_path, pat, rep)
    assert p.returncode == 1, p.stdout
    assert "blob.bin" in p.stdout and "node-1234" not in p.stdout


def test_chance_match_in_compressed_bytes_is_not_a_hit(tmp_path):
    content = b"".join(b"line %d of the clean archive\n" % i for i in range(4000))
    packed = lzma.compress(content)
    noise = next((packed[i:i + 3] for i in range(len(packed) - 3)
                  if re.fullmatch(rb"[A-Za-z]{3}", packed[i:i + 3])
                  and packed[i:i + 3] not in content), None)
    assert noise is not None, "no letter window in the compressed bytes to test with"
    repo, tip = make_source(tmp_path, binary=packed)
    pat, rep = write_inputs(tmp_path, patterns=("node-\\d+", "10\\.9\\.8\\.7", noise.decode()))
    p, _ = run_tool(repo, tip, tmp_path, pat, rep)
    assert p.returncode == 0, p.stdout


def test_pinned_upstream_blob_is_listed_not_scanned(tmp_path):
    blob = b"\0\1 upstream doc names node-1234 \2"
    repo, tip = make_source(tmp_path, binary=blob)
    pat, rep = write_inputs(tmp_path)
    up = tmp_path / "upstream.txt"
    up.write_text("# pinned\n%s https://upstream.invalid/blob.bin\n" % hashlib.sha256(blob).hexdigest())
    p, _ = run_tool(repo, tip, tmp_path, pat, rep, extra=("--upstream", str(up)))
    assert p.returncode == 0, p.stdout
    assert "pinned upstream artifacts not scanned (1): blob.bin" in p.stdout
    # one changed byte is no longer the pinned artifact: scanned and failing again
    up.write_text("%s x\n" % hashlib.sha256(blob + b"x").hexdigest())
    p, _ = run_tool(repo, tip, tmp_path, pat, rep, out=tmp_path / "c2.git", extra=("--upstream", str(up)))
    assert p.returncode == 1, p.stdout


def test_existing_out_refused(tmp_path):
    repo, tip = make_source(tmp_path)
    pat, rep = write_inputs(tmp_path)
    out = tmp_path / "exists"
    out.mkdir()
    p, _ = run_tool(repo, tip, tmp_path, pat, rep, out=out)
    assert p.returncode == 2
    assert "already exists" in p.stderr
    assert os.listdir(out) == []


def test_glob_rule_refused(tmp_path):
    repo, tip = make_source(tmp_path)
    pat, rep = write_inputs(tmp_path)
    rep.write_text("glob:*.txt==>x\n")
    p, out = run_tool(repo, tip, tmp_path, pat, rep)
    assert p.returncode == 2 and "glob:" in p.stderr
    assert not out.exists()


def test_tree_mismatch_with_master_fails(tmp_path):
    repo, tip = make_source(tmp_path)
    pat, rep = write_inputs(tmp_path)
    p, _ = run_tool(repo, tip, tmp_path, pat, rep, extra=("--master", tip + "~1"))
    assert p.returncode == 1
    assert "tree == --master tree after replace" in p.stdout
    tree_line = [l for l in p.stdout.splitlines() if l.startswith("tree ==")][0]
    assert "FAIL" in tree_line and "README.txt" in tree_line
