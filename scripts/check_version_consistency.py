#!/usr/bin/env python3

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Verify every hand-maintained copy of the app version agrees with pubspec.

REDACTED-86 (measured, not assumed): pubspec.yaml's own comment asks for the
version in /snap/snapcraft.yaml to be bumped by hand on every version bump,
and that manual process had ALREADY drifted once — the snap shipped 2.8.0
(a stale upstream FluffyChat version) while pubspec said 1.0.1+1. A manual
cross-file edit is exactly the kind of invariant this repository turns into
a gate everywhere else (see check_sdk_pinned.py for the same pattern applied
to SDK levels), so this checker is the enforcement the comment never had.

Rule: every file listed in COPIES must carry EXACTLY the full pubspec
version string, build number included (e.g. '1.0.1+1', not '1.0.1', not
'2.8.0'). Snap versions allow '+', so there is no formatting reason to
truncate; one identical string everywhere is the only rule that cannot
drift quietly. If a store genuinely requires the bare core version, change
BOTH the copy and this checker's parsing in the same commit and record the
reason — a checker weakened silently is worse than no checker.

Usage: python3 scripts/check_version_consistency.py
Exit 0 = every copy matches pubspec. Exit 1 = drift.
"""
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PUBSPEC = os.path.join(ROOT, 'pubspec.yaml')
# Every file that hand-copies the app version. Add to this list, never
# around it: a new store descriptor belongs under the same gate.
COPIES = [
    os.path.join(ROOT, 'snap', 'snapcraft.yaml'),
]


def read(path: str):
    try:
        with open(path) as fh:
            return fh.read()
    except OSError:
        return None


def main() -> int:
    problems: list = []

    pub = read(PUBSPEC)
    if pub is None:
        print('check_version_consistency: cannot read pubspec.yaml')
        return 1
    m = re.search(r'^version:\s*([0-9]+\.[0-9]+\.[0-9]+(?:\+\d+)?)\s*$',
                  pub, re.M)
    if not m:
        problems.append('pubspec.yaml has no parseable `version:` line of '
                        'the form X.Y.Z or X.Y.Z+N — failing loudly rather '
                        'than passing vacuously.')
        version = None
    else:
        version = m.group(1)

    for path in COPIES:
        text = read(path)
        rel = os.path.relpath(path, ROOT)
        if text is None:
            problems.append(f'cannot read {rel}')
            continue
        if version is None:
            continue
        got = re.search(r"^version:\s*['\"]?([^'\"\n#]+?)['\"]?\s*$",
                        text, re.M)
        if not got:
            problems.append(f'{rel} has no `version:` line — failing loudly '
                            f'rather than assuming the format changed '
                            f'benignly.')
        elif got.group(1).strip() != version:
            problems.append(
                f'{rel} says {got.group(1).strip()!r} but pubspec.yaml says '
                f'{version!r}. Bump the copy to match — the drift this gate '
                f'exists for already shipped once (REDACTED-86: snap 2.8.0 vs '
                f'pubspec 1.0.1+1).')

    if problems:
        print('check_version_consistency: version strings have drifted.')
        for p in problems:
            print(f'  {p}')
        return 1

    print(f'check_version_consistency: OK — every copy carries pubspec '
          f'version {version}.')
    return 0


if __name__ == '__main__':
    sys.exit(main())
