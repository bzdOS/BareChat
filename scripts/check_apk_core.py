#!/usr/bin/env python3

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Fails when a release APK does not carry what the app needs to start.

Usage: check_apk_core.py APK...

A split-per-abi APK app-<abi>-release.apk must contain
lib/<abi>/libbarechat_core.so (the Rust core) and lib/<abi>/libapp.so (the Dart
snapshot of the release build). Without the first the app starts with
"libbarechat_core.so not available", without the second it dies at once with
"VM snapshot invalid and could not be inferred from settings": the Flutter
engine of a release build has no Dart code to run. An APK whose name carries no
ABI must contain both for at least one ABI; the snapshot is not asked of a
debug APK (a debug build runs from a kernel blob), recognised by "debug" in its
name. One line per required entry: "OK <apk> <entry>" or "MISSING <apk>
<entry>". Exit 0 only if every line is OK (and at least one APK was given), 1
otherwise.
"""
import os
import re
import sys
import zipfile

CORE = 'libbarechat_core.so'
SNAPSHOT = 'libapp.so'


def required(apk):
    """[(entry or None, library)] for each library the APK needs.

    An ABI-named APK needs the library in its own ABI directory (entry set); any
    other name needs it in at least one ABI directory (entry None)."""
    base = os.path.basename(apk)
    m = re.match(r'app-(.+)-release\.apk$', base)
    libs = [CORE] if 'debug' in base.lower() else [CORE, SNAPSHOT]
    if m:
        return [('lib/%s/%s' % (m.group(1), lib), lib) for lib in libs]
    return [(None, lib) for lib in libs]


def check(apk):
    """Returns [(ok, entry)] for one APK, one pair per required library."""
    try:
        with zipfile.ZipFile(apk) as z:
            names = set(z.namelist())
    except (OSError, zipfile.BadZipFile):
        names = set()
    res = []
    for entry, lib in required(apk):
        if entry:
            res.append((entry in names, entry))
            continue
        found = sorted(n for n in names if re.fullmatch(r'lib/[^/]+/' + re.escape(lib), n))
        res.append((bool(found), found[0] if found else 'lib/<abi>/' + lib))
    return res


def main(argv):
    if not argv:
        print('check_apk_core: no APK given', file=sys.stderr)
        return 1
    bad = 0
    for apk in argv:
        for ok, entry in check(apk):
            print('%s %s %s' % ('OK' if ok else 'MISSING', apk, entry))
            bad += not ok
    return 1 if bad else 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
