#!/usr/bin/env python3

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Verify every hand-maintained copy of the app version agrees with pubspec,
and that Android's fastlane release lanes cannot independently disagree
about versionCode (REQ-BUILD-003).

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

CORE_COPIES are the copies that legitimately carry only the CORE version
(X.Y.Z, build metadata dropped), each with the reason it differs. They are
still gated — against the core — so a version bump that forgets one still
fails loudly. Today there is one: `linux/CMakeLists.txt` defines
`BARECHAT_VERSION`, which `linux/main.cc` prints for `--version`; a CLI
banner showing '1.0.1+1' is noise, so the build metadata is dropped by
design, not by drift. The same reasoning covers `msix_version` in pubspec
(MSIX requires a 4-part A.B.C.D), so only its first three components are
checked against the core.

Second rule, android/fastlane/Fastfile (also REDACTED-86, found the same audit
pass): the Fastfile used to have TWO lanes that each independently called
`google_play_track_version_codes` against Play's live track state and each
computed their own versionCode from it — `set_build_code_internal` wrote
`last_version+2` into pubspec.yaml (what `flutter build appbundle` actually
embeds into the .aab), while `deploy_internal_test` separately computed
`last_version+1` and passed THAT to `upload_to_play_store`'s `version_code:`
parameter — two different numbers for what should be one, by construction,
not merely under a race. The fix was to delete the second, redundant
computation and let `upload_to_play_store` read the versionCode straight out
of the .aab it is uploading (its documented behavior when `version_code:` is
omitted). This checker enforces that fix stays in place: at most one lane in
the Fastfile may call `google_play_track_version_codes` (today:
`set_build_code_internal`), and no `upload_to_play_store` call may pass an
explicit `version_code:` — reintroducing either is the exact REDACTED-86 class
of bug.

Usage: python3 scripts/check_version_consistency.py
       python3 scripts/check_version_consistency.py --selftest
Exit 0 = every copy matches pubspec and the Fastfile has one source of
truth for versionCode. Exit 1 = drift. `--selftest` runs the checker against
synthetic fixtures (green, then one drift at a time) and fails if any of
them is not caught.
"""
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PUBSPEC = os.path.join(ROOT, 'pubspec.yaml')
FASTFILE = os.path.join(ROOT, 'android', 'fastlane', 'Fastfile')
# Every file that hand-copies the app version. Add to this list, never
# around it: a new store descriptor belongs under the same gate.
COPIES = [
    os.path.join(ROOT, 'snap', 'snapcraft.yaml'),
]
# (path, one-group regex, human reason) for copies that carry the core version
# (X.Y.Z) on purpose. The captured value must equal the pubspec core.
CORE_COPIES = [
    (os.path.join(ROOT, 'linux', 'CMakeLists.txt'),
     r'add_definitions\(-DBARECHAT_VERSION="([^"]+)"\)',
     'linux/main.cc prints `BareChat <version>` for `--version`, where the '
     'build metadata is noise; only the core version belongs in that banner'),
]
# `msix_version` lives in pubspec and must be A.B.C.D; only the first three
# components are required to track the pubspec core.
MSIX_RE = re.compile(r'^\s*msix_version:\s*["\']?'
                     r'([0-9]+\.[0-9]+\.[0-9]+(?:\.[0-9]+)?)', re.M)


def read(path: str):
    try:
        with open(path) as fh:
            return fh.read()
    except OSError:
        return None


def check_fastfile(problems: list) -> None:
    """Guard against the REDACTED-86 two-lane versionCode disagreement:
    `set_build_code_internal` writes the real versionCode into pubspec.yaml
    (what the .aab actually embeds); nothing else may independently compute
    a second answer for the same number."""
    text = read(FASTFILE)
    rel = os.path.relpath(FASTFILE, ROOT)
    if text is None:
        problems.append(f'cannot read {rel}')
        return

    queries = len(re.findall(r'google_play_track_version_codes\s*\(', text))
    if queries > 1:
        problems.append(
            f'{rel} calls `google_play_track_version_codes` {queries} times '
            f'across its lanes — only one lane may derive a versionCode from '
            f"Play's live track state (today: set_build_code_internal). A "
            f'second independent call is exactly the REDACTED-86 bug: two '
            f'lanes computing two different answers (last_version+2 vs '
            f'last_version+1) for what should be one number.')

    for call in re.finditer(r'upload_to_play_store\s*\(([^)]*)\)', text,
                             re.S):
        body = call.group(1)
        vc = re.search(r'\bversion_code\s*:', body)
        if vc:
            problems.append(
                f'{rel} passes an explicit `version_code:` to '
                f'`upload_to_play_store`. supply reads the versionCode '
                f'straight out of the .aab being uploaded when this '
                f'parameter is omitted — supplying a second, '
                f'independently-computed value is what caused the .aab\'s '
                f'own embedded versionCode and the versionCode Play was '
                f'told to expect to disagree (REDACTED-86). Remove the '
                f'parameter and let supply read the artifact.')


def run() -> int:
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
    core = version.split('+')[0] if version else None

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

    if core is not None:
        for path, pattern, reason in CORE_COPIES:
            text = read(path)
            rel = os.path.relpath(path, ROOT)
            if text is None:
                problems.append(f'cannot read {rel}')
                continue
            got = re.search(pattern, text)
            if not got:
                problems.append(
                    f'{rel} has no version literal matching {pattern!r} — '
                    f'failing loudly rather than assuming the format changed '
                    f'benignly.')
            elif got.group(1).strip() != core:
                problems.append(
                    f'{rel} says {got.group(1).strip()!r} but pubspec core '
                    f'version is {core!r} ({reason}). Bump the core copy to '
                    f'match — the build number is dropped here on purpose, '
                    f'the core version is not.')

        msix = MSIX_RE.search(pub)
        if not msix:
            problems.append('pubspec.yaml has no parseable `msix_version:` '
                            '(A.B.C.D) under msix_config — failing loudly '
                            'rather than assuming the format changed '
                            'benignly.')
        elif '.'.join(msix.group(1).split('.')[:3]) != core:
            problems.append(
                f'pubspec.yaml `msix_version: {msix.group(1)}` does not '
                f'start from the core version {core!r}. MSIX needs a 4-part '
                f'A.B.C.D, but the first three components must track the '
                f'app core version.')

    check_fastfile(problems)

    if problems:
        print('check_version_consistency: version drift found.')
        for p in problems:
            print(f'  {p}')
        return 1

    print(f'check_version_consistency: OK — every copy carries pubspec '
          f'version {version} (or its core {core} where a channel requires '
          f'that), and android/fastlane/Fastfile has one source of truth for '
          f'versionCode.')
    return 0


def selftest() -> int:
    """Run the checker against synthetic fixtures: one green tree, then one
    drift at a time. A drift the checker fails to catch is a test failure."""
    import shutil
    import subprocess
    import tempfile

    me = os.path.abspath(__file__)
    failures: list = []

    def write(root: str, rel: str, text: str) -> None:
        path = os.path.join(root, rel)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, 'w') as fh:
            fh.write(text)

    def green(root: str) -> None:
        write(root, 'pubspec.yaml',
              'version: 1.0.1+1\nmsix_config:\n  msix_version: 1.0.1.0\n')
        write(root, 'snap/snapcraft.yaml', "version: '1.0.1+1'\n")
        write(root, 'linux/CMakeLists.txt',
              'add_definitions(-DBARECHAT_VERSION="1.0.1")\n')
        write(root, 'android/fastlane/Fastfile', '# one source\n')

    def run_case(root: str):
        proc = subprocess.run(
            [sys.executable,
             os.path.join(root, 'scripts', 'check_version_consistency.py')],
            capture_output=True, text=True)
        return proc.returncode, proc.stdout + proc.stderr

    def expect(root: str, want_rc: int, needle: str, label: str) -> None:
        rc, out = run_case(root)
        if rc != want_rc or (needle and needle not in out):
            failures.append(f'{label}: rc={rc} (want {want_rc}); '
                            f'needle {needle!r}; output: {out.strip()}')

    with tempfile.TemporaryDirectory() as tmp:
        os.makedirs(os.path.join(tmp, 'scripts'))
        shutil.copyfile(me, os.path.join(tmp, 'scripts',
                                         'check_version_consistency.py'))
        green(tmp)
        expect(tmp, 0, 'OK', 'green tree')

        green(tmp)
        write(tmp, 'snap/snapcraft.yaml', "version: '2.8.0'\n")
        expect(tmp, 1, 'snapcraft.yaml', 'snap full-version drift')

        green(tmp)
        write(tmp, 'linux/CMakeLists.txt',
              'add_definitions(-DBARECHAT_VERSION="1.0.0")\n')
        expect(tmp, 1, 'CMakeLists.txt', 'linux core-version drift')

        green(tmp)
        write(tmp, 'pubspec.yaml',
              'version: 1.0.1+1\nmsix_config:\n  msix_version: 2.0.0.0\n')
        expect(tmp, 1, 'msix_version', 'msix core drift')

        green(tmp)
        write(tmp, 'android/fastlane/Fastfile',
              'google_play_track_version_codes()\n'
              'google_play_track_version_codes()\n')
        expect(tmp, 1, 'google_play_track_version_codes', 'two play queries')

        green(tmp)
        write(tmp, 'android/fastlane/Fastfile',
              'upload_to_play_store(version_code: 5)\n')
        expect(tmp, 1, 'version_code', 'explicit version_code')

    if failures:
        print('check_version_consistency --selftest: FAILED')
        for f in failures:
            print(f'  - {f}')
        return 1
    print('check_version_consistency --selftest: OK — green tree passes and '
          'each of the five drift cases fails.')
    return 0


def main() -> int:
    if '--selftest' in sys.argv[1:]:
        return selftest()
    return run()


if __name__ == '__main__':
    sys.exit(main())
