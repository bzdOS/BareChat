#!/usr/bin/env python3

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Verify generated Dart backend matches the committed file.

Usage: python3 scripts/check_gen.py [--fix]
Regenerates lib/barechat/backend/rust_sdk_backend.dart from ffi_spec.yaml and
compares it to the committed version. Exits non-zero on drift so it can gate a
commit hook / CI. With --fix, rewrites the file in place.
"""
import os
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SPEC = os.path.join(ROOT, 'ffi_spec.yaml')
OUT = os.path.join(ROOT, 'lib/barechat/backend/rust_sdk_backend.dart')
GEN = os.path.join(ROOT, 'scripts/gen_ffi.py')
TMP = os.path.join(ROOT, '.dart_tool', 'gen_check.dart')


def main() -> int:
    os.makedirs(os.path.dirname(TMP), exist_ok=True)
    r = subprocess.run([sys.executable, GEN, SPEC, TMP], capture_output=True, text=True)
    if r.returncode != 0:
        print('codegen failed:', r.stderr)
        return 1
    with open(TMP) as f:
        generated = f.read()
    with open(OUT) as f:
        committed = f.read()
    if generated == committed:
        print('OK: generated backend matches committed file')
        return 0
    if '--fix' in sys.argv:
        with open(OUT, 'w') as f:
            f.write(generated)
        print('Fixed: rewrote', OUT)
        return 0
    print('DRIFT: generated backend differs from committed file.')
    print('Run: python3 scripts/gen_ffi.py ffi_spec.yaml lib/barechat/backend/rust_sdk_backend.dart')
    return 1


if __name__ == '__main__':
    sys.exit(main())
