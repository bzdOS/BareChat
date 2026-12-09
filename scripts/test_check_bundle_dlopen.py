#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Tests for scripts/check_bundle_dlopen.py on a tiny synthetic bundle.

Real ELF files are compiled with cc (a string literal in the executable, a
shared object that is bundled, a NEEDED library), so the NEEDED reader and the
string scan both run for real. Skipped without cc.

Run: python3 -m pytest scripts/test_check_bundle_dlopen.py
"""
import os
import shutil
import subprocess
import sys

import pytest
import yaml

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import check_bundle_dlopen as c  # noqa: E402

SCRIPT = os.path.join(HERE, 'check_bundle_dlopen.py')
pytestmark = pytest.mark.skipif(not shutil.which('cc'), reason='needs cc')


def cc(tmp, name, src, *args):
    (tmp / (name + '.c')).write_text(src)
    subprocess.run(['cc', str(tmp / (name + '.c')), '-o', str(tmp / name), *args],
                   check=True, capture_output=True, text=True)
    return tmp / name


def bundle(tmp_path, literals, needed_lib=False, bundled=()):
    """bundle/barechat holds `literals` as strings; with needed_lib it also NEEDs
    libneeded_x.so.1 (really linked); `bundled` are file names in bundle/lib."""
    tmp = tmp_path / 'build'
    tmp.mkdir(parents=True)
    b = tmp_path / 'bundle'
    (b / 'lib').mkdir(parents=True)
    decl = ''.join('const char *s%d = "%s";\n' % (i, l) for i, l in enumerate(literals))
    body = 'int main(void){return 0 %s;}\n' % ''.join('+ s%d[0]' % i for i in range(len(literals)))
    args, pre = [], ''
    if needed_lib:
        cc(tmp, 'libneeded_x.so.1', 'int needed_fn(void){return 1;}\n', '-shared', '-fPIC',
           '-Wl,-soname,libneeded_x.so.1')
        decl += 'extern int needed_fn(void);\n'
        body = body.replace('return 0', 'return needed_fn()')
        args = ['-L' + str(tmp), '-Wl,--no-as-needed', '-l:libneeded_x.so.1', '-Wl,-rpath,$ORIGIN/lib']
    cc(tmp, 'barechat', decl + body, *args)
    shutil.copy(tmp / 'barechat', b / 'barechat')
    for n in bundled:
        shutil.copy(tmp / 'barechat', b / 'lib' / n)  # any ELF file under that name
    return b


def schema(tmp_path, *rows):
    p = tmp_path / 'packages.yaml'
    p.write_text(yaml.safe_dump({'dlopen': [
        {'soname': r, 'need': 'required', 'why': 'x'} for r in rows]}))
    return str(p)


def run(b, schema_path):
    return subprocess.run([sys.executable, SCRIPT, str(b), '--schema', schema_path],
                          capture_output=True, text=True)


def test_covered_soname_passes(tmp_path):
    b = bundle(tmp_path, ['libgap.so.1'])
    r = run(b, schema(tmp_path, 'libgap.so.1'))
    assert r.returncode == 0, r.stdout + r.stderr


def test_uncovered_soname_fails_and_is_listed(tmp_path):
    b = bundle(tmp_path, ['libgap.so.1', 'libcovered.so.2'])
    r = run(b, schema(tmp_path, 'libcovered.so.2'))
    assert r.returncode == 1
    assert 'libgap.so.1' in r.stdout and 'libcovered.so.2' not in r.stdout


def test_glob_row_covers_a_family(tmp_path):
    b = bundle(tmp_path, ['libprov_a.so', 'libprov_b.so'])
    assert run(b, schema(tmp_path, 'libprov_*.so')).returncode == 0
    assert run(b, schema(tmp_path, 'libprov_a.so')).returncode == 1


def test_needed_soname_is_not_reported(tmp_path):
    # the literal also appears in the executable, and the executable NEEDs it
    b = bundle(tmp_path, ['libneeded_x.so.1'], needed_lib=True)
    assert c.scan(str(b)) == []
    r = run(b, schema(tmp_path))
    assert r.returncode == 0, r.stdout


def test_bundled_soname_is_not_reported(tmp_path):
    b = bundle(tmp_path, ['libshipped.so'], bundled=['libshipped.so'])
    assert c.scan(str(b)) == []
    assert run(b, schema(tmp_path)).returncode == 0
    # and the same literal with nothing shipped is reported
    b2 = bundle(tmp_path / 'other', ['libshipped.so'])
    assert c.scan(str(b2)) == ['libshipped.so']


def test_non_elf_files_are_not_scanned(tmp_path):
    b = bundle(tmp_path, [])
    (b / 'data.txt').write_text('see libtext_only.so.3\n')
    assert c.scan(str(b)) == []


def test_injected_needed_reader(tmp_path):
    b = bundle(tmp_path, ['libfake.so.4'])
    libc = 'libc.so.6'  # the executable really NEEDs it; the fake reader must say so too
    assert c.scan(str(b), tags=lambda p: (['libfake.so.4', libc], None)) == []
    assert c.scan(str(b), tags=lambda p: ([libc], 'libfake.so.4')) == []
    assert c.scan(str(b), tags=lambda p: ([libc], None)) == ['libfake.so.4']


def test_real_schema_covers_libegl_and_ignores_onnx_providers():
    rows = yaml.safe_load(open(c.SCHEMA, encoding='utf-8'))['dlopen']
    left = c.uncovered(['libEGL.so.1', 'libasound.so.2', 'libpipewire-0.3.so.0',
                        'libonnxruntime_providers_cuda.so', 'libnewgap.so.1'], rows)
    assert left == ['libnewgap.so.1']
    rows = [r for r in rows if r['soname'] != 'libEGL.so.1']
    assert c.uncovered(['libEGL.so.1'], rows) == ['libEGL.so.1']
