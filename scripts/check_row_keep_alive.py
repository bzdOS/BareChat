#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
"""A list of rows made from data does not keep a row that left the screen.

A pressed or hovered row asks its list to keep it. The list then holds the row
without laying it out, and a tooltip that opens over it in that frame makes
every hit test of the list throw: no click, wheel or hover works any more.
A list of fixed children (a form with text fields) keeps the default."""

import re
import sys
from pathlib import Path

LIST = re.compile(r'\b(?:(?:ListView|GridView)\.(?:builder|separated)|Sliver(?:List|Grid)\.(?:builder|separated)'
                  r'|SliverChildBuilderDelegate|ListView|GridView)\(')
MADE = re.compile(r'\bchildren:\s*(?:\[\s*for \(|[\w.()]+\.map\()')
BY_HAND = re.compile(r'\b(?:SliverReorderableList|ReorderableListView(?:\.builder)?)\(')
KEEPS = re.compile(r'\bAutomaticKeepAliveClientMixin\b|\bwantKeepAlive\b')


def blank_comments(text):
    return re.sub(r'^\s*//.*$', '', text, flags=re.M)


def call(text, start):
    """The argument text of the call whose '(' ends at start."""
    depth = 1
    for i in range(start, len(text)):
        depth += {'(': 1, ')': -1}.get(text[i], 0)
        if depth == 0:
            return text[start:i]
    return text[start:]


def own(args):
    """The arguments of the call itself, without those of the calls inside it."""
    out, depth = [], 0
    for ch in args:
        depth -= ch in ')]}'
        if depth == 0:
            out.append(ch)
        depth += ch in '([{'
    return ''.join(out)


def violations(root):
    found = []
    for path in sorted(Path(root, 'lib').rglob('*.dart')):
        name = path.relative_to(root).as_posix()
        text = blank_comments(path.read_text(encoding='utf-8'))

        def add(at, what):
            found.append(f'{name}:{text.count(chr(10), 0, at) + 1}: {what}')

        for m in LIST.finditer(text):
            args = call(text, m.end())
            if m.group() in ('ListView(', 'GridView(') and not MADE.search(args):
                continue
            if 'addAutomaticKeepAlives: false' not in own(args):
                add(m.start(), f'{m.group()[:-1]} without addAutomaticKeepAlives: false')
        for m in BY_HAND.finditer(text):
            if 'BCUnkeptRow(' not in call(text, m.end()):
                add(m.start(), f'{m.group()[:-1]} without BCUnkeptRow around its rows')
        for m in KEEPS.finditer(text):
            add(m.start(), f'{m.group()}: keep the state in PageStorage')
    return found


def main():
    found = violations(Path(__file__).resolve().parent.parent)
    for line in found:
        print(line)
    return 1 if found else 0


if __name__ == '__main__':
    sys.exit(main())
