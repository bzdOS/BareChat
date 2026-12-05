"""The libwebrtc zip is taken from the old C:\\bc-store when the new E: store lacks it."""
import os
import shutil
import subprocess

import pytest

import guest_build as g

PWSH = shutil.which("pwsh")
pytestmark = pytest.mark.skipif(PWSH is None, reason="pwsh not installed")


def run(script):
    out = subprocess.run([PWSH, "-NoProfile", "-NonInteractive", "-Command", script],
                         capture_output=True, text=True, timeout=120)
    return out.stdout


def tree_zip(tree):
    return os.path.join(tree, *g.WEBRTC_ZIP.split("\\"))


def script(monkeypatch, tree, src, legacy):
    monkeypatch.setattr(g, "LEGACY_WEBRTC_ZIP", legacy)
    # guest paths are Windows-style; on Linux pwsh takes / separators
    return g.webrtc_script(tree, src).replace("\\", "/")


def test_missing_new_source_falls_back_to_legacy(tmp_path, monkeypatch):
    legacy = tmp_path / "old.zip"
    legacy.write_bytes(b"zipdata")
    tree = tmp_path / "tree"
    text = run(script(monkeypatch, str(tree), str(tmp_path / "new.zip"), str(legacy)))
    ok, why = g.parse_webrtc(text, str(tmp_path / "new.zip"))
    assert ok, (why, text)
    assert open(tree_zip(str(tree)), "rb").read() == b"zipdata"


def test_new_source_wins_over_legacy(tmp_path, monkeypatch):
    legacy = tmp_path / "old.zip"
    legacy.write_bytes(b"old")
    new = tmp_path / "new.zip"
    new.write_bytes(b"new")
    tree = tmp_path / "tree"
    ok, why = g.parse_webrtc(run(script(monkeypatch, str(tree), str(new), str(legacy))), str(new))
    assert ok, why
    assert open(tree_zip(str(tree)), "rb").read() == b"new"


def test_neither_source_is_missing(tmp_path, monkeypatch):
    tree = tmp_path / "tree"
    text = run(script(monkeypatch, str(tree), str(tmp_path / "new.zip"), str(tmp_path / "old.zip")))
    ok, why = g.parse_webrtc(text, str(tmp_path / "new.zip"))
    assert not ok and "not found" in why
