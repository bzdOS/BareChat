#!/usr/bin/env python3

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""No string literal for a settings/preference key at a call site.

A typo in 'compactMode' reads the default silently. Keys come from
SettingKeys (generated, lib/barechat/generated/settings.g.dart) and PrefKeys
(lib/barechat/app/settings_keys.dart); this checker fails when
  * a call boolOf/doubleOf/stringOf/setBool/setDouble/setString/getBool/
    getDouble/getString/bcRead* or a `case` label takes a quoted settings key;
  * a quoted PrefKeys value appears anywhere in lib/ or test/ (except the
    allow-listed files below and settings_keys.dart itself);
  * SettingKeys does not list exactly the keys of kSettings (a stale
    generated file: run `dart run tool/gen.dart`).

Usage: check_pref_key_literals.py [--root DIR]   Exit 0 clean, 1 otherwise.
"""
import argparse
import re
import sys
from pathlib import Path

# Files allowed to keep a literal, with the reason.
ALLOW = {
    # generated from scripts/ffi_overrides.tpl.dart, which has no import block
    'lib/barechat/backend/rust_sdk_backend.dart',
    # library-style widget with a configurable key, default kept standalone
    'lib/widgets/theme_builder.dart',
    # the definitions themselves
    'lib/barechat/generated/settings.g.dart',
    'lib/barechat/app/settings_keys.dart',
}
# A JSON field of the core's protocol that happens to be spelled like a stored
# preference: it is not a key of the preference store, and PrefKeys would tie the
# wire format to the store. One row per (file, value).
WIRE_FIELDS = {
    ('lib/barechat/domain/chat_list_core_input.dart', 'manual_order'),
    ('lib/barechat/domain/chat_list_state.dart', 'unread_rooms'),
}
CALLS = (r'boolOf|doubleOf|stringOf|setBool|setDouble|setString|getBool|'
         r'getDouble|getString|bcReadBool|bcReadDouble|bcReadString')


def settings_keys(root):
    text = (root / 'lib/barechat/generated/settings.g.dart').read_text(encoding='utf-8')
    # a row is read whether the file is the generator's own output (one row per
    # line) or has been through `dart format`
    rows = re.findall(r"\bBcSettingRow\(\s*key:\s*'([A-Za-z0-9_]+)'", text)
    consts = re.findall(r"static const String (\w+)\s*=\s*'([A-Za-z0-9_]+)';", text)
    return rows, consts


def pref_values(root):
    text = (root / 'lib/barechat/app/settings_keys.dart').read_text(encoding='utf-8')
    return re.findall(r"static const String \w+ = '([^']+)';", text)


def check(root):
    problems = []
    rows, consts = settings_keys(root)
    if not rows:
        problems.append('settings.g.dart: no kSettings rows found')
    if [k for k, _ in consts] != rows or [v for _, v in consts] != rows:
        problems.append('settings.g.dart: SettingKeys does not match the kSettings keys '
                        '(run dart run tool/gen.dart)')
    prefs = pref_values(root)
    call = re.compile(r"\b(?:%s)\(\s*(?:\w+,\s*)?'(%s)'" % (CALLS, '|'.join(map(re.escape, rows))))
    case = re.compile(r"\bcase\s+'(%s)'\s*:" % '|'.join(map(re.escape, rows)))
    quoted_pref = re.compile(r"'(%s)'" % '|'.join(map(re.escape, prefs))) if prefs else None
    for base in ('lib', 'test'):
        for p in sorted((root / base).rglob('*.dart')):
            rel = p.relative_to(root).as_posix()
            if rel in ALLOW:
                continue
            text = p.read_text(encoding='utf-8')
            for rx in (call, case):
                for m in rx.finditer(text):
                    line = text.count('\n', 0, m.start()) + 1
                    problems.append(f"{rel}:{line}: literal settings key '{m.group(1)}' "
                                    f'(use SettingKeys.{m.group(1)})')
            if quoted_pref:
                for m in quoted_pref.finditer(text):
                    if (rel, m.group(1)) in WIRE_FIELDS:
                        continue
                    line = text.count('\n', 0, m.start()) + 1
                    problems.append(f"{rel}:{line}: literal pref key '{m.group(1)}' (use PrefKeys)")
    return problems


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument('--root', default=str(Path(__file__).resolve().parent.parent))
    args = ap.parse_args(argv)
    problems = check(Path(args.root))
    for p in problems:
        print(p)
    if problems:
        return 1
    print('check_pref_key_literals: OK')
    return 0


if __name__ == '__main__':
    sys.exit(main())
