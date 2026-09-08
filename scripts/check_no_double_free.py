#!/usr/bin/env python3

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Guard against double-free in the hand-written FFI overrides template.

_fromUtf8(ptr) (see scripts/gen_ffi.py) already frees `ptr` via
barechat_free_string — Rust's allocator. A malloc.free(ptr) on the same
pointer afterwards frees it a SECOND time with the wrong allocator (Dart's
malloc, not Rust's CString::from_raw). This crashed room-open with
'double free or corruption (fasttop)' before being fixed in 6 methods.

Legitimate malloc.free calls target pointers created by _toUtf8/_mallocBytes
(Dart-owned) in the same method — those are unaffected, since this check
only flags a pointer that is BOTH passed to _fromUtf8 and later malloc.free'd
within the same method body.

Usage: python3 scripts/check_no_double_free.py
"""
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
TPL = os.path.join(ROOT, 'scripts/ffi_overrides.tpl.dart')


def method_blocks(src: str):
    """Yield (start_line, text) for each top-level (2-space indent) method
    body, delimited by brace balance."""
    lines = src.splitlines()
    i = 0
    while i < len(lines):
        line = lines[i]
        if re.match(r'^  \S', line) and '{' in line:
            depth = line.count('{') - line.count('}')
            block = [line]
            j = i + 1
            while depth > 0 and j < len(lines):
                block.append(lines[j])
                depth += lines[j].count('{') - lines[j].count('}')
                j += 1
            yield i + 1, '\n'.join(block)
            i = j
        else:
            i += 1


def main() -> int:
    with open(TPL) as f:
        src = f.read()

    errors = []
    for lineno, block in method_blocks(src):
        borrowed = set(re.findall(r'_fromUtf8\((\w+)\)', block))
        freed = set(re.findall(r'malloc\.free\((\w+)\)', block))
        double_freed = borrowed & freed
        if double_freed:
            errors.append(
                f'line {lineno}: malloc.free() on Rust-owned pointer(s) '
                f'{sorted(double_freed)} — already freed by _fromUtf8()'
            )

    if errors:
        print(f'DRIFT: possible double-free in {os.path.relpath(TPL, ROOT)}:')
        for e in errors:
            print(f'  - {e}')
        return 1
    print(f'OK: no double-free patterns in {os.path.relpath(TPL, ROOT)}')
    return 0


if __name__ == '__main__':
    sys.exit(main())
