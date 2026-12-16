#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-or-later
# purpose: Guard the 1024x1024 app icon against an alpha channel: the store
#   rejects a large app icon with alpha ("Invalid large app icon"), and the
#   icon in the tree carried color type 4. This guard reads only the PNG
#   headers of the *1024*.png files in the iOS app-icon set (read-only; it
#   never edits ios/).
# input: ios/Runner/Assets.xcassets/AppIcon.appiconset/*1024*.png next to
#   this file's parent directory; the expected Icon-App-1024x1024@1x.png.
# output: rc 0 and one "OK: ..." line per icon when every 1024 PNG is
#   1024x1024 with color type NOT in (4, 6); rc 1 on a wrong size, an alpha
#   color type, a non-PNG, or a missing target.
# intent: a regression lock must also fail when its target disappears, not
#   only when the target is wrong, so an empty glob and a missing expected
#   file are rc 1 too.
# sideEffects: none; read-only.
import struct
import os
import sys
import glob

ICON_DIR = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "ios", "Runner", "Assets.xcassets", "AppIcon.appiconset")

def check_png_header(filepath):
    """Read PNG header and return (width, height, color_type) or None."""
    try:
        with open(filepath, 'rb') as f:
            data = f.read(26)
        if data[:8] != b'\x89PNG\r\n\x1a\n':
            return None
        width, height = struct.unpack('>II', data[16:24])
        color_type = data[25]
        return width, height, color_type
    except FileNotFoundError:
        print(f"FILE MISSING: {filepath}", file=sys.stderr)
        raise
    except Exception as e:
        print(f"ERROR reading {filepath}: {e}", file=sys.stderr)
        raise

def main():
    png_files = sorted(glob.glob(os.path.join(ICON_DIR, "*1024*.png")))
    if not png_files:
        print("No 1024 PNG icons found in", ICON_DIR, file=sys.stderr)
        sys.exit(1)

    for fp in png_files:
        result = check_png_header(fp)
        if result is None:
            print(f"NOT A PNG: {fp}", file=sys.stderr)
            sys.exit(1)
        width, height, color_type = result
        if width != 1024 or height != 1024:
            print(f"WRONG SIZE: {fp} {width}x{height}, expected 1024x1024", file=sys.stderr)
            sys.exit(1)
        if color_type in (4, 6):
            print(f"HAS ALPHA: {fp} color_type={color_type}", file=sys.stderr)
            sys.exit(1)
        print(f"OK: {fp} {width}x{height} color_type={color_type}")

    # Regression law 25.10: if the target file disappears, guard must also fail
    # Check if the expected file exists at all
    expected = os.path.join(ICON_DIR, "Icon-App-1024x1024@1x.png")
    if not os.path.exists(expected):
        print(f"TARGET MISSING: {expected} does not exist (regression lock)", file=sys.stderr)
        sys.exit(1)

    sys.exit(0)

if __name__ == "__main__":
    main()