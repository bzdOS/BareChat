# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_TEST_GUEST_RELEASE_MODULE
# MODULE: test_guest_release.py
# purpose: guest_release with guest calls replaced: ok path, sha256 mismatch,
#   existing --out.
# input: none (pytest)
# output: pass/fail
# sideEffects: none
# usedBy: [pytest]
# END_TEST_GUEST_RELEASE_MODULE
import hashlib
import os
import sys

import pytest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import guest_release as R  # noqa: E402

BLOB = b"PK-fake-zip" * 1000
SHA = "a1b2c3d4e5f6" + "0" * 28
ZIP = "C:/bc-gb/barechat-windows-x64-1.0.1.zip"


def _setup(monkeypatch, tmp_path, report=None, blob=BLOB):
    def run_build(a, info=None):
        info.update(commit=SHA, zip=ZIP,
                    zip_sha256=report or hashlib.sha256(BLOB).hexdigest())
        return True, "built"
    monkeypatch.setattr(R.B, "run_build", run_build)
    monkeypatch.setattr(R.G, "guest_read", lambda p: blob)
    return str(tmp_path / "out")


def _go(out, capsys):
    argv = ["x", "--rev", "HEAD", "--core-id", "cid", "--out", out]
    old = sys.argv
    sys.argv = argv
    try:
        with pytest.raises(SystemExit) as e:
            R.main()
    finally:
        sys.argv = old
    return e.value.code, capsys.readouterr().out.strip().splitlines()[-1]


def test_ok(monkeypatch, tmp_path, capsys):
    out = _setup(monkeypatch, tmp_path)
    code, line = _go(out, capsys)
    d = hashlib.sha256(BLOB).hexdigest()
    assert code == 0
    assert line == f"OK guest_release: sha={SHA[:12]} zip={out}/barechat-windows-x64-1.0.1.zip sha256={d}"
    assert open(f"{out}/barechat-windows-x64-1.0.1.zip", "rb").read() == BLOB
    o = open(f"{out}/ORIGIN.txt").read()
    assert f"sha={SHA[:12]}\n" in o and f"zip_sha256={d}" in o and "core_id=cid" in o and "built_utc=" in o
    assert open(f"{out}/BASE.txt").read() == f"{SHA}\ncore_id=cid\n"


def test_sha_mismatch_fails_and_writes_nothing(monkeypatch, tmp_path, capsys):
    out = _setup(monkeypatch, tmp_path, report="0" * 64)
    code, line = _go(out, capsys)
    assert code == 1 and line.startswith("FAIL guest_release:")
    assert not os.path.exists(out) and not os.path.exists(out + ".part")


def test_existing_out_refused(monkeypatch, tmp_path, capsys):
    out = _setup(monkeypatch, tmp_path)
    os.makedirs(out)
    open(f"{out}/keep", "w").write("x")
    code, line = _go(out, capsys)
    assert code == 1 and "already exists" in line
    assert os.listdir(out) == ["keep"]
