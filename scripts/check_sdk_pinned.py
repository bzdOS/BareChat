#!/usr/bin/env python3

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Verify the platform SDK levels are PINNED, and consistent across configs.

Decision D7, 2026-08-26: Android compileSdk/minSdk/targetSdk and the iOS/macOS
deployment targets are explicit numbers in this repository, not values inherited
from whatever Flutter SDK happens to be installed.

Why pinning matters more than the numbers
-----------------------------------------
`minSdk = flutter.minSdkVersion` reads as a sensible default and is a liability
for a shipping app: a Flutter upgrade then moves the app's Play-compliance
target and — the part that actually bites — silently changes which OS behaviours
apply. This project already carries one instance of exactly that. See
`lib/config/themes.dart`'s REQ-THEME-028 comment: at targetSdk 36 Android draws
edge-to-edge unconditionally, which quietly voids the colour half of that
requirement on Android 16. Nobody chose that; it arrived with a toolchain bump.

So a toolchain upgrade must be its own reviewed decision, and this checker is
what makes drifting back to `flutter.*` fail loudly instead of silently.

Why these particular numbers
----------------------------
minSdk 24 (Android 7.0) is not a preference — it is the floor the dependency set
imposes. Eight bundled plugins declare minSdk 24 themselves: video_player_android,
url_launcher_android, shared_preferences_android, local_auth_android,
image_picker_android, flutter_local_notifications, app_links and
flutter_plugin_android_lifecycle. Going lower is impossible without dropping
plugins; going higher would drop devices for no capability this app needs today.

iOS 16.0 across every build configuration. Before this was enforced, the Xcode
project carried BOTH 15.0 and 15.6 — three configurations each, with 15.6
landing in `Profile` — so behaviour depended on which configuration you built.
A minor version as a floor also excludes 15.0–15.5 users for no reason.

The floor was 15.0 under D7 of 2026-08-26 and is 16.0 since the first iOS build
under Flutter's Swift Package Manager integration (amendment of 2026-11-24). The
cause is the vendored `third_party/flutter_onnxruntime`: its Package.swift and
its podspec both declare iOS 16.0, and Xcode refuses to build a 15.0 target that
depends on it ("The package product 'flutter-onnxruntime' requires minimum
platform version 16.0 for the iOS platform, but this target supports 15.0").
Going back to 15.0 therefore means dropping or downgrading that plugin, which is
a feature decision and not a number to edit. 15.0 users are lost; the rest of
the rule — one number, every configuration, Podfile and project in agreement —
is unchanged.

Usage: python3 scripts/check_sdk_pinned.py
Exit 0 = pinned and consistent. Exit 1 = inherited or inconsistent.
"""
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
GRADLE = os.path.join(ROOT, 'android/app/build.gradle.kts')
IOS_PROJ = os.path.join(ROOT, 'ios/Runner.xcodeproj/project.pbxproj')
IOS_PODFILE = os.path.join(ROOT, 'ios/Podfile')
MACOS_PROJ = os.path.join(ROOT, 'macos/Runner.xcodeproj/project.pbxproj')

EXPECTED_ANDROID = {'compileSdk': 36, 'minSdk': 24, 'targetSdk': 36}
EXPECTED_IOS = '16.0'


def read(path: str):
    try:
        with open(path) as fh:
            return fh.read()
    except OSError as err:
        return None if err else None


def check_android(problems: list) -> None:
    text = read(GRADLE)
    if text is None:
        problems.append(f'cannot read {os.path.relpath(GRADLE, ROOT)}')
        return
    for key, want in EXPECTED_ANDROID.items():
        # `minSdk` is a prefix of nothing else here, but `compileSdk` must not
        # match `compileSdkPreview`; anchor on the assignment.
        inherited = re.search(rf'\b{key}\s*=\s*flutter\.', text)
        if inherited:
            problems.append(
                f'{key} is inherited from `flutter.*` — pin it to {want}. '
                f'A Flutter upgrade would otherwise move it silently.')
            continue
        m = re.search(rf'\b{key}\s*=\s*(\d+)', text)
        if not m:
            problems.append(f'{key} not found as an explicit number in '
                            f'{os.path.relpath(GRADLE, ROOT)}')
        elif int(m.group(1)) != want:
            problems.append(
                f'{key} is {m.group(1)}, expected {want}. If this is a '
                f'deliberate change, update EXPECTED_ANDROID here and record '
                f'the reasoning in ROADMAP.md under D7 — do not just edit one '
                f'side.')


def check_apple(problems: list) -> None:
    proj = read(IOS_PROJ)
    if proj is None:
        problems.append(f'cannot read {os.path.relpath(IOS_PROJ, ROOT)}')
    else:
        found = set(re.findall(r'IPHONEOS_DEPLOYMENT_TARGET = ([\d.]+);', proj))
        if not found:
            problems.append('no IPHONEOS_DEPLOYMENT_TARGET found at all — the '
                            'project format probably changed; failing loudly '
                            'rather than reporting a vacuous pass.')
        elif found != {EXPECTED_IOS}:
            problems.append(
                f'iOS deployment target is not uniform: {sorted(found)}. Every '
                f'build configuration must be {EXPECTED_IOS}; a mix means the '
                f'floor depends on which configuration you build.')

    podfile = read(IOS_PODFILE)
    if podfile is not None:
        m = re.search(r"platform :ios,\s*'([\d.]+)'", podfile)
        if m and m.group(1) != EXPECTED_IOS:
            problems.append(
                f"ios/Podfile says platform :ios, '{m.group(1)}' but the "
                f"project says {EXPECTED_IOS} — CocoaPods and Xcode would "
                f"disagree about the floor.")

    mac = read(MACOS_PROJ)
    if mac is not None:
        found = set(re.findall(r'MACOSX_DEPLOYMENT_TARGET = ([\d.]+);', mac))
        if len(found) > 1:
            problems.append(
                f'macOS deployment target is not uniform: {sorted(found)}. '
                f'Same reasoning as iOS.')


def main() -> int:
    problems: list = []
    check_android(problems)
    check_apple(problems)

    if problems:
        print('check_sdk_pinned: platform SDK levels are not pinned/consistent.')
        for p in problems:
            print(f'  {p}')
        return 1

    print('check_sdk_pinned: OK — Android '
          f'{EXPECTED_ANDROID["minSdk"]}/{EXPECTED_ANDROID["targetSdk"]}'
          f'/{EXPECTED_ANDROID["compileSdk"]} pinned, Apple targets uniform '
          f'at iOS {EXPECTED_IOS}.')
    return 0


if __name__ == '__main__':
    sys.exit(main())
