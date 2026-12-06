#!/usr/bin/env python3

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Fails when a release APK does not carry the Rust core for its ABI.

Usage: check_apk_core.py APK...

A split-per-abi APK app-<abi>-release.apk must contain
lib/<abi>/libbarechat_core.so; an APK whose name carries no ABI must contain
the core for at least one ABI. One line per APK: "OK <apk> <entry>" or
"MISSING <apk> <entry>". Exit 0 only if every APK is OK (and at least one APK
was given), 1 otherwise.
"""
import os
import re
import sys
import zipfile

CORE = 'libbarechat_core.so'


def expected_entry(apk):
    m = re.match(r'app-(.+)-release\.apk$', os.path.basename(apk))
    return 'lib/%s/%s' % (m.group(1), CORE) if m else None


def check(apk):
    """Returns (ok, entry) for one APK."""
    want = expected_entry(apk)
    try:
        with zipfile.ZipFile(apk) as z:
            names = set(z.namelist())
    except (OSError, zipfile.BadZipFile):
        return False, want or 'lib/<abi>/' + CORE
    if want:
        return want in names, want
    found = sorted(n for n in names if re.fullmatch(r'lib/[^/]+/' + re.escape(CORE), n))
    return bool(found), found[0] if found else 'lib/<abi>/' + CORE


def main(argv):
    if not argv:
        print('check_apk_core: no APK given', file=sys.stderr)
        return 1
    bad = 0
    for apk in argv:
        ok, entry = check(apk)
        print('%s %s %s' % ('OK' if ok else 'MISSING', apk, entry))
        bad += not ok
    return 1 if bad else 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
