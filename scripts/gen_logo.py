#!/usr/bin/env python3

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_GEN_LOGO
# purpose: Render the raster logo files from the SVG sources in assets/logo/vector.
# intent: One drawing, the mark of the design system, is the source of every
#   icon the app ships. The PNG files are never drawn or converted by hand, so a
#   gradient cannot be lost on the way: the set made by hand before was a black
#   bubble on a transparent ground, and the old FluffyChat artwork stayed in the
#   places nobody looked at.
# context: usage is gen_logo.py. Needs rsvg-convert (librsvg) in PATH. Writes
#   assets/logo/img and assets/logo/mini (the sources of flutter_launcher_icons)
#   and the files that tool does not make: the Android notification icons and
#   splash, the web icons of 16, 32 and 48 px and the store icon. Then run
#   `dart run flutter_launcher_icons` for the iOS, macOS, Android, Windows and web
#   sets. test/barechat/app_icons_test.dart reads the result.
# END_GEN_LOGO

import os
import re
import shutil
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
VECTOR = os.path.join(ROOT, "assets", "logo", "vector")
ANDROID_RES = "android/app/src/main/res"

# (source svg, target png relative to the repository root, side in px)
FILES = [
    # the sources of flutter_launcher_icons (see pubspec.yaml)
    ("logo.svg", "assets/logo/img/logo.png", 1024),
    ("logo_standalone.svg", "assets/logo/img/logo_standalone.png", 1024),
    ("logo_macos.svg", "assets/logo/img/logo_macos.png", 1024),
    ("logo_background.svg", "assets/logo/img/logo_background.png", 1024),
    ("logo_foreground.svg", "assets/logo/img/logo_foreground.png", 1024),
    ("logo_mono.svg", "assets/logo/img/logo_mono.png", 1024),
    ("logo_notification.svg", "assets/logo/img/logo_notification.png", 192),
    # the picture in the About dialog of the app
    ("logo_standalone.svg", "assets/logo/mini/logo_mini.png", 500),
    ("logo_mono.svg", "assets/logo/mini/logo_mono_mini.png", 500),
    # Play Store listing
    ("logo_standalone.svg", "android/fastlane/metadata/android/en-US/images/icon.png", 512),
    # web icons that flutter_launcher_icons does not make
    ("logo_standalone.svg", "web/icons/Icon-16.png", 16),
    ("logo_standalone.svg", "web/icons/Icon-32.png", 32),
    ("logo_standalone.svg", "web/icons/Icon-48.png", 48),
]
FILES += [
    ("logo_notification.svg", f"{ANDROID_RES}/drawable-{dpi}/notifications_icon.png", px)
    for dpi, px in (("mdpi", 24), ("hdpi", 36), ("xhdpi", 48), ("xxhdpi", 72), ("xxxhdpi", 96))
]

# The launch screen of Android before 12: a square per density, the icon in the
# middle on a transparent ground (the window background is white or black).
SPLASH_PX = {"mdpi": 177, "hdpi": 265, "xhdpi": 354, "xxhdpi": 531, "xxxhdpi": 709}
SPLASH_SHARE = 0.5  # of the side


def render(svg, px):
    done = subprocess.run(
        ["rsvg-convert", "-w", str(px), "-h", str(px), "-f", "png"],
        input=svg,
        capture_output=True,
    )
    if done.returncode != 0:
        sys.exit("gen_logo.py: rsvg-convert failed: " + done.stderr.decode(errors="replace"))
    return done.stdout


def read(name):
    with open(os.path.join(VECTOR, name), "rb") as f:
        return f.read()


def drawing(name):
    """The inside of an SVG source: what is between <svg ...> and </svg>."""
    text = read(name).decode("utf-8")
    text = re.sub(r"<\?xml.*?\?>", "", text, flags=re.S)
    text = re.sub(r"<!--.*?-->", "", text, flags=re.S)
    m = re.search(r"<svg[^>]*>(.*)</svg>", text, flags=re.S)
    if not m:
        sys.exit(f"gen_logo.py: {name} has no <svg> element")
    return m.group(1)


def splash_svg():
    side = 1024 / SPLASH_SHARE
    off = (side - 1024) / 2
    return (
        f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {side:g} {side:g}">'
        f'<g transform="translate({off:g} {off:g})">{drawing("logo.svg")}</g></svg>'
    ).encode("utf-8")


def write(path, data):
    target = os.path.join(ROOT, path)
    os.makedirs(os.path.dirname(target), exist_ok=True)
    with open(target, "wb") as f:
        f.write(data)
    print(f"{path}  {len(data)} bytes")


def main():
    if shutil.which("rsvg-convert") is None:
        sys.exit("gen_logo.py: rsvg-convert (librsvg) is not in PATH")
    for svg, png, px in FILES:
        write(png, render(read(svg), px))
    splash = splash_svg()
    for dpi, px in SPLASH_PX.items():
        write(f"{ANDROID_RES}/drawable-{dpi}/splash.png", render(splash, px))


if __name__ == "__main__":
    main()
