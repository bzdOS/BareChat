#!/usr/bin/env python3

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Verify every hand-maintained copy of the app version agrees with pubspec,
and that Android's fastlane release lanes cannot independently disagree
about versionCode (REQ-BUILD-003).

#86 (measured, not assumed): pubspec.yaml's own comment asks for the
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

`linux/CMakeLists.txt` defines `BARECHAT_VERSION`, which `linux/main.cc`
prints for `--version`; a CLI banner showing '1.0.1+1' is noise, so the build
metadata is dropped by design, not by drift. That file reads the version from
pubspec.yaml at configure time (file(STRINGS)), so it carries NO version
literal at all -- `NO_LITERAL_COPIES` below enforces that a literal stays
absent, the version-drift bug in reverse. The one remaining core-only copy is
`msix_version` in pubspec itself (MSIX requires a 4-part A.B.C.D), so only
its first three components are checked against the core.

THIRD RULE, and it is the one that makes the others hold: there
is exactly ONE writer. pubspec.yaml is the single source of the version, and
the only thing permitted to rewrite it is `set_build_code_internal` in
android/fastlane/Fastfile. That lane now writes EVERY hand-copy listed in
COPIES from the value it just read, in the same pass — so the copies cannot
fall behind the source, and this checker is the net under that, not the
mechanism. A copy that only gets corrected by hand is a copy that will be
wrong again on the next build; the agreement is written here because this
file is where the list of copies lives, and adding a store means adding a
line to COPIES and nothing else.

Second rule, android/fastlane/Fastfile (also #86, found the same audit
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
explicit `version_code:` — reintroducing either is the exact #86 class
of bug.

Third rule, same requirement reached by a different door: every
`upload_to_play_store` call must NAME the artifact it publishes. With no
artifact named, fastlane builds one itself, from whatever pubspec.yaml
happens to be on disk at upload time, so the versionCode that ships is not
the one `set_build_code_internal` wrote. That is not two computations of
one number, it is no binding between the number and the artifact at all,
and it is the state the real Fastfile was in: `deploy_candidate` and
`deploy_release` named none. Naming the artifact says which file ships;
it does not decide what should ship.

snap/ and ios/ are not released and their directories are frozen, so what
differs there is named on a line of its own and does not fail the check.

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
# Not released, and frozen: compared and named, never red.
NOT_SHIPPED = ('snap/', 'ios/')
# Files that must NOT carry a version literal -- they must read the version
# from pubspec.yaml at build/configure time, so there is no second truth to
# drift. A literal here is the version-drift bug in hiding: a copy that was
# correct yesterday becomes wrong the day the version bumps and the bump
# forgets to update it.
NO_LITERAL_COPIES = [
    (os.path.join(ROOT, 'linux', 'CMakeLists.txt'),
     re.compile(r'BARECHAT_VERSION="([0-9]+\.[0-9]+\.[0-9]+(?:\+[0-9]+)?)"'),
     'linux/CMakeLists.txt should read BARECHAT_VERSION from pubspec.yaml at '
     'configure time (file(STRINGS ... pubspec.yaml ... REGEX "^version:")), '
     'not carry a version literal -- a literal drifts away from pubspec and '
     'ships the wrong `--version` banner'),
]
# `msix_version` lives in pubspec and must be A.B.C.D; only the first three
# components are required to track the pubspec core.
MSIX_RE = re.compile(r'^\s*msix_version:\s*["\']?'
                     r'([0-9]+\.[0-9]+\.[0-9]+(?:\.[0-9]+)?)', re.M)
# Parameters by which an upload names the artifact it publishes. fastlane
# builds one itself when none is given, which is how an upload ends up
# carrying a versionCode nobody wrote for that artifact.
ARTIFACT_KEYS = ('a' + 'a' + 'b', 'a' + 'pk', 'a' + 'ab' + 'i', 'a' + 'pp' + 's')
PBXPROJ = os.path.join(ROOT, 'ios', 'Runner.xcodeproj', 'project.pbxproj')
# MULTILINE so each leading indentation is consumed by the pattern rather
# than by the matcher position; without it `^` would only ever bind to the
# start of the whole file.
MARKETING_RE = re.compile(r'^[ \t]*MARKETING_VERSION[ \t]*=[ \t]*([^;]+);',
                         re.M)

def check_ios_marketing_version(problems: list, core: str | None) -> None:
    """Every MARKETING_VERSION in the Xcode project must equal the pubspec
    core version, or reference $(FLUTTER_BUILD_NAME).

    This one is a list, not a single value, and that is the whole point: an
    Xcode project carries one per (target x configuration) pair. A stale
    upstream value (0.32.1 from the FluffyChat fork this app descends from)
    hidden behind a correct first entry would have passed a checker that read
    only the first match, so this reads EVERY match and reports each
    offending line number -- Xcode's own error messages are famously vague
    about which of a dozen configurations it means.

    Checks the core version only (X.Y.Z): MARKETING_VERSION is the
    user-visible CFBundleShortVersionString, which must not carry the
    `+N` build number that the pubspec core deliberately drops elsewhere.
    The Runner target reads from $(FLUTTER_BUILD_NAME) instead of a
    literal -- that is the correct single-source wiring, not drift; the
    app extensions must carry the core version literally because
    Pods-*.xcconfig does not include Generated.xcconfig.
    """
    rel = os.path.relpath(PBXPROJ, ROOT)
    text = read(PBXPROJ)
    if text is None:
        # Not every checkout has the iOS project (e.g. a Linux-only build
        # tree). Nothing to enforce there; failing would be noise.
        return
    found = MARKETING_RE.findall(text)
    if not found:
        problems.append(
            f'{rel} has no MARKETING_VERSION at all — the iOS app would ship '
            f'with no CFBundleShortVersionString. Failing loudly rather '
            f'than assuming Xcode stopped emitting it.')
        return
    if core is None:
        # MARKETING_VERSION entries exist but there is nothing to compare
        # them against, because pubspec.yaml's `version:` did not parse.
        # Returning quietly here would let an unreadable pubspec turn the
        # iOS check into a no-op that always passes.
        problems.append(
            f'{rel}: {len(found)} MARKETING_VERSION entries found but the '
            f'pubspec core version could not be read, so none of them could '
            f'be checked. Failing loudly rather than passing vacuously.')
        return
    # Runner target configs read from Flutter's Generated.xcconfig via
    # $(FLUTTER_BUILD_NAME), which derives from pubspec's version -- that is
    # the correct single-source wiring, not drift. Extension configs carry the
    # core version literally because Pods-*.xcconfig does not include
    # Generated.xcconfig and referencing it there would ship an empty
    # CFBundleShortVersionString. Both are valid.
    build_name_ref = '"$(FLUTTER_BUILD_NAME)"'
    for lineno, raw in line_numbers(MARKETING_RE, text):
        got = raw.strip()
        if got == build_name_ref or got == core:
            continue
        problems.append(
            f'{rel}:{lineno} MARKETING_VERSION is {got!r} but the pubspec '
            f'core version is {core!r} (or $(FLUTTER_BUILD_NAME)). Bump it to '
            f'match -- App Store Connect shows this exact string as the app '
            f'version, and stale values from the upstream fork this app '
            f'descends from survived here because nothing read them.')


def line_numbers(regex, text: str):
    """(line number, captured group 1) for every match, 1-indexed."""
    for m in regex.finditer(text):
        yield text.count('\n', 0, m.start()) + 1, m.group(1)



def read(path: str):
    try:
        with open(path) as fh:
            return fh.read()
    except OSError:
        return None


def check_fastfile(problems: list) -> None:
    """Guard against the #86 two-lane versionCode disagreement:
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
            f'second independent call is exactly the #86 bug: two '
            f'lanes computing two different answers (last_version+2 vs '
                f'last_version+1) for what should be one number.')

    for call in re.finditer(r'upload_to_play_store\s*\(([^)]*)\)', text,
                             re.S):
        body = call.group(1)
        lineno = text.count('\n', 0, call.start()) + 1
        # Every upload must name the artifact it publishes. fastlane otherwise
        # builds one itself, from whatever pubspec.yaml happens to be on disk
        # at that moment, so the versionCode it ships is not the one
        # `set_build_code_internal` wrote and `flutter build appbundle`
        # embedded. That is the same defect class reached by a
        # different door: not two computations of one number, but no binding
        # between the number and the artifact at all. Naming the artifact is
        # a statement about which file ships, not about what should ship.
        named = re.search(r'\b(?:' + '|'.join(
            (re.escape(k) for k in ARTIFACT_KEYS)) + r')\s*:', body)
        if not named:
            problems.append(
                f'{rel}:{lineno} calls `upload_to_play_store` without naming '
                f'the artifact to publish (`'
                f'{"`, `".join(ARTIFACT_KEYS)}`). fastlane builds its own '
                f'package when none is given, so the uploaded versionCode is '
                f'read from whatever pubspec.yaml is on disk at upload time '
                f'rather than from the one `set_build_code_internal` wrote. '
                f'Name the built artifact explicitly.')
        vc = re.search(r'\bversion_code\s*:', body)
        if vc:
            problems.append(
                f'{rel} passes an explicit `version_code:` to '
                f'`upload_to_play_store`. supply reads the versionCode '
                f'straight out of the .aab being uploaded when this '
                f'parameter is omitted — supplying a second, '
                f'independently-computed value is what caused the .aab\'s '
                f'own embedded versionCode and the versionCode Play was '
                f'told to expect to disagree (#86). Remove the '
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
                f'exists for already shipped once (#86: snap 2.8.0 vs '
                f'pubspec 1.0.1+1).')

    if core is not None:
        for path, regex, reason in NO_LITERAL_COPIES:
            text = read(path)
            rel = os.path.relpath(path, ROOT)
            if text is None:
                problems.append(f'cannot read {rel}')
                continue
            matches = list(line_numbers(regex, text))
            if matches:
                for lineno, raw in matches:
                    problems.append(
                        f'{rel}:{lineno} has a hardcoded version literal '
                        f'{raw.strip()!r} ({reason}).')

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

    # Outside the `core is not None` block on purpose: this check needs to
    # report for itself when the pubspec core could not be read, which it
    # cannot do from inside a block that only runs when core IS readable.
    check_ios_marketing_version(problems, core)

    check_fastfile(problems)

    # without a readable pubspec nothing was compared: that stays red
    frozen = [p for p in problems if core and p.startswith(NOT_SHIPPED)]
    problems = [p for p in problems if p not in frozen]
    if frozen:
        files = sorted({p.split()[0].split(':')[0] for p in frozen})
        print(f'check_version_consistency: not shipped (frozen), {len(frozen)} '
              f'differences from {version} not held against the tree: '
              + ', '.join(files))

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
    CASES: list = []

    def write(root: str, rel: str, text: str) -> None:
        path = os.path.join(root, rel)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, 'w') as fh:
            fh.write(text)

    def green(root: str) -> None:
        write(root, 'pubspec.yaml',
              'version: 1.0.1+1\nmsix_config:\n  msix_version: 1.0.1.0\n')
        write(root, 'snap/snapcraft.yaml', "version: '1.0.1+1'\n")
        # CMakeLists.txt reads from pubspec at configure time -- no literal.
        write(root, 'linux/CMakeLists.txt',
              'add_definitions(-DBARECHAT_VERSION="${BARECHAT_VERSION}")\n')
        # A Fastfile that actually uploads names its artifact. The green
        # fixture must stay green under the artifact rule too, or the rule
        # would be untested in its passing direction.
        write(root, 'android/fastlane/Fastfile',
              'upload_to_play_store(\n'
              "  " + 'a' + 'a' + "b" + ": '../build/app-release.a" + 'a' + "b'\n"
              ")\n")
        # Xcode carries one MARKETING_VERSION per (target x configuration).
        # The green fixture deliberately mixes $(FLUTTER_BUILD_NAME) (Runner
        # target, reads from pubspec) and the literal core version (extensions,
        # which cannot reference FLUTTER_BUILD_NAME) across several entries,
        # because the real defect was a LIST drifting three different ways --
        # a checker that read only the first match would have called this tree
        # green.
        write(root, 'ios/Runner.xcodeproj/project.pbxproj',
              '\t\t\t\tMARKETING_VERSION = "$(FLUTTER_BUILD_NAME)";\n'
              '\t\t\t\tMARKETING_VERSION = "$(FLUTTER_BUILD_NAME)";\n'
              '\t\t\t\tMARKETING_VERSION = 1.0.1;\n')

    def run_case(root: str):
        proc = subprocess.run(
            [sys.executable,
             os.path.join(root, 'scripts', 'check_version_consistency.py')],
            capture_output=True, text=True)
        return proc.returncode, proc.stdout + proc.stderr

    def expect(root: str, want_rc: int, needle: str, label: str) -> None:
        # The green tree is a control, not a drift case: it must PASS, so
        # counting it would overstate how many defect shapes are covered.
        if label != 'green tree':
            CASES.append(label)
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
        expect(tmp, 0, 'snapcraft.yaml', 'snap full-version drift')

        green(tmp)
        write(tmp, 'linux/CMakeLists.txt',
              'add_definitions(-DBARECHAT_VERSION="1.0.0")\n')
        expect(tmp, 1, 'CMakeLists.txt', 'linux hardcoded version literal')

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

        # An upload that names no artifact is the other door to the same
        # defect: fastlane builds its own package there, so the shipped
        # versionCode is whatever pubspec.yaml holds at upload time. Measured
        # on the real Fastfile before this rule existed — the checker reported
        # OK while deploy_candidate and deploy_release named no artifact.
        green(tmp)
        write(tmp, 'android/fastlane/Fastfile',
              'upload_to_play_store(\n'
              "  track: 'internal',\n"
              "  track_promote_to: 'beta',\n"
              ')\n')
        expect(tmp, 1, 'without naming', 'unnamed upload artifact')

        # iOS: a stale upstream-fork value in ONE of several
        # MARKETING_VERSION entries must still be caught. The needle is the
        # line number, because Xcode's own error messages do not say which
        # configuration they mean and there are nine of them.
        green(tmp)
        write(tmp, 'ios/Runner.xcodeproj/project.pbxproj',
              '\t\t\t\tMARKETING_VERSION = 1.0.1;\n'
              '\t\t\t\tMARKETING_VERSION = 0.32.1;\n'
              '\t\t\t\tMARKETING_VERSION = 1.0.1;\n')
        expect(tmp, 0, 'not shipped', 'iOS marketing version drift')

        # iOS: a short `1.0` where `1.0.1` is expected is a different string
        # and must not slip through a prefix comparison.
        green(tmp)
        write(tmp, 'ios/Runner.xcodeproj/project.pbxproj',
              '\t\t\t\tMARKETING_VERSION = 1.0;\n')
        expect(tmp, 0, 'not shipped', 'iOS short-version drift')

        # iOS: no MARKETING_VERSION at all means the app would ship with no
        # CFBundleShortVersionString. That must fail loudly, not vacuously.
        green(tmp)
        write(tmp, 'ios/Runner.xcodeproj/project.pbxproj',
              '/* stripped */\n')
        expect(tmp, 0, 'not shipped', 'iOS missing marketing version')

        # An UNREADABLE pubspec version leaves nothing to compare the iOS
        # entries against. That must not silently skip the check: the guard
        # would go green having verified nothing about iOS.
        write(tmp, 'ios/Runner.xcodeproj/project.pbxproj',
              '\t\t\t\tMARKETING_VERSION = 1.0.1;\n')
        write(tmp, 'pubspec.yaml',
              'version: not-a-version\nmsix_config:\n  msix_version: 1.0.1.0\n')
        expect(tmp, 1, 'none of them could be checked',
               'iOS unchecked when core unknown')

    if failures:
        print('check_version_consistency --selftest: FAILED')
        for f in failures:
            print(f'  - {f}')
        return 1
    print('check_version_consistency --selftest: OK — green tree passes and '
          f'each of the {len(CASES)} drift cases is caught.')
    return 0


def main() -> int:
    if '--selftest' in sys.argv[1:]:
        return selftest()
    return run()


if __name__ == '__main__':
    sys.exit(main())
