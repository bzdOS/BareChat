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
# context: usage is gen_logo.py. Needs rsvg-convert (librsvg) in PATH and
#   Pillow. Writes assets/logo/img and assets/logo/mini (the sources of
#   flutter_launcher_icons), the Android icons (launcher, adaptive layers,
#   notification, splash), the Windows icon file, the web icons and favicon and
#   the store icon. Then run `dart run flutter_launcher_icons` for the iOS and
#   macOS sets. test/barechat/app_icons_test.dart reads the result.
# END_GEN_LOGO

import io
import os
import re
import struct
import shutil
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
VECTOR = os.path.join(ROOT, "assets", "logo", "vector")
ANDROID_RES = "android/app/src/main/res"
WINDOWS_ICON = "windows/runner/resources/app_icon.ico"

# Side of the launcher icon (48 dp) and of an adaptive layer (108 dp) per density.
LAUNCHER_PX = {"mdpi": 48, "hdpi": 72, "xhdpi": 96, "xxhdpi": 144, "xxxhdpi": 192}
LAYER_PX = {"mdpi": 108, "hdpi": 162, "xhdpi": 216, "xxhdpi": 324, "xxxhdpi": 432}
# Sides Windows asks for; up to SMALL_PX the mark of logo.svg is too thin to
# read, so it is drawn larger and heavier (share of the side, stroke, node).
ICO_PX = (16, 20, 24, 32, 40, 48, 64, 128, 256)
SMALL_PX = 24
SMALL_MARK = (0.75, 2.67, 3.0)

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
    # the web: the mark of logo_standalone.svg is inside the circle a maskable
    # icon keeps, so both sets are the same drawing
    ("logo_standalone.svg", "web/icons/Icon-32.png", 32),
    ("logo_standalone.svg", "web/icons/Icon-48.png", 48),
    ("logo_standalone.svg", "web/icons/Icon-192.png", 192),
    ("logo_standalone.svg", "web/icons/Icon-512.png", 512),
    ("logo_standalone.svg", "web/icons/Icon-maskable-192.png", 192),
    ("logo_standalone.svg", "web/icons/Icon-maskable-512.png", 512),
]
# drawn with the heavier mark of a few pixels (see small_svg)
SMALL_FILES = [("web/favicon.png", 16), ("web/icons/Icon-16.png", 16)]
FILES += [
    ("logo_notification.svg", f"{ANDROID_RES}/drawable-{dpi}/notifications_icon.png", px)
    for dpi, px in (("mdpi", 24), ("hdpi", 36), ("xhdpi", 48), ("xxhdpi", 72), ("xxxhdpi", 96))
]

FILES += [
    ("logo.svg", f"{ANDROID_RES}/mipmap-{dpi}/ic_launcher.png", px)
    for dpi, px in LAUNCHER_PX.items()
]
FILES += [
    (f"logo_{layer}.svg", f"{ANDROID_RES}/drawable-{dpi}/ic_launcher_{name}.png", px)
    for layer, name in (("foreground", "foreground"), ("background", "background"), ("mono", "monochrome"))
    for dpi, px in LAYER_PX.items()
]
# Drawn by the system from their alpha alone: kept gray with alpha.
GRAY = ("/notifications_icon.png", "/ic_launcher_monochrome.png")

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


def gray(png):
    from PIL import Image

    out = io.BytesIO()
    Image.open(io.BytesIO(png)).convert("LA").save(out, "PNG", optimize=True)
    return out.getvalue()


def small_svg(name="logo.svg"):
    """A logo source with the mark drawn for a few pixels."""
    share, stroke, node = SMALL_MARK
    off = 1024 * (1 - share) / 2
    text = read(name).decode("utf-8")
    for pattern, new in (
        (r'transform="translate\([^)]*\) scale\([^)]*\)"',
         f'transform="translate({off:g} {off:g}) scale({1024 * share / 24:.6f})"'),
        (r'stroke-width="[^"]*"', f'stroke-width="{stroke}"'),
        (r' r="[^"]*"', f' r="{node}"'),
    ):
        text, found = re.subn(pattern, new, text)
        if found != 1:
            sys.exit(f"gen_logo.py: {name}: expected one {pattern}, found {found}")
    return text.encode("utf-8")


def ico():
    """The Windows icon file: one PNG per side of ICO_PX."""
    logo, small = read("logo.svg"), small_svg()
    images = [render(small if px <= SMALL_PX else logo, px) for px in ICO_PX]
    at = 6 + 16 * len(images)
    head = struct.pack("<HHH", 0, 1, len(images))
    for px, data in zip(ICO_PX, images):
        side = px % 256
        head += struct.pack("<BBBBHHII", side, side, 0, 0, 1, 32, len(data), at)
        at += len(data)
    return head + b"".join(images)


def vector_drawable(svg):
    """An Android vector with the mark of an SVG layer (one path, one node)."""
    text = read(svg).decode("utf-8")
    num = r"(-?[\d.]+)"
    move = re.search(rf'translate\({num} {num}\) scale\({num}\)', text)
    path = re.search(r'<path d="([^"]+)"', text)
    dot = re.search(rf'<circle cx="{num}" cy="{num}" r="{num}"', text)
    stroke = re.search(r'stroke-width="([^"]+)"', text)
    if not (move and path and dot and stroke):
        sys.exit(f"gen_logo.py: {svg}: the mark is not where expected")
    x, y, k = move.groups()
    cx, cy, r = (float(v) for v in dot.groups())
    circle = f"M{cx - r:g},{cy:g}a{r:g},{r:g} 0 1,0 {2 * r:g},0a{r:g},{r:g} 0 1,0 {-2 * r:g},0z"
    return f"""<?xml version="1.0" encoding="utf-8"?>
<!-- Made by scripts/gen_logo.py from assets/logo/vector/{svg}. -->
<vector xmlns:android="http://schemas.android.com/apk/res/android"
    android:width="108dp"
    android:height="108dp"
    android:viewportWidth="1024"
    android:viewportHeight="1024">
  <group
      android:translateX="{x}"
      android:translateY="{y}"
      android:scaleX="{k}"
      android:scaleY="{k}">
    <path
        android:pathData="{path.group(1)}"
        android:strokeColor="#FFFFFF"
        android:strokeWidth="{stroke.group(1)}"
        android:strokeLineCap="round"
        android:strokeLineJoin="round" />
    <path
        android:pathData="{circle}"
        android:fillColor="#FFFFFF" />
  </group>
</vector>
""".encode("utf-8")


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
        data = render(read(svg), px)
        write(png, gray(data) if png.endswith(GRAY) else data)
    for png, px in SMALL_FILES:
        write(png, render(small_svg("logo_standalone.svg"), px))
    splash = splash_svg()
    for dpi, px in SPLASH_PX.items():
        write(f"{ANDROID_RES}/drawable-{dpi}/splash.png", render(splash, px))
    for svg, name in (("logo_foreground.svg", "foreground"), ("logo_mono.svg", "monochrome")):
        write(f"{ANDROID_RES}/drawable/ic_launcher_{name}.xml", vector_drawable(svg))
    write(WINDOWS_ICON, ico())


if __name__ == "__main__":
    main()
