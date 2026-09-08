#!/usr/bin/env python3

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Verify every bundled native library meets Google Play's 16 KB page size rule.

Since November 2025, Google Play rejects an app at upload if any of its
64-bit native libraries has an ELF LOAD segment aligned to less than 16 KB
(0x4000). A library built with the toolchain default of 4 KB pages
(p_align=0x1000) is unusable on a 16 KB-page device and fails Play's static
check on bundletool/Play Console's pre-launch report, regardless of whether
it ever crashes on any device this project's own maintainers happen to test
on.

The bug this check exists for
------------------------------
A release build of this app measured clean by every other check
(`flutter analyze`, `flutter test`, the FFI checker family) while still
shipping a single misaligned library: `libwebcrypto.so`, p_align=0x1000,
pulled in transitively by `unifiedpush -> unifiedpush_linux ->
webpush_encryption -> webcrypto` for desktop Web Push encryption that
Android never uses (`unifiedpush_android` does not depend on webcrypto, and
nothing under lib/ imports webcrypto directly). Flutter's plugin registrant
still bundled its Android .so anyway, because webcrypto declares Android
platform support in its own pubspec — Dart import usage is irrelevant to
whether Gradle packages a plugin's native library. Fixed by excluding
`**/libwebcrypto.so` from `android/app/build.gradle.kts`'s
`packaging { jniLibs { excludes += ... } }`. This script is what keeps that
fix from silently regressing (e.g. a future plugin bump reintroducing a
transitive, unused, misaligned .so).

An earlier, since-corrected pass through this project misread a debug-only
Android "app compatibility" dialog (`android:debuggable=true`-gated, not a
page-size probe) as evidence that SEVEN libraries were misaligned. The
authoritative signal is static: the ELF LOAD segment's own `p_align` field,
inspected directly here with `readelf -lW`, never a runtime dialog.

Only 64-bit ABIs are checked
-----------------------------
Google Play's 16 KB requirement applies only to 64-bit native libraries
(arm64-v8a, x86_64) — 16 KB page sizes are a 64-bit kernel/MMU feature; no
32-bit Android device or kernel uses them. Measured on this project's own
release APK, several plugins' armeabi-v7a/x86 (32-bit) libraries sit at
p_align=0x1000 unconditionally (that is the toolchain default for 32-bit
targets) and that is expected, not a defect — checking them would produce a
permanent, unfixable false failure. See HANDOFF.md's 2026-08-2x entries for
the measurements this rests on.

Honest degradation
-------------------
This check inspects whatever release build output already exists
(`build/app/outputs/flutter-apk/*.apk` and/or
`build/app/outputs/bundle/release/*.aab`); it does not build anything
itself (a release build needs a signing key this host may not have, and is
slow). If neither exists, that is NOT the same as "the app is aligned" — it
means nothing has been checked. This script says so explicitly and exits 0
(soft pass, distinguishable in its own output from a real pass) rather than
silently reporting success. Run `flutter build apk --release` (or
`appbundle`) first to get a real answer.

Artifact provenance
-------------------
A build artifact is only evidence about the source it was built from. The
first run of this check in the main checkout FAILED on an APK dated three
days before the exclusion that fixes this very problem was committed —
a stale leftover, not a regression.

The false-failure direction is merely annoying. The false-PASS direction is
the dangerous one: revert the exclusion, leave a good APK from last week
lying in `build/`, and a naive version of this script reports OK. That is a
fabricated pass — the check would be actively lying about the artifact
anyone actually ships.

So before measuring anything, this script compares each artifact's mtime
against the files that decide which native libraries go into it
(GOVERNING_FILES: the Gradle config carrying the exclusion, and pubspec.lock,
which fixes the plugin versions and therefore the set of .so files). If the
artifact is older than any of them, the script refuses to draw a conclusion
and says so — the same class of mistake as trusting a device observation from
a stale binary without checking its build id first.

The honest limit of this mechanism: mtime is a weak provenance signal. A
`touch` on an old artifact defeats it (I did exactly that while testing this
code, and it dutifully reported a stale-content artifact as fresh). It is
enough for the accident this guards against — a leftover artifact from an
earlier build — and it is not a defence against a deliberately forged
timestamp. In CI the point is moot: the build there is always fresh in a
clean checkout, so this branch should never trigger, and if it does, that
itself is worth investigating.

Usage: python3 scripts/check_16kb_alignment.py
Exit 0 = every 64-bit .so found is aligned >= 16 KB, OR no build output
         exists yet, OR the build output is older than the config governing
         it (both soft passes — read the printed message, they are worded to
         be impossible to mistake for a real pass).
Exit 1 = at least one 64-bit .so is aligned below 16 KB.
Exit 2 = build output exists but could not be parsed (readelf missing/
         failed, zip unreadable, etc.) — loud failure, never a vacuous pass.
"""
import glob
import os
import re
import shutil
import subprocess
import sys
import tempfile
import zipfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

MIN_ALIGN = 0x4000  # 16 KB
SIXTY_FOUR_BIT_ABIS = {'arm64-v8a', 'x86_64'}

APK_GLOBS = [
    'build/app/outputs/flutter-apk/*-release.apk',
    'build/app/outputs/flutter-apk/app-release.apk',
]
AAB_GLOBS = [
    'build/app/outputs/bundle/release/*.aab',
]

LOAD_ALIGN_RE = re.compile(r'^\s*LOAD\s+.*\s(0x[0-9a-fA-F]+)\s*$')

# Files that decide WHICH native libraries end up in the artifact. If the
# artifact predates any of them, it cannot answer the question this script
# asks -- see "Artifact provenance" in the docstring.
GOVERNING_FILES = [
    'android/app/build.gradle.kts',  # the jniLibs exclusion itself
    'pubspec.lock',                  # which plugin versions ship which .so
]


def _stamp(mtime: float) -> str:
    import datetime
    return datetime.datetime.fromtimestamp(mtime).strftime('%Y-%m-%d %H:%M:%S')


def find_artifacts() -> list:
    found = []
    for pattern in APK_GLOBS + AAB_GLOBS:
        found.extend(sorted(glob.glob(os.path.join(ROOT, pattern))))
    # De-duplicate while preserving order (the two APK globs can overlap).
    seen = set()
    out = []
    for path in found:
        if path not in seen:
            seen.add(path)
            out.append(path)
    return out


def abi_of(zip_entry_name: str) -> str:
    # e.g. "lib/arm64-v8a/libwebcrypto.so" (APK) or
    # "base/lib/arm64-v8a/libwebcrypto.so" (AAB).
    parts = zip_entry_name.split('/')
    if 'lib' in parts:
        idx = parts.index('lib')
        if idx + 1 < len(parts):
            return parts[idx + 1]
    return ''


def readelf_load_aligns(so_path: str) -> list:
    if shutil.which('readelf') is None:
        raise RuntimeError('readelf not found on PATH — cannot verify alignment')
    proc = subprocess.run(['readelf', '-lW', so_path],
                           capture_output=True, text=True)
    if proc.returncode != 0:
        raise RuntimeError(f'readelf failed on {so_path}: {proc.stderr.strip()}')
    aligns = []
    for line in proc.stdout.splitlines():
        if line.strip().startswith('LOAD'):
            fields = line.split()
            # p_align is always the last whitespace-separated field of a
            # `readelf -lW` LOAD line.
            try:
                aligns.append(int(fields[-1], 16))
            except (ValueError, IndexError):
                raise RuntimeError(
                    f'could not parse p_align out of LOAD line in {so_path}: '
                    f'{line!r} — readelf output format has probably changed; '
                    f'failing loudly rather than skipping the check.')
    if not aligns:
        raise RuntimeError(f'{so_path}: readelf produced no LOAD segments at '
                            f'all — not a valid ELF, or the parse broke.')
    return aligns


def check_artifact(path: str, problems: list, checked: list) -> None:
    is_apk = path.endswith('.apk')
    with zipfile.ZipFile(path) as zf:
        so_entries = [
            n for n in zf.namelist()
            if n.endswith('.so') and abi_of(n) in SIXTY_FOUR_BIT_ABIS
        ]
        if not so_entries:
            raise RuntimeError(
                f'{os.path.relpath(path, ROOT)}: found zero .so files under a '
                f'64-bit ABI (arm64-v8a/x86_64) — that means either the build '
                f'is broken or this script\'s path-parsing (abi_of) no longer '
                f'matches this artifact\'s layout. Failing loudly.')
        with tempfile.TemporaryDirectory() as tmp:
            for entry in so_entries:
                extracted = zf.extract(entry, tmp)
                aligns = readelf_load_aligns(extracted)
                worst = min(aligns)
                checked.append((os.path.relpath(path, ROOT), entry, worst))
                if worst < MIN_ALIGN:
                    problems.append(
                        f'{os.path.relpath(path, ROOT)}: {entry} has a LOAD '
                        f'segment aligned to {hex(worst)}, needs >= '
                        f'{hex(MIN_ALIGN)} (16 KB) for Google Play.')


def stale_artifacts(artifacts: list) -> list:
    """Artifacts older than the files that decide what goes into them.

    Returns a list of (artifact, governing_file, artifact_mtime, gov_mtime).
    """
    govs = [p for p in (os.path.join(ROOT, rel) for rel in GOVERNING_FILES)
            if os.path.exists(p)]
    if not govs:
        # Can't establish provenance at all. Treated by the caller as a hard
        # error, not as "everything is fresh".
        return None
    out = []
    for path in artifacts:
        a_mtime = os.path.getmtime(path)
        newest = max(govs, key=os.path.getmtime)
        g_mtime = os.path.getmtime(newest)
        if a_mtime < g_mtime:
            out.append((path, os.path.relpath(newest, ROOT), a_mtime, g_mtime))
    return out


def main() -> int:
    artifacts = find_artifacts()
    if not artifacts:
        print('check_16kb_alignment: SKIPPED — no release build output found '
              '(looked for build/app/outputs/flutter-apk/*-release.apk and '
              'build/app/outputs/bundle/release/*.aab). This is NOT a pass: '
              'nothing has been measured. Run `flutter build apk --release` '
              'or `flutter build appbundle --release` first for a real answer.')
        return 0

    stale = stale_artifacts(artifacts)
    if stale is None:
        print('check_16kb_alignment: ERROR — none of the governing files exist '
              f'({", ".join(GOVERNING_FILES)}), so the build output\'s '
              'provenance cannot be established. Failing loudly rather than '
              'measuring an artifact of unknown origin.')
        return 2
    if stale:
        print('check_16kb_alignment: SKIPPED — the release build output is '
              'OLDER than the configuration that decides what goes into it, so '
              'it cannot answer the question. This is NOT a pass and NOT a '
              'failure; nothing has been measured:')
        for path, gov, a_mtime, g_mtime in stale:
            print(f'  {os.path.relpath(path, ROOT)}'
                  f'\n      built  {_stamp(a_mtime)}'
                  f'\n      {gov} changed {_stamp(g_mtime)}')
        print('\nRebuild with `flutter build apk --release` (or `appbundle`) '
              'and re-run. Measuring it anyway would report a verdict about a '
              'build nobody is shipping — in the false-PASS direction that is '
              'a fabricated pass, which is worse than the false failure.')
        return 0

    problems: list = []
    checked: list = []
    for path in artifacts:
        try:
            check_artifact(path, problems, checked)
        except RuntimeError as err:
            print(f'check_16kb_alignment: ERROR — {err}')
            return 2

    print(f'check_16kb_alignment: inspected {len(checked)} 64-bit .so entries '
          f'across {len(artifacts)} artifact(s):')
    for artifact, entry, align in sorted(checked):
        verdict = 'OK' if align >= MIN_ALIGN else 'FAIL'
        print(f'  [{verdict}] {artifact}  {entry}  p_align={hex(align)}')

    if problems:
        print('\ncheck_16kb_alignment: FAILED — below-16KB LOAD segment(s) '
              'found:')
        for p in problems:
            print(f'  {p}')
        return 1

    print('check_16kb_alignment: OK — every 64-bit .so is aligned >= 16 KB.')
    return 0


if __name__ == '__main__':
    sys.exit(main())
