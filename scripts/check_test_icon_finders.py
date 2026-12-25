#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""No new find.byIcon in test/barechat: a widget is found by its schema id.

An icon is a drawing: one pass swaps the whole set, and `findsNothing` by the old
icon then stays green with the control on screen. The ceiling only goes down.
"""
import pathlib
import sys

ROOT = pathlib.Path(__file__).resolve().parents[1]
CEILING = 172


def count(root: pathlib.Path) -> int:
    return sum(p.read_text(encoding='utf-8').count('find.byIcon(')
               for p in sorted((root / 'test/barechat').rglob('*.dart')))


def main() -> int:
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
