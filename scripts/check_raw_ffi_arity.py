#!/usr/bin/env python3

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Verify raw dart:ffi bindings in test/ and tool/ match the real C ABI arity.

Unlike ffi_spec.yaml (used by gen_ffi.py for the production backend),
test/barechat/rust_ffi_smoke_test.dart and tool/e2e_server_check.dart
hand-roll their own dart:ffi typedefs directly against libbarechat_core.so,
bypassing the codegen entirely — so check_ffi_types.py/check_gen.py never
see them.

This is exactly the class of bug that segfaulted barechat_init: both files
declared it as a 0-argument function and called it with 0 arguments, while
the real Rust fn takes one *const c_char db_path param. Calling a native
function through a Dart binding with the wrong argument count is undefined
behavior at the C ABI level — the missing/extra argument register holds
whatever a prior FFI call left there, which Rust then reads as if it were
a real parameter.

Usage: python3 scripts/check_raw_ffi_arity.py
"""
import glob
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

# ffi_room_*/ffi_client_* macros expand to a fixed-shape extern "C" fn not
# visible as source text — total param count (handle + room_id, if any,
# + macro-specific extras). See native/ffi-core/src/lib.rs for the macros.
MACRO_ARITY = {
    'ffi_room_void': 2,   # handle, room_id
    'ffi_room_str': 3,    # handle, room_id, param
    'ffi_room_str2': 4,   # handle, room_id, p1, p2
    'ffi_room_kick': 4,   # handle, room_id, user_id, reason
    'ffi_client_void': 1,  # handle
    'ffi_client_json': 1,  # handle
    'ffi_client_str': 2,   # handle, param
}

MACRO_INVOCATION_RE = re.compile(
    r'ffi_core::(\w+)!\(\s*\w+\s*,\s*(\w+)\s*,'
)


def split_top_level(params_src: str) -> list:
    """Split a parameter list on top-level commas. These signatures only use
    simple pointer/integer C types (no generics), so no depth tracking beyond
    plain parens is needed — and none of them nest parens either."""
    parts = [p.strip() for p in params_src.split(',')]
    return [p for p in parts if p]


def _core_src() -> str:
    """Text of every Rust source file of the core crate (the library is split into modules; autogen.rs is
    generated and was never part of the old single lib.rs text)."""
    d = os.path.join(ROOT, 'native/barechat_core/src')
    names = sorted(n for n in os.listdir(d) if n.endswith('.rs') and n != 'autogen.rs')
    return '\n'.join(open(os.path.join(d, n), encoding='utf-8').read() for n in names)

def rust_arities() -> dict:
    src = _core_src()

    arities = {}

    # Raw `pub extern "C" fn NAME(...)` — param list may span multiple lines.
    for m in re.finditer(r'pub extern "C" fn (\w+)\s*\(', src):
        name = m.group(1)
        start = m.end()  # just after the opening '('
        depth = 1
        i = start
        while depth > 0 and i < len(src):
            if src[i] == '(':
                depth += 1
            elif src[i] == ')':
                depth -= 1
            i += 1
        params_src = src[start:i - 1]
        arities[name] = len(split_top_level(params_src))

    # Macro-generated functions.
    for m in MACRO_INVOCATION_RE.finditer(src):
        macro, fn_name = m.groups()
        if macro in MACRO_ARITY and fn_name not in arities:
            arities[fn_name] = MACRO_ARITY[macro]

    return arities


TYPEDEF_RE = re.compile(
    r'typedef\s+(_\w+)\s*=\s*[\w<>?]+\s+Function\(([^)]*)\)\s*;'
)
LOOKUP_RE = re.compile(
    r'lookupFunction<\s*(_\w+)\s*,\s*_\w+\s*>\(\s*[\'"](\w+)[\'"]\s*\)'
)


def dart_ffi_files() -> list:
    files = glob.glob(os.path.join(ROOT, 'test', '**', '*.dart'), recursive=True)
    files += glob.glob(os.path.join(ROOT, 'tool', '**', '*.dart'), recursive=True)
    return [f for f in files if "import 'dart:ffi'" in open(f).read()]


def main() -> int:
    arities = rust_arities()
    errors = []

    for path in dart_ffi_files():
        with open(path) as f:
            src = f.read()
        typedef_arity = {
            name: len(split_top_level(params))
            for name, params in TYPEDEF_RE.findall(src)
        }
        rel = os.path.relpath(path, ROOT)
        for typedef_name, symbol in LOOKUP_RE.findall(src):
            if typedef_name not in typedef_arity:
                continue  # malformed/unrelated typedef — not this check's job
            if symbol not in arities:
                continue  # missing-symbol case is check_ffi_symbols.py's job
            dart_n = typedef_arity[typedef_name]
            rust_n = arities[symbol]
            if dart_n != rust_n:
                errors.append(
                    f"{rel}: '{symbol}' called via {typedef_name} with "
                    f"{dart_n} arg(s), but the real C function takes {rust_n}"
                )

    if errors:
        print('DRIFT: raw dart:ffi bindings disagree with the C ABI:')
        for e in errors:
            print(f'  - {e}')
        return 1
    print('OK: raw dart:ffi bindings in test/ and tool/ match the C ABI arity')
    return 0


if __name__ == '__main__':
    sys.exit(main())
