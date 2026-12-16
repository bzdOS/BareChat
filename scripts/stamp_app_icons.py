#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_STAMP_APP_ICONS
# purpose: Stamp the app-icon sets and the core podspec output lists into a
#   working copy, so a build gets the current icons and the link fix without
#   committing anything under the platform trees.
# input: scripts/brand/icons/{ios,macos}/*.png (or --source DIR); a working
#   copy with ios/ and macos/ app-icon sets and their barechat_core.podspec.
# output: rc 0 after copying every PNG named by each Contents.json into the
#   matching AppIcon.appiconset, adding libbarechat_core.a to the
#   :output_files of the 'Build BareChat core' phase in both podspecs, and
#   printing the one summary line "stamped N icons"; rc 1 on
#   a missing or wrong-sized source PNG, a source PNG the Contents.json does
#   not name, or a podspec without the one expected :output_files line.
# intent: the platform trees are frozen, so the fix is applied when the build
#   starts, to the working copy only. The stamp is idempotent and writes
#   nothing outside the two app-icon sets and the two podspecs.
# sideEffects: writes PNGs under ios/.../AppIcon.appiconset and
#   macos/.../AppIcon.appiconset and edits ios/barechat_core.podspec and
#   macos/barechat_core.podspec in --worktree (nothing with --dry-run).
# END_STAMP_APP_ICONS
"""Stamps the app-icon sets and the core podspec output lists into a working copy.

Usage:
    python3 scripts/stamp_app_icons.py [--worktree DIR] [--source DIR] [--dry-run]

--worktree defaults to the checkout this script lives in; --source defaults to
scripts/brand/icons. Every PNG named by an AppIcon.appiconset/Contents.json is
copied from <source>/<ios|macos>/ into that set, and the :output_files of the
'Build BareChat core' script phase in both barechat_core.podspec files gets
$(PODS_CONFIGURATION_BUILD_DIR)/barechat_core/libbarechat_core.a. Re-running on
an already stamped copy changes nothing. --dry-run prints what would change and
writes nothing.
"""
import argparse
import json
import os
import re
import shutil
import struct
import sys

PNG_MAGIC = b"\x89PNG\r\n\x1a\n"
CORE_LIB = "$(PODS_CONFIGURATION_BUILD_DIR)/barechat_core/libbarechat_core.a"
ICON_SETS = {
    "ios": os.path.join("ios", "Runner", "Assets.xcassets", "AppIcon.appiconset"),
    "macos": os.path.join("macos", "Runner", "Assets.xcassets", "AppIcon.appiconset"),
}
PODSPECS = (
    os.path.join("ios", "barechat_core.podspec"),
    os.path.join("macos", "barechat_core.podspec"),
)
OUTPUT_FILES = re.compile(r"(:output_files\s*=>\s*\[)([^\]]*)(\])")


def fail(message):
    """Prints a stamp_app_icons prefixed message and exits with rc 1."""
    print(f"stamp_app_icons: {message}", file=sys.stderr)
    raise SystemExit(1)


def read_bytes(path):
    """Returns the file's bytes; fails with a stamp_app_icons message on an OSError."""
    try:
        with open(path, "rb") as f:
            return f.read()
    except OSError as e:
        fail(f"cannot read {path}: {e}")


def png_size(path):
    """Returns (width, height) from a PNG header; fails on a non-PNG or a short file."""
    head = read_bytes(path)[:24]
    if len(head) < 24 or head[:8] != PNG_MAGIC:
        fail(f"not a PNG: {path}")
    return struct.unpack(">II", head[16:24])


def expected_images(contents_json):
    """Returns {filename: pixel size} for the images a Contents.json names."""
    try:
        with open(contents_json, encoding="utf-8") as f:
            data = json.load(f)
    except (OSError, json.JSONDecodeError) as e:
        fail(f"cannot read {contents_json}: {e}")
    out = {}
    for image in data.get("images", []):
        name = image.get("filename")
        if not name:
            continue
        scale = int(image["scale"].rstrip("x"))
        points = float(image["size"].split("x")[0])
        out[name] = int(round(points * scale))
    return out


def stamp_icon_set(worktree, source, name, target_rel, dry_run):
    """Copies one icon set into the working copy; returns (updated, unchanged)."""
    source_dir = os.path.join(source, name)
    target_dir = os.path.join(worktree, target_rel)
    contents = os.path.join(target_dir, "Contents.json")
    if not os.path.isdir(target_dir):
        fail(f"icon set not found: {target_dir}")
    if not os.path.isdir(source_dir):
        fail(f"icon source not found: {source_dir}")
    expected = expected_images(contents)
    if not expected:
        fail(f"{contents} names no images")
    stray = sorted(
        f for f in os.listdir(source_dir)
        if f.endswith(".png") and f not in expected
    )
    if stray:
        fail(f"source PNGs not named by Contents.json: {', '.join(stray)}")
    updated = unchanged = 0
    for filename in sorted(expected):
        src = os.path.join(source_dir, filename)
        if not os.path.isfile(src):
            fail(f"missing source PNG: {src}")
        width, height = png_size(src)
        want = expected[filename]
        if (width, height) != (want, want):
            fail(f"wrong size: {src} is {width}x{height}, Contents.json wants {want}x{want}")
        dst = os.path.join(target_dir, filename)
        same = os.path.isfile(dst) and read_bytes(src) == read_bytes(dst)
        if same:
            unchanged += 1
            continue
        updated += 1
        if not dry_run:
            shutil.copyfile(src, dst)
    verb = "would update" if dry_run else "updated"
    print(f"{name}: {verb} {updated}, unchanged {unchanged} ({target_rel})")
    return updated, unchanged


def patch_podspec(worktree, rel, dry_run):
    """Adds CORE_LIB to :output_files; returns True when the file changed."""
    path = os.path.join(worktree, rel)
    try:
        with open(path, encoding="utf-8") as f:
            text = f.read()
    except OSError as e:
        fail(f"cannot read {path}: {e}")
    matches = OUTPUT_FILES.findall(text)
    if len(matches) != 1:
        fail(f"{rel}: expected exactly one :output_files array, found {len(matches)}")
    _, body, _ = matches[0]
    if "libbarechat_core.a" in body:
        print(f"{rel}: :output_files already declares libbarechat_core.a")
        return False
    new_body = body.rstrip() + (", " if body.strip() else "") + f"'{CORE_LIB}'"
    new_text = OUTPUT_FILES.sub(lambda m: m.group(1) + new_body + m.group(3), text, count=1)
    if not dry_run:
        with open(path, "w", encoding="utf-8") as f:
            f.write(new_text)
    verb = "would add" if dry_run else "added"
    print(f"{rel}: {verb} libbarechat_core.a to :output_files")
    return True


def main(argv=None):
    """Stamps every icon set and podspec; returns 0 when all of them are in place."""
    here = os.path.dirname(os.path.abspath(__file__))
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--worktree", default=os.path.dirname(here),
                        help="working copy to stamp (default: this checkout)")
    parser.add_argument("--source", default=os.path.join(here, "brand", "icons"),
                        help="icon source tree (default: scripts/brand/icons)")
    parser.add_argument("--dry-run", action="store_true", help="print, write nothing")
    args = parser.parse_args(argv)
    worktree = os.path.abspath(args.worktree)
    source = os.path.abspath(args.source)
    stamped = 0
    for name, rel in ICON_SETS.items():
        updated, unchanged = stamp_icon_set(worktree, source, name, rel, args.dry_run)
        stamped += updated + unchanged
    for rel in PODSPECS:
        patch_podspec(worktree, rel, args.dry_run)
    verb = "would stamp" if args.dry_run else "stamped"
    print(f"{verb} {stamped} icons")
    return 0


if __name__ == "__main__":
    sys.exit(main())
