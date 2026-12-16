#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_STAMP_APP_ICONS_TESTS
# purpose: Exercise scripts/stamp_app_icons.py end to end on throwaway trees.
# input: the stamp script and tool/check_1024_no_alpha.py next to this file's
#   parent directory; no flutter, no cargo, no network.
# output: unittest rc 0 when the stamp copies the sets, patches both podspecs
#   once, is idempotent, leaves unrelated files alone, and the 1024 guard
#   passes on the stamped copy; rc 1 otherwise.
# intent: the acceptance of the stamp is the guard turning green on a stamped
#   clean copy, so the test runs the real guard, not a copy of its logic.
# sideEffects: none outside temporary directories.
# END_STAMP_APP_ICONS_TESTS
"""Tests for scripts/stamp_app_icons.py.

Run: python3 scripts/test_stamp_app_icons.py
"""

from __future__ import annotations

import json
import struct
import subprocess
import sys
import tempfile
import unittest
import zlib
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
SCRIPT = REPO / "scripts" / "stamp_app_icons.py"
GUARD = REPO / "tool" / "check_1024_no_alpha.py"
CORE_LIB = "$(PODS_CONFIGURATION_BUILD_DIR)/barechat_core/libbarechat_core.a"

PODSPEC = """Pod::Spec.new do |s|
  s.name = 'barechat_core'
  s.script_phase = {{
    :name => 'Build BareChat core',
    :script => 'build',
    :input_files => ['$(BUILT_PRODUCTS_DIR)/cargokit_phony'],
    :output_files => ['$(BUILT_PRODUCTS_DIR)/cargokit_phony_out']
  }}
end
"""


def png(width: int, height: int, color_type: int = 2) -> bytes:
    """Returns a valid PNG of the given size and color type (2=RGB, 6=RGBA)."""
    channels = {2: 3, 6: 4}[color_type]
    rows = b"".join(b"\x00" + b"\x41" * (width * channels) for _ in range(height))

    def chunk(kind: bytes, data: bytes) -> bytes:
        return (struct.pack(">I", len(data)) + kind + data
                + struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF))

    ihdr = struct.pack(">IIBBBBB", width, height, 8, color_type, 0, 0, 0)
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr)
            + chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b""))


def contents(images: list[tuple[str, str, str]]) -> str:
    """Returns a Contents.json naming (filename, size, scale) images."""
    return json.dumps({"images": [
        {"filename": f, "size": s, "scale": sc, "idiom": "universal"} for f, s, sc in images
    ], "info": {"version": 1, "author": "test"}})


class StampTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.wt = self.root / "wt"
        self.src = self.root / "src"
        self.ios = self.wt / "ios" / "Runner" / "Assets.xcassets" / "AppIcon.appiconset"
        self.macos = self.wt / "macos" / "Runner" / "Assets.xcassets" / "AppIcon.appiconset"
        self.ios.mkdir(parents=True)
        self.macos.mkdir(parents=True)
        (self.ios / "Contents.json").write_text(contents([
            ("Icon-App-1024x1024@1x.png", "1024x1024", "1x"),
            ("Icon-App-60x60@2x.png", "60x60", "2x"),
        ]), encoding="utf-8")
        (self.macos / "Contents.json").write_text(contents([
            ("app_icon_16.png", "16x16", "1x"),
        ]), encoding="utf-8")
        (self.wt / "ios" / "barechat_core.podspec").write_text(PODSPEC, encoding="utf-8")
        (self.wt / "macos" / "barechat_core.podspec").write_text(PODSPEC, encoding="utf-8")
        (self.wt / "untouched.txt").write_text("keep me", encoding="utf-8")
        for name, data in (
            ("ios/Icon-App-1024x1024@1x.png", png(1024, 1024)),
            ("ios/Icon-App-60x60@2x.png", png(120, 120)),
            ("macos/app_icon_16.png", png(16, 16)),
        ):
            p = self.src / name
            p.parent.mkdir(parents=True, exist_ok=True)
            p.write_bytes(data)

    def tearDown(self):
        self.tmp.cleanup()

    def run_script(self, *extra):
        return subprocess.run(
            [sys.executable, str(SCRIPT), "--worktree", str(self.wt),
             "--source", str(self.src), *extra],
            capture_output=True, text=True, timeout=120)

    def test_stamps_sets_and_podspecs(self):
        r = self.run_script()
        self.assertEqual(r.returncode, 0, r.stderr)
        for rel in ("ios/Runner/Assets.xcassets/AppIcon.appiconset/Icon-App-1024x1024@1x.png",
                    "ios/Runner/Assets.xcassets/AppIcon.appiconset/Icon-App-60x60@2x.png",
                    "macos/Runner/Assets.xcassets/AppIcon.appiconset/app_icon_16.png"):
            src = self.src / rel.replace("Runner/Assets.xcassets/", "").replace("AppIcon.appiconset/", "")
            self.assertEqual((self.wt / rel).read_bytes(), src.read_bytes(), rel)
        for pod in ("ios/barechat_core.podspec", "macos/barechat_core.podspec"):
            text = (self.wt / pod).read_text(encoding="utf-8")
            self.assertEqual(text.count(CORE_LIB), 1, pod)
            self.assertIn(":output_files => ['$(BUILT_PRODUCTS_DIR)/cargokit_phony_out', "
                          f"'{CORE_LIB}']", text)
        self.assertEqual((self.wt / "untouched.txt").read_text(encoding="utf-8"), "keep me")

    def test_idempotent(self):
        self.assertEqual(self.run_script().returncode, 0)
        before = {p: (self.wt / p).read_bytes()
                  for p in ("ios/barechat_core.podspec", "macos/barechat_core.podspec")}
        r = self.run_script()
        self.assertEqual(r.returncode, 0, r.stderr)
        for p, data in before.items():
            self.assertEqual((self.wt / p).read_bytes(), data, p)
        self.assertIn("unchanged 2", r.stdout)
        self.assertIn("already declares libbarechat_core.a", r.stdout)

    def test_dry_run_writes_nothing(self):
        before = (self.wt / "ios" / "barechat_core.podspec").read_bytes()
        r = self.run_script("--dry-run")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual((self.wt / "ios" / "barechat_core.podspec").read_bytes(), before)
        self.assertFalse((self.ios / "Icon-App-1024x1024@1x.png").exists())
        self.assertIn("would add", r.stdout)

    def test_missing_source_png_fails(self):
        (self.src / "macos" / "app_icon_16.png").unlink()
        r = self.run_script()
        self.assertEqual(r.returncode, 1)
        self.assertIn("missing source PNG", r.stderr)

    def test_wrong_size_fails(self):
        (self.src / "ios" / "Icon-App-60x60@2x.png").write_bytes(png(121, 121))
        r = self.run_script()
        self.assertEqual(r.returncode, 1)
        self.assertIn("wrong size", r.stderr)

    def test_stray_source_png_fails(self):
        (self.src / "ios" / "typo.png").write_bytes(png(120, 120))
        r = self.run_script()
        self.assertEqual(r.returncode, 1)
        self.assertIn("not named by Contents.json", r.stderr)

    def test_podspec_without_output_files_fails(self):
        (self.wt / "macos" / "barechat_core.podspec").write_text("Pod::Spec.new do |s|\nend\n")
        r = self.run_script()
        self.assertEqual(r.returncode, 1)
        self.assertIn("expected exactly one :output_files", r.stderr)

    def test_guard_passes_on_stamped_copy(self):
        (self.wt / "tool").mkdir()
        (self.wt / "tool" / GUARD.name).write_bytes(GUARD.read_bytes())
        self.assertEqual(subprocess.run([sys.executable, str(self.wt / "tool" / GUARD.name)],
                                        capture_output=True, text=True).returncode, 1)
        self.assertEqual(self.run_script().returncode, 0)
        r = subprocess.run([sys.executable, str(self.wt / "tool" / GUARD.name)],
                           capture_output=True, text=True)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("OK:", r.stdout)

    def test_guard_catches_alpha_icon_after_stamp(self):
        (self.wt / "tool").mkdir()
        (self.wt / "tool" / GUARD.name).write_bytes(GUARD.read_bytes())
        (self.src / "ios" / "Icon-App-1024x1024@1x.png").write_bytes(png(1024, 1024, color_type=6))
        self.assertEqual(self.run_script().returncode, 0)
        r = subprocess.run([sys.executable, str(self.wt / "tool" / GUARD.name)],
                           capture_output=True, text=True)
        self.assertEqual(r.returncode, 1)
        self.assertIn("HAS ALPHA", r.stderr)


if __name__ == "__main__":
    unittest.main()
