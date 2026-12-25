#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""No new find.byIcon in test/barechat: a widget is found by its schema id.

An icon is a drawing: one pass swaps the whole set, and `findsNothing` by the old
icon then stays green with the control on screen. The ceiling only goes down, and
`findGlyph` counts the same as `find.byIcon`. A Material icon the design has its
own glyph for, or a filled one with an outlined variant, is not named in test/
at all: no screen draws it, so a check by it can only pass.
"""
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parents[1]
# not yet passed, by name; emptied by the second run
EXCEPT = ()
CEILING = 167


def count(root: pathlib.Path) -> int:
    return sum(len(re.findall(r'find\.byIcon\(|findGlyph\(', p.read_text(encoding='utf-8')))
               for p in sorted((root / 'test/barechat').rglob('*.dart'))
               if p.name != 'glyph_finder.dart')


def retired(root: pathlib.Path) -> list[str]:
    table = (root / 'schema/design_icon_map.xml').read_text(encoding='utf-8')
    pairs = dict(re.findall(r'<icon material="(\w+)" pair="(\w+)"', table))
    gone = {n for n, pair in pairs.items() if pair != 'none'}
    gone |= {n for n in pairs
             if not re.search(r'_(outlined|outline)$', n)
             and (f'{n}_outlined' in pairs or f'{n}_outline' in pairs)}
    return [f'{p.relative_to(root)}: Icons.{m}'
            for p in sorted((root / 'test').rglob('*.dart'))
            if str(p.relative_to(root)) not in EXCEPT
            for m in re.findall(r'\bIcons\s*\.\s*(\w+)', p.read_text(encoding='utf-8'))
            if m in gone]


def main() -> int:
    named = retired(ROOT)
    if named:
        print('check_test_icon_finders: icons no screen draws any more:\n  ' + '\n  '.join(named))
        return 1
    found = count(ROOT)
    if found > CEILING:
        print(f'check_test_icon_finders: {found} find.byIcon in test/barechat, the ceiling is '
              f'{CEILING}: find the widget by its schema id (support/finders.g.dart)')
        return 1
    note = f'; lower CEILING to {found}' if found < CEILING else ''
    print(f'check_test_icon_finders: OK, {found} of {CEILING}{note}')
    return 0


if __name__ == '__main__':
    sys.exit(main())
