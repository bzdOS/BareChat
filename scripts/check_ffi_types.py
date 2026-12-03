#!/usr/bin/env python3

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Verify ffi_spec.yaml param types match the Rust ffi_room_* macro signatures.

Catches the 'setTyping i32 vs String' class of bug: barechat_set_typing was
declared `{name: typing, type: i32}` in the spec, but its Rust implementation
(ffi_room_str!) takes every extra param as `*const c_char`. Dart passed a raw
int where the FFI boundary expected a string pointer; 0 was read as a NULL
Pointer<Utf8>, and cstr(NULL) -> strlen(NULL) segfaulted on first composer
focus. All ffi_room_* macros (see native/ffi-core/src/lib.rs) take only
c_char* beyond room_id, so every corresponding spec param must be `string`.

Usage: python3 scripts/check_ffi_types.py
"""
import os
import re
import sys

import yaml

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SPEC = os.path.join(ROOT, 'ffi_spec.yaml')

# Number of *const c_char params the macro itself consumes beyond room_id —
# every one of them must be `type: string` in ffi_spec.yaml.
ROOM_MACRO_EXTRA_STR_PARAMS = {
    'ffi_room_void': 0,
    'ffi_room_str': 1,
    'ffi_room_str2': 2,
    'ffi_room_kick': 2,  # user_id, reason
}

INVOCATION_RE = re.compile(r'ffi_core::(ffi_room_\w+)!\(\s*\w+\s*,\s*(\w+)\s*,')


def _core_src() -> str:
    """Text of every Rust source file of the core crate (the library is split into modules; autogen.rs is
    generated and was never part of the old single lib.rs text)."""
    d = os.path.join(ROOT, 'native/barechat_core/src')
    names = sorted(n for n in os.listdir(d) if n.endswith('.rs') and n != 'autogen.rs')
    return '\n'.join(open(os.path.join(d, n), encoding='utf-8').read() for n in names)

def main() -> int:
    rust_src = _core_src()
    with open(SPEC) as f:
        spec = yaml.safe_load(f)
    spec_by_name = {fn['name']: fn for fn in spec['functions']}

    errors = []
    for m in INVOCATION_RE.finditer(rust_src):
        macro, fn_name = m.groups()
        extra_count = ROOM_MACRO_EXTRA_STR_PARAMS.get(macro)
        if extra_count is None:
            continue
        fn = spec_by_name.get(fn_name)
        if fn is None:
            continue  # missing-symbol case is check_ffi_symbols.py's job
        extra_params = [p for p in fn['params'] if p['name'] not in ('handle', 'room_id')]
        if len(extra_params) != extra_count:
            errors.append(
                f'{fn_name}: {macro} expects {extra_count} extra c_char* param(s), '
                f'spec declares {len(extra_params)}'
            )
            continue
        for p in extra_params:
            if p['type'] != 'string':
                errors.append(
                    f"{fn_name}: param '{p['name']}' is type: {p['type']!r} in ffi_spec.yaml "
                    f"but {macro} passes it as *const c_char (must be type: string)"
                )

    if errors:
        print('DRIFT: ffi_spec.yaml types disagree with Rust macro signatures:')
        for e in errors:
            print(f'  - {e}')
        return 1
    print('OK: ffi_spec.yaml param types match Rust ffi_room_* macro signatures')
    return 0


if __name__ == '__main__':
    sys.exit(main())
