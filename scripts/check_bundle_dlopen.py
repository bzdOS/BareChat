#!/usr/bin/env python3

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Fail when the Linux bundle names a shared library nothing accounts for.

Usage: python3 scripts/check_bundle_dlopen.py <bundle_dir> [--schema FILE]

A library the bundle loads with dlopen() is in no ELF NEEDED entry, so neither
dpkg-shlibdeps nor rpm autoreq nor a package manager sees it (libEGL.so.1 is
loaded by the Flutter engine; Debian 13 installed fine and aborted at start-up).
This scans every ELF file under <bundle_dir> for string literals shaped like
`lib<name>.so[.N...]`, drops the ones that are NEEDED by some ELF in the bundle
or are shipped in the bundle (a file or SONAME), and exits 1, listing the rest,
for every one that no `dlopen:` row of linux/packaging/packages.yaml covers
(`soname` is an fnmatch pattern; need required|optional|ignore). Exit 0 otherwise.

NEEDED entries are read with pyelftools when importable, else `readelf -d`.
"""
import argparse
import fnmatch
import os
import re
import subprocess
import sys

import yaml

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SCHEMA = os.path.join(ROOT, 'linux/packaging/packages.yaml')
SONAME_RE = re.compile(rb'(?<![A-Za-z0-9_+.-])(lib[A-Za-z0-9_+.-]+\.so(?:\.[0-9]+)*)(?![A-Za-z0-9_+-])')


def is_elf(path):
    try:
        with open(path, 'rb') as f:
            return f.read(4) == b'\x7fELF'
    except OSError:
        return False


def dynamic_tags(path):
    """(needed list, soname or None) of one ELF file."""
    try:
        from elftools.elf.elffile import ELFFile
        from elftools.elf.dynamic import DynamicSection
    except ImportError:
        ELFFile = None
    if ELFFile is not None:
        needed, soname = [], None
        with open(path, 'rb') as f:
            for sec in ELFFile(f).iter_sections():
                if isinstance(sec, DynamicSection):
                    for t in sec.iter_tags():
                        if t.entry.d_tag == 'DT_NEEDED':
                            needed.append(t.needed)
                        elif t.entry.d_tag == 'DT_SONAME':
                            soname = t.soname
        return needed, soname
    out = subprocess.run(['readelf', '-d', path], capture_output=True, text=True).stdout
    needed = re.findall(r'\(NEEDED\)\s+Shared library: \[([^\]]+)\]', out)
    m = re.search(r'\(SONAME\)\s+Library soname: \[([^\]]+)\]', out)
    return needed, (m.group(1) if m else None)


def literals(path):
    with open(path, 'rb') as f:
        data = f.read()
    return {m.group(1).decode() for m in SONAME_RE.finditer(data)}


def scan(bundle, tags=dynamic_tags):
    """Sorted sonames the bundle names that are neither NEEDED nor shipped.
    `tags` (path -> (needed, soname)) is injectable for tests."""
    elfs, files = [], set()
    for d, _, names in os.walk(bundle):
        for n in names:
            files.add(n)
            p = os.path.join(d, n)
            if os.path.isfile(p) and is_elf(p):
                elfs.append(p)
    needed, shipped = set(), set(files)
    found = set()
    for p in elfs:
        n, so = tags(p)
        needed.update(n)
        if so:
            shipped.add(so)
        found |= literals(p)
    return sorted(found - needed - shipped)


def uncovered(names, rows):
    pats = [r['soname'] for r in rows]
    return [n for n in names if not any(fnmatch.fnmatchcase(n, p) for p in pats)]


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument('bundle')
    ap.add_argument('--schema', default=SCHEMA)
    a = ap.parse_args(argv)
    if not os.path.isdir(a.bundle):
        print('error: %s is not a directory' % a.bundle, file=sys.stderr)
        return 64
    with open(a.schema, encoding='utf-8') as f:
        rows = yaml.safe_load(f)['dlopen']
    bad = uncovered(scan(a.bundle), rows)
    if bad:
        print('check_bundle_dlopen: %d soname(s) in the bundle are not NEEDED, not bundled '
              'and have no dlopen: row in %s:' % (len(bad), a.schema))
        for n in bad:
            print('  ' + n)
        print('Add each to linux/packaging/packages.yaml dlopen: (required|optional|ignore) '
              'then build again: the recipes are generated at build time.')
        return 1
    print('check_bundle_dlopen: ok')
    return 0


if __name__ == '__main__':
    sys.exit(main())
