#!/usr/bin/env python3

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Forbid a test from draining an entire CLASS of exception it means to tolerate one of.

The defect this exists for
--------------------------
On 2026-08-27 the app's main screen shipped with a visible Flutter layout
overflow — the AppBar title Row overflowing by 76 pixels, rendered on screen as
the yellow-and-black "OVERFLOWED BY" banner in a debug build — while 1724 tests
stayed green. This is why:

    void drainKnownExceptions(WidgetTester tester) {
      var e = tester.takeException();
      while (e != null) {
        expect(e.toString(), contains('RenderFlex overflowed'),
            reason: 'Unexpected exception during BCChatView pump: $e');
        e = tester.takeException();
      }
    }

The intent was legitimate and documented: one specific, known, pre-existing
overflow in a custom `leading` Row wider than AppBar's fixed 56dp slot. The
implementation accepts ANY number of overflow exceptions, from ANY source in the
widget, with no bound. So when a SECOND, unrelated overflow appeared later in the
same widget, the drain written for the first silently absorbed it — and three
separate test files had copied the same unbounded helper.

The rule
--------
Tolerating a known defect in a test is legitimate. Tolerating it BY CLASS is not.
A drain must pin the specific instance: assert on the count, or on a distinguishing
substring of the specific message, or on the specific widget. "Any exception whose
text contains 'RenderFlex overflowed' is fine" makes the test blind to every future
member of the most common layout-defect class in Flutter.

Concretely, a compliant drain does at least one of:
  * asserts an exact expected count (`expect(drained, 1)`),
  * matches something specific to the known instance beyond the class name
    (a pixel count, a widget name, a distinguishing phrase),
  * is scoped to a single `takeException()` rather than a `while` loop.

What this checker looks for
---------------------------
A loop that repeatedly calls `takeException()` and whose only assertion is a
`contains(...)` on a broad error-class name. It reports the file and line and
says what would make it compliant. It deliberately does NOT ban `takeException()`
— draining is a normal, necessary tool.

Honest limits
-------------
This is a source-pattern check over Dart test files, not an AST analysis, so a
drain written in an unusual shape can evade it. It catches the shape that
actually occurred and was copied three times, which is what a regression gate is
for. It cannot judge whether a pinned count is the RIGHT count — only that
someone committed to one.

Usage: python3 scripts/check_test_exception_drains.py
Exit 0 = no unbounded class-level drains, or every one is explicitly allowed.
Exit 1 = at least one unexplained unbounded drain.
Exit 2 = the test tree could not be read at all — loud, never a vacuous pass.
"""
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
TEST_DIRS = [os.path.join(ROOT, 'test'), os.path.join(ROOT, 'integration_test')]

# Error-class names broad enough that tolerating them wholesale hides new
# defects. Add to this list when a new class turns out to be over-drained.
BROAD_CLASSES = [
    'RenderFlex overflowed',
    'A RenderFlex overflowed',
    'overflowed by',
    'Failed assertion',
    'Exception',
]

# Drains that are known and accepted, each with a CONCRETE reason. An entry is a
# claim that someone looked and decided the breadth is genuinely necessary --
# which should be rare, because pinning a count is nearly always possible.
ALLOWED = {}

DRAIN_LOOP = re.compile(
    r'while\s*\([^)]*!=\s*null[^)]*\)\s*\{(?P<body>(?:[^{}]|\{[^{}]*\})*)\}',
    re.S,
)


def dart_test_files():
    out = []
    for d in TEST_DIRS:
        if not os.path.isdir(d):
            continue
        for dirpath, _, files in os.walk(d):
            for f in files:
                if f.endswith('.dart'):
                    out.append(os.path.join(dirpath, f))
    return sorted(out)


def line_of(text: str, index: int) -> int:
    return text.count('\n', 0, index) + 1


def main() -> int:
    files = dart_test_files()
    if not files:
        print('check_test_exception_drains: found NO Dart test files under '
              f'{", ".join(os.path.relpath(d, ROOT) for d in TEST_DIRS)} — the '
              'layout has probably changed. Failing loudly rather than reporting '
              'a vacuous pass.')
        return 2

    problems = []
    scanned = 0
    for path in files:
        with open(path, encoding='utf-8', errors='replace') as fh:
            text = fh.read()
        if 'takeException' not in text:
            continue
        scanned += 1
        rel = os.path.relpath(path, ROOT)
        for m in DRAIN_LOOP.finditer(text):
            body = m.group('body')
            if 'takeException' not in body:
                continue
            # Compliant if it pins a count, or matches something narrower than
            # the class name, or is not actually a class-level tolerance.
            pins_count = re.search(r'expect\(\s*\w*[Cc]ount\w*\s*,|\+\+|\bdrained\b', body)
            broad = [c for c in BROAD_CLASSES if f"'{c}'" in body or f'"{c}"' in body]
            if not broad or pins_count:
                continue
            # A `contains` with extra specificity (a number, a widget name) is fine.
            specific = re.search(r"contains\(\s*'[^']*(\d|Widget|Row|Column|BC[A-Z])", body)
            if specific:
                continue
            line = line_of(text, m.start())
            key = f'{rel}:{line}'
            if key in ALLOWED:
                continue
            problems.append((key, broad[0]))

    print(f'check_test_exception_drains: {scanned} test file(s) call '
          f'takeException().')

    if problems:
        print(f'\n{len(problems)} UNBOUNDED class-level drain(s):')
        for key, cls in problems:
            print(f'  {key}  drains every exception containing {cls!r}')
        print('\nTolerating a known defect is fine; tolerating it BY CLASS is not.\n'
              'Make it compliant by doing any one of:\n'
              '  * counting the drained exceptions and asserting the exact number,\n'
              '  * matching something specific to the known instance (a pixel\n'
              '    count, the offending widget name) rather than the class name,\n'
              '  * draining a single takeException() instead of looping.\n'
              'Or add the location to ALLOWED with a concrete reason why the\n'
              'breadth is genuinely necessary — which should be rare.')
        return 1

    print('OK: no unbounded class-level exception drains.')
    return 0


if __name__ == '__main__':
    sys.exit(main())
