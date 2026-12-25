#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""A check_/lint_/verify_ script that nothing calls is red.

Such a script reads like a guarantee and guards nothing: seventeen stood only in scripts/ci.sh,
which no build runs, and one of them was red on the trunk unnoticed. A script is called when it
is in scripts/static_checks.sh, or when the file named for it below really mentions it.
"""
import pathlib
import re
import sys
import tempfile

ROOT = pathlib.Path(__file__).resolve().parents[1]

# name -> (file that runs it, why it is not in static_checks.sh)
ELSEWHERE = {
    'check_apk_core.py': ('scripts/build-android-release.sh', 'needs a release APK'),
    'check_16kb_alignment.py': ('scripts/build-android-release.sh', 'needs a release build'),
    'check_bundle_dlopen.py': ('scripts/build-deb.sh', 'needs a Linux bundle'),
    'check_glibc_floor.py': ('scripts/release_packages.sh', 'needs a Linux bundle'),
    'check_ffi_symbols.py': ('scripts/build-core.sh', 'needs the built core'),
    'check_ffi_null_handle.py': ('scripts/headless_gate.sh', 'needs the built core'),
    'check_core_lints.sh': ('scripts/build-core.sh', 'compiles the core'),
    'check_frame_content.py': ('scripts/verify_frame_dir.py', 'needs captured frames'),
    'check_ui_snapshot.py': ('scripts/ci.sh', 'needs snapshots taken on a device'),
    'check_worktree_clean.py': ('scripts/ci.sh', 'red on the leftovers of other runs in a working tree'),
    'check_no_private.py': ('scripts/ci.sh', 'red on an address in a vendored file that is pinned byte for byte'),
    'check_static_ui_lint.py': ('scripts/ci.sh', 'red until the hub and bubble redesign land'),
}
# Run by a person, on files only a person has.
BY_HAND = {
    'verify_frame_dir.py': 'judges frames pulled from the Windows guest',
    'check_frame_settled.py': 'compares two dumps of one screen while capturing',
}
# Run from outside this repository, or the name the acceptance gate knows the list by.
OUTSIDE = {
    'check_apple_core.sh': 'the acceptance gate, when the Apple core changes',
    'check_generated.sh': 'the acceptance gate; it only hands over to static_checks.sh',
}


def uncalled(root: pathlib.Path, elsewhere=ELSEWHERE, by_hand={**BY_HAND, **OUTSIDE}) -> list:
    listed = set()
    static = (root / 'scripts/static_checks.sh').read_text(encoding='utf-8')
    for line in static.splitlines():
        if not line.lstrip().startswith('#'):
            listed.update(re.findall(r'[\w-]+\.(?:py|sh)', line))
    findings = []
    names = sorted(
        p.name for base in ('scripts', 'tool') for p in (root / base).glob('*')
        if re.match(r'(check|lint|verify)_.*\.(py|sh)$', p.name))
    for name in names:
        if name in listed or name in by_hand:
            continue
        caller = elsewhere.get(name, (None,))[0]
        if caller and (root / caller).is_file() and name in (root / caller).read_text(encoding='utf-8'):
            continue
        findings.append(f'{name}: nothing calls it; add it to scripts/static_checks.sh or delete it')
    for name in sorted(set(elsewhere) | set(by_hand)):
        if name not in names:
            findings.append(f'{name}: excused here but there is no such script')
        elif name in listed:
            findings.append(f'{name}: excused here but static_checks.sh runs it; remove the excuse')
    return findings


def selftest() -> None:
    """The guard is red on a script nothing calls, and green once it is listed."""
    with tempfile.TemporaryDirectory() as tmp:
        root = pathlib.Path(tmp)
        (root / 'scripts').mkdir()
        (root / 'scripts/check_a.py').write_text('')
        (root / 'scripts/check_b.py').write_text('')
        (root / 'scripts/static_checks.sh').write_text('# check_b.py in a comment is no call\nCHECKS=(check_a.py)\n')
        red = uncalled(root, {}, {})
        assert len(red) == 1 and red[0].startswith('check_b.py:'), red
        (root / 'scripts/static_checks.sh').write_text('CHECKS=(check_a.py check_b.py)\n')
        assert uncalled(root, {}, {}) == []


def main() -> int:
    selftest()
    findings = uncalled(ROOT)
    for finding in findings:
        print(finding)
    return 1 if findings else 0


if __name__ == '__main__':
    sys.exit(main())
