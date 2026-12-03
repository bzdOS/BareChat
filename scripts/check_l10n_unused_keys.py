#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Flag template (intl_en.arb) keys that nothing references.

check_l10n_orphan_keys.py catches keys that exist only in a locale file. This
is the other direction: a key the template DOES have but nothing uses, e.g.
after a widget was removed (loginStaySignedIn after the dead checkbox went).
Such a key still costs a translation slot in 57 locale files.

A key counts as used when ANY of these holds:
  * lib/ (outside lib/l10n/): its name appears as an identifier token in a
    .dart file (`l10n.key`, `L10n.of(context).key`, a tear-off, a map entry; a
    mention in a comment also counts, which only makes the check lenient);
  * test/ and tool/ (.dart and .py): it is read as a member (`L10nEn().key`,
    `l10n.key`) or named as a string literal (`arb['key']`, `["key", ...]`).
    A bare word is NOT enough there: a variable called `spaceName` or a
    trailing `// key` comment does not keep an arb key alive. These roots are
    scanned because tests and the Python scenario tools really do read keys
    (tool/android_scenario/redaction_gate.py raises KeyError if one is gone).

Keys looked up some other way (a script that hardcodes the key, see
check_arb_duplicates.py ALLOWED) are listed in
scripts/l10n_unused_keys_allowlist.txt, one key per line, `#` comments allowed.
An allowlist entry that is not a template key, or that is in fact used, is
itself an error, so the list cannot rot.

Exit 0 clean, 1 on a finding, 2 if the inputs cannot be read.
Usage: check_l10n_unused_keys.py [--root DIR]
"""
import json
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
IDENT = re.compile(r'[A-Za-z_][A-Za-z0-9_]*')


MEMBER = re.compile(r'\.\s*([A-Za-z_][A-Za-z0-9_]*)')
QUOTED = re.compile(r"""['"]([A-Za-z_][A-Za-z0-9_]*)['"]""")


def _files(root, top, exts, skip=None):
    base = os.path.join(root, top)
    for dirpath, _dirs, files in os.walk(base):
        if skip and os.path.abspath(dirpath).startswith(os.path.abspath(skip)):
            continue
        for f in files:
            if f.endswith(exts):
                yield os.path.join(dirpath, f)


def used_identifiers(root):
    seen = set()
    for path in _files(root, 'lib', ('.dart',), os.path.join(root, 'lib', 'l10n')):
        with open(path, encoding='utf-8') as fh:
            seen.update(IDENT.findall(fh.read()))
    for top in ('test', 'tool'):
        for path in _files(root, top, ('.dart', '.py')):
            with open(path, encoding='utf-8', errors='replace') as fh:
                text = fh.read()
            seen.update(MEMBER.findall(text))
            seen.update(QUOTED.findall(text))
    return seen


def load_allowlist(path):
    out = []
    if os.path.exists(path):
        with open(path, encoding='utf-8') as fh:
            for line in fh:
                line = line.split('#', 1)[0].strip()
                if line:
                    out.append(line)
    return out


def check(root, allowlist_path):
    arb = os.path.join(root, 'lib', 'l10n', 'intl_en.arb')
    with open(arb, encoding='utf-8') as fh:
        keys = {k for k in json.load(fh) if not k.startswith('@')}
    used = used_identifiers(root)
    allow = load_allowlist(allowlist_path)
    problems = []
    for k in sorted(keys - used - set(allow)):
        problems.append(f'unused arb key: {k} (no reference under lib/; remove it '
                        f'from every arb or add it to the allowlist)')
    for k in allow:
        if k not in keys:
            problems.append(f'allowlist entry is not a template key: {k}')
        elif k in used:
            problems.append(f'allowlist entry is referenced after all: {k}')
    return problems


def main(argv):
    root = os.path.dirname(HERE)
    if '--root' in argv:
        root = os.path.abspath(argv[argv.index('--root') + 1])
    try:
        problems = check(root, os.path.join(root, 'scripts',
                                            'l10n_unused_keys_allowlist.txt'))
    except (OSError, json.JSONDecodeError) as err:
        print(f'check_l10n_unused_keys: {err}', file=sys.stderr)
        return 2
    for p in problems:
        print(p)
    if problems:
        print(f'check_l10n_unused_keys: {len(problems)} finding(s)')
        return 1
    print('check_l10n_unused_keys: OK')
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
