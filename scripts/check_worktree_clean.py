# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
#!/usr/bin/env python3
"""Refuse a working tree that carries untracked files.

An untracked file is one of exactly two things and there is no third case: junk
that belongs in `.gitignore`, or real work that belongs in a commit. Both are
decisions someone has to make, and an untracked file is the state of not having
made either -- which is fine for an hour and corrosive over a week, because the
pile grows until nobody can tell the two apart by looking.

This exists because that is what happened here. The tree accumulated 30-odd
untracked files across a long device-debugging session: throwaway adb login
scripts (`_login_try.py`, `_pmclear_login.sh`, `_submit3.sh`), devctl screenshot
pairs, sqlite WAL/SHM sidecars from the test homeserver, half a dozen `_state*.db`
files. That part was only noise. The part that mattered was mixed into the same
pile and indistinguishable from it: the E2EE Phase A CS-API evidence and about a
dozen live test harnesses (`tool/harness/phase1_e2ee.dart`, `tool/dur_*.dart`,
`tool/test_*.dart`) which existed on exactly one machine and nowhere else. A
disk failure or a careless `git clean -fdx` would have destroyed work that a
requirements audit was already citing as evidence. Sorting it out took four
commits (40ac00166, b712f6ada, 8b4203c33, 26b4650d4) and the sorting could only
be done by the person who remembered what each file was for -- which is the
reason a gate is worth more here than a tidy-up.

Design decisions, because each of them changes what this gate is worth:

  * Untracked files (`??`) FAIL. That is the whole point above.

  * Modified-but-uncommitted TRACKED files (` M`, `MM`, `AM`, a rename, a
    deletion) do NOT fail by default. Two reasons, and the second is the real
    one. First, every developer and every agent mid-edit has them; a gate that
    fires on the normal state of working is a gate people learn to run with
    `|| true`, and then it protects nothing. Second, and decisively: a modified
    tracked file cannot be LOST. Its base version is in history, `git diff`
    shows exactly what changed, and `git stash`/`git checkout --` recover it.
    The loss this gate exists to prevent -- content that lives on one machine
    and in no object database anywhere -- is only possible for untracked files.
    So they are reported (you should know what is dirty) but do not set the exit
    code. `--strict` makes them fail too, for a pre-release or pre-push run
    where "nothing uncommitted at all" is the actual requirement.

  * It is safe in a fresh agent worktree. `git status` is scoped to the worktree
    it runs in, so a just-created `git worktree add` is clean and this passes
    immediately. `.claude/worktrees/` is itself gitignored, so nested agent
    worktrees never appear as untracked files in the parent checkout either.
    The two things a fresh worktree must have hardlinked or generated before it
    can run anything -- `native/barechat_core/target/debug/libbarechat_core.so`
    and `flutter gen-l10n`'s `lib/l10n/*.dart` -- are both gitignored, so
    setting a worktree up does not trip this.

  * Nothing the build generates trips it, checked rather than assumed:
    `flutter gen-l10n` -> `lib/l10n/*.dart` (gitignored), `cargo build` ->
    `native/*/target/` and the bare `native/barechat_core/target` symlink form
    (both gitignored), `flutter pub get` -> `.dart_tool/` (gitignored) and
    `pubspec.lock` (tracked, and `integrate.yaml` already gates its diff),
    `flutter test` -> `coverage/` (gitignored), running these Python checkers ->
    `scripts/__pycache__/` (covered by the `*.pyc` rule, so the directory never
    surfaces in `git status` at all). Verified empirically in a clean checkout
    after gen-l10n and cargo build: `git status --porcelain` is empty.

  * `-uall`, not the default directory collapsing. `git status --porcelain`
    reports a wholly-untracked directory as a single `foo/` line, and a gate
    that says "foo/" instead of naming the file is a gate whose output you have
    to go investigate. Every offending path is printed.

Exit 0 clean, 1 on a finding, 2 if git cannot be consulted (not a clean result:
refusing to report a pass we did not establish).
"""
import os
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def status_lines():
    """Every porcelain-v1 status line, or None if git could not be asked."""
    try:
        proc = subprocess.run(
            ['git', 'status', '--porcelain', '-uall'],
            cwd=ROOT, capture_output=True, text=True)
    except OSError as err:
        print(f'check_worktree_clean: cannot run git: {err}', file=sys.stderr)
        return None
    if proc.returncode != 0:
        print(f'check_worktree_clean: git status failed '
              f'({proc.returncode}): {proc.stderr.strip()}', file=sys.stderr)
        return None
    return [ln for ln in proc.stdout.split('\n') if ln.strip()]


def main(argv=()):
    strict = '--strict' in argv
    lines = status_lines()
    if lines is None:
        return 2

    untracked, dirty = [], []
    for line in lines:
        code, path = line[:2], line[3:]
        (untracked if code == '??' else dirty).append((code, path))

    if dirty:
        label = 'must also be committed (--strict)' if strict \
            else 'are fine mid-edit -- their base version is in history'
        print(f'check_worktree_clean: {len(dirty)} modified tracked file(s), '
              f'which {label}:')
        for code, path in dirty:
            print(f'  {code} {path}')
        print()

    if untracked:
        print(f'check_worktree_clean: {len(untracked)} untracked file(s):')
        for _code, path in untracked:
            print(f'  ?? {path}')
        print('\nAn untracked file is either junk that belongs in .gitignore or '
              'real work that belongs in a commit, and there is no third case. '
              'Decide per file: `git add` it, or add a pattern (with a comment '
              'saying what it is) to .gitignore. Leaving it is how a dozen '
              'one-of-a-kind test harnesses came to exist on a single machine '
              'and nowhere else.')
        return 1

    if strict and dirty:
        print('check_worktree_clean: no untracked files, but --strict was '
              'asked and the tree has uncommitted changes.')
        return 1

    print('check_worktree_clean: no untracked files'
          + ('' if not dirty else f' ({len(dirty)} tracked file(s) modified)')
          + '. That is not a statement that everything worth committing has '
            'been committed -- only that nothing is sitting outside git '
            'unnoticed.')
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
