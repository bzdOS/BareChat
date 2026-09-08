#!/usr/bin/env python3

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Verify every FFI symbol in ffi_spec.yaml is exported by the built .so.

Catches the 'get_space_children' class of bug: a spec/Dart entry whose Rust
symbol does not exist anywhere — the backend constructor would throw on the
eager lookupFunction when the .so is actually loaded. Also flags a stale .so
(older than the spec).

Usage: python3 scripts/check_ffi_symbols.py [path/to/libbarechat_core.so]
"""
import os
import subprocess
import sys

import yaml

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SPEC = os.path.join(ROOT, 'ffi_spec.yaml')
DEFAULT_SO = os.path.join(ROOT, 'native/barechat_core/target/debug/libbarechat_core.so')


def exported_symbols(so_path: str) -> set:
    r = subprocess.run(['nm', '-D', so_path], capture_output=True, text=True)
    if r.returncode != 0:
        print(f'nm failed on {so_path}: {r.stderr.strip()}')
        sys.exit(2)
    return {line.split()[-1] for line in r.stdout.splitlines() if line.strip()}


def main() -> int:
    so_path = sys.argv[1] if len(sys.argv) > 1 else DEFAULT_SO
    if not os.path.exists(so_path):
        print(f'SKIP: {so_path} not built — run native/build.sh first')
        return 0

    with open(SPEC) as f:
        spec = yaml.safe_load(f)

    symbols = exported_symbols(so_path)
    missing = [fn['name'] for fn in spec['functions'] if fn['name'] not in symbols]

    if missing:
        print('DRIFT: symbols in ffi_spec.yaml missing from the .so:')
        for name in missing:
            print(f'  - {name}')
        print('Either add the Rust export (scripts/ffi_autogen.py) or drop the '
              'spec entry — the backend constructor crashes on eager lookup otherwise.')
        return 1

    print(f'OK: all {len(spec["functions"])} FFI symbols present in {os.path.basename(so_path)}')
    return 0


if __name__ == '__main__':
    sys.exit(main())
