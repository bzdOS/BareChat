#!/usr/bin/env python3

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Check that moving a hand-written wrapper into the generator changed nothing.

Usage: python3 scripts/check_gen_equiv.py OLD.dart NEW.dart METHOD [METHOD ...]
       python3 scripts/check_gen_equiv.py --selftest

Compares the body of each METHOD in OLD.dart (the generated backend before the
move) with NEW.dart (after). Strict: signature, error text, the native call and
its argument expressions, the frees. Ignored: whole-line `//` comments, whitespace, braces, semicolons, a
trailing comma in a parameter list, and the names of the marshalled locals
(`final r = _toUtf8(roomId)` and `final _roomId = _toUtf8(roomId)` both become
`@roomId`) and of the native call's result variable (`final x = _f(_handle, ...)`).

A method's block is defined explicitly: it starts at the first line of the file
that declares `Future<...> METHOD(` (a preceding `@override` line is dropped)
and ends at the `}` that closes the first curly brace opened after the
parameter list's closing parenthesis (braces inside the parameter list, such as
`{String? reason}`, are skipped; a `=>` body is not supported and counts as
missing). A method missing
from either file is a difference. Exit 0 only when every method matches.
"""
import contextlib
import io
import re
import sys


def block(src, name):
    lines = src.split('\n')
    decl = re.compile(r'^\s*(?:@override\s+)?Future<.+?>\s+' + re.escape(name) + r'\(')
    for i, line in enumerate(lines):
        if decl.match(line):
            text = '\n'.join(lines[i:])
            par, depth, seen = 0, 0, False
            for k, ch in enumerate(text):
                if ch == '(':
                    par += 1
                elif ch == ')':
                    par -= 1
                elif par == 0 and ch == '{':
                    depth += 1
                    seen = True
                elif par == 0 and ch == '}':
                    depth -= 1
                    if seen and depth == 0:
                        return text[:k + 1]
            return None  # no brace body (e.g. `=>`) or unbalanced: treat as missing
    return None


def norm(b):
    b = re.sub(r'^\s*@override\s*', '', b)
    b = re.sub(r'(?m)^\s*//.*$', '', b)  # whole-line comments are not behaviour
    local = {}
    for m in re.finditer(r'final (\w+) = (?:_toUtf8\((?:jsonEncode\()?(\w+)|(\w+) != null \? _toUtf8\()', b):
        local[m.group(1)] = m.group(2) or m.group(3)
    for m in re.finditer(r'final (\w+) = _\w+\(_handle', b):
        local[m.group(1)] = '#result'
    for k, v in local.items():
        b = re.sub(r'\b' + re.escape(k) + r'\b', '@' + v, b)
    b = re.sub(r',\s*\)', ')', b)
    return re.sub(r'[\s{};]', '', b)


def compare(old, new, names):
    bad = 0
    for n in names:
        a, b = block(old, n), block(new, n)
        if a is None or b is None or norm(a) != norm(b):
            bad += 1
            print(f'DIFF {n}' + (' (missing)' if a is None or b is None else ''))
    print(f'compared {len(names)} differ {bad}')
    return bad


def selftest():
    base = ("  @override\n  Future<void> f(String roomId, bool on) async {\n    _check();\n"
            "    final r = _toUtf8(roomId);\n    try {\n      final x = _f(_handle, r, on ? 1 : 0);\n"
            "      if (x != 0) throw Exception('Boom');\n    } finally { malloc.free(r); }\n  }\n")
    same = base.replace('final r', 'final _roomId').replace('(_handle, r,', '(_handle, _roomId,').replace('malloc.free(r)', 'malloc.free(_roomId)')
    one_line = ("  @override Future<void> f(String roomId, bool on) async { _check(); final r = _toUtf8(roomId); try { final x = _f(_handle, r, on ? 1 : 0); if (x != 0) throw Exception('Boom'); } finally { malloc.free(r); } }\n")
    cases = [
        ('identical layout-changed', same, 0), ('one-line form', one_line, 0),
        ('result variable renamed', base.replace('final x', 'final res').replace('(x != 0)', '(res != 0)'), 0),
        ('error text changed', base.replace('Boom', 'Boom2'), 1),
        ('bool arg changed', base.replace('on ? 1 : 0', 'on'), 1),
        ('free dropped', base.replace(' finally { malloc.free(r); }', ' finally { }'), 1),
        ('async dropped', base.replace(') async {', ') {'), 1),
        ('whole-line comment added', base.replace('    _check();\n', '    _check();\n    // note\n'), 0),
        ('code hidden as a comment', base.replace('    _check();\n', '    // _check();\n'), 1),
        ('method missing', 'void other() {}\n', 1),
    ]
    ok = True
    for label, new, want in cases:
        with contextlib.redirect_stdout(io.StringIO()):
            got = compare(base, new, ['f'])
        flag = (got == want) if want == 0 else (got > 0)
        print(f'{"ok  " if flag else "FAIL"} {label}: differ={got}')
        ok = ok and flag
    # A multi-line signature with a named param: the block must reach the real
    # closing brace, so a change after the params is seen (it was once cut short).
    ml = "  @override\n  Future<void> g(\n    String a, {String? r}\n  ) async {\n    _check();\n    _g(_handle);\n  }\n"
    for label, new, want in [('multi-line signature same', ml.replace('\n    ', '\n      '), 0),
                             ('multi-line signature body changed', ml.replace('_g(', '_h('), 1)]:
        with contextlib.redirect_stdout(io.StringIO()):
            got = compare(ml, new, ['g'])
        flag = (got == want) if want == 0 else (got > 0)
        print(f'{"ok  " if flag else "FAIL"} {label}: differ={got}')
        ok = ok and flag
    return 0 if ok else 1


def main(argv):
    if argv[1:] == ['--selftest']:
        return selftest()
    if len(argv) < 4:
        print(__doc__)
        return 2
    old, new = (open(p).read() for p in argv[1:3])
    return 1 if compare(old, new, argv[3:]) else 0


if __name__ == '__main__':
    sys.exit(main(sys.argv))
