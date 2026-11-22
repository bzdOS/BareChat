#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Which Android ABIs a gradle build needs the prebuilt core for.

Usage: abi_select.py [TARGET_PLATFORMS]
TARGET_PLATFORMS is Flutter's `target-platform` gradle property, e.g.
"android-x64" or "android-arm,android-arm64". Prints the ABI names, one per
line. Empty or missing input selects every ABI (plain gradle/IDE build). An
unknown platform name is an error, never silently "all" or "none".
"""
import sys

ABIS = ["arm64-v8a", "armeabi-v7a", "x86_64"]
PLATFORM_ABI = {
    "android-arm64": "arm64-v8a",
    "android-arm": "armeabi-v7a",
    "android-x64": "x86_64",
}


def select(prop):
    if prop is None or not prop.strip():
        return list(ABIS)
    out = []
    for p in prop.split(","):
        p = p.strip()
        if p not in PLATFORM_ABI:
            raise ValueError("unknown target-platform: %r" % p)
        if PLATFORM_ABI[p] not in out:
            out.append(PLATFORM_ABI[p])
    return [a for a in ABIS if a in out]


if __name__ == "__main__":
    try:
        print("\n".join(select(sys.argv[1] if len(sys.argv) > 1 else None)))
    except ValueError as e:
        sys.stderr.write(str(e) + "\n")
        sys.exit(2)
