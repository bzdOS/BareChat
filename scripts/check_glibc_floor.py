#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Check that a Linux bundle does not need a newer glibc / libstdc++ than the oldest target.

Usage: check_glibc_floor.py <bundle-dir> [--glibc 2.34] [--glibcxx 3.4.29] [--cxxabi 1.3.13]

Runs `objdump -T` on the executable(s) in the bundle root and on every lib/*.so*,
takes the versioned symbol references (GLIBC_x.y, GLIBCXX_x.y.z, CXXABI_x.y.z),
prints the maximum of each per file and exits 1 when any maximum is above its
limit (naming file and version), 0 otherwise, 2 on usage/tool errors.
A file that takes SQLite from the system fails too: the oldest targets ship a
SQLite without calls the core makes, so the core carries its own.
Versions are compared as integer tuples, never as strings.

The objdump program is taken from $BARECHAT_OBJDUMP (a command line, split like
a shell would) so tests can substitute a stub; default `objdump`.
"""
import argparse
import os
import re
import shlex
import subprocess
import sys

FAMILIES = ("GLIBC", "GLIBCXX", "CXXABI")
# Only the version tag in parentheses counts (never a symbol name);
# GLIBC_PRIVATE and the like do not match the numeric pattern and are ignored.
_TAG = re.compile(r"\((GLIBCXX|GLIBC|CXXABI)_(\d+(?:\.\d+)*)\)")


def parse_versions(objdump_text):
    """Return {family: max version tuple} for the undefined (referenced) symbols."""
    best = {}
    for line in objdump_text.splitlines():
        # `objdump -T` lines: "<addr> g    DF *UND*  <addr> (GLIBC_2.34) memcpy".
        # Defined symbols (.text etc.) are the library's own exports, not requirements.
        if "*UND*" not in line:
            continue
        for fam, ver in _TAG.findall(line):
            tup = tuple(int(p) for p in ver.split("."))
            if fam not in best or tup > best[fam]:
                best[fam] = tup
    return best


def system_sqlite(objdump_text):
    """The first SQLite call the file expects from outside, or None."""
    for line in objdump_text.splitlines():
        name = line.split()[-1] if line.strip() else ""
        if "*UND*" in line and name.startswith("sqlite3_"):
            return name
    return None


def fmt(tup):
    return ".".join(str(p) for p in tup)


def parse_limit(text):
    return tuple(int(p) for p in text.split("."))


def bundle_files(bundle):
    files = []
    for name in sorted(os.listdir(bundle)):
        p = os.path.join(bundle, name)
        if os.path.isfile(p) and not os.path.islink(p) and os.access(p, os.X_OK) and not name.endswith(".sh"):
            files.append(p)
    libdir = os.path.join(bundle, "lib")
    if os.path.isdir(libdir):
        for name in sorted(os.listdir(libdir)):
            p = os.path.join(libdir, name)
            if ".so" in name and os.path.isfile(p) and not os.path.islink(p):
                files.append(p)
    return files


def run_objdump(path):
    cmd = shlex.split(os.environ.get("BARECHAT_OBJDUMP", "objdump")) + ["-T", path]
    r = subprocess.run(cmd, capture_output=True, text=True)
    if r.returncode != 0:
        raise RuntimeError("objdump -T %s failed (%d): %s" % (path, r.returncode, r.stderr.strip()))
    return r.stdout


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("bundle")
    ap.add_argument("--glibc", default="2.34")
    ap.add_argument("--glibcxx", default="3.4.29")
    ap.add_argument("--cxxabi", default="1.3.13")
    a = ap.parse_args(argv)
    limits = {"GLIBC": parse_limit(a.glibc), "GLIBCXX": parse_limit(a.glibcxx), "CXXABI": parse_limit(a.cxxabi)}
    if not os.path.isdir(a.bundle):
        print("check_glibc_floor: not a directory: %s" % a.bundle, file=sys.stderr)
        return 2
    files = bundle_files(a.bundle)
    if not files:
        print("check_glibc_floor: no executable or lib/*.so* in %s" % a.bundle, file=sys.stderr)
        return 2
    bad = []
    for path in files:
        try:
            text = run_objdump(path)
        except (RuntimeError, OSError) as e:
            print("check_glibc_floor: %s" % e, file=sys.stderr)
            return 2
        got = parse_versions(text)
        rel = os.path.relpath(path, a.bundle)
        print("%s: %s" % (rel, " ".join("%s=%s" % (f, fmt(got[f]) if f in got else "-") for f in FAMILIES)))
        for fam in FAMILIES:
            if fam in got and got[fam] > limits[fam]:
                bad.append("%s needs %s_%s, above the limit %s" % (rel, fam, fmt(got[fam]), fmt(limits[fam])))
        call = system_sqlite(text)
        if call:
            bad.append("%s takes SQLite from the system (%s)" % (rel, call))
    for b in bad:
        print("FAIL " + b)
    if bad:
        return 1
    print("OK: %d files within GLIBC<=%s GLIBCXX<=%s CXXABI<=%s" % (
        len(files), fmt(limits["GLIBC"]), fmt(limits["GLIBCXX"]), fmt(limits["CXXABI"])))
    return 0


if __name__ == "__main__":
    sys.exit(main())
