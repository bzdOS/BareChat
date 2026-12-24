# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Tests for check_glibc_floor.py. objdump is replaced by a stub (BARECHAT_OBJDUMP) that
prints fixture objdump text; the bundle files are placeholders naming their fixture."""
import os
import subprocess
import sys

import pytest

HERE = os.path.dirname(os.path.abspath(__file__))
FIX = os.path.join(HERE, "testdata", "glibc_floor")
CHECK = os.path.join(HERE, "check_glibc_floor.py")


def make_bundle(tmp_path, libs, exe="exe_ok.txt"):
    b = tmp_path / "bundle"
    (b / "lib").mkdir(parents=True)
    e = b / "barechat"
    e.write_text(exe)
    e.chmod(0o755)
    for name, fixture in libs.items():
        (b / "lib" / name).write_text(fixture)
    return b


def run(bundle, *args):
    env = dict(os.environ)
    env["BARECHAT_OBJDUMP"] = "%s %s" % (sys.executable, os.path.join(FIX, "objdump_stub.py"))
    env["GLIBC_FLOOR_FIXTURES"] = FIX
    env["PYTHONDONTWRITEBYTECODE"] = "1"
    return subprocess.run([sys.executable, CHECK, str(bundle), *args], capture_output=True, text=True, env=env)


def test_under_limit_exits_0(tmp_path):
    b = make_bundle(tmp_path, {"liba.so": "lib_ok.txt", "libb.so.1": "lib_ok.txt"})
    r = run(b)
    assert r.returncode == 0, r.stdout + r.stderr
    assert "liba.so: GLIBC=2.14 GLIBCXX=3.4.29 CXXABI=1.3.13" in r.stdout
    assert "barechat: GLIBC=2.34 GLIBCXX=- CXXABI=-" in r.stdout  # defined GLIBC_2.99 export is not a requirement


def test_glibc_over_in_one_so_exits_1_naming_it(tmp_path):
    b = make_bundle(tmp_path, {"liba.so": "lib_ok.txt", "libbad.so": "lib_glibc_over.txt"})
    r = run(b)
    assert r.returncode == 1
    assert "FAIL lib/libbad.so needs GLIBC_2.38" in r.stdout
    assert "liba.so needs" not in r.stdout


def test_glibcxx_over_exits_1(tmp_path):
    r = run(make_bundle(tmp_path, {"libx.so": "lib_glibcxx_over.txt"}))
    assert r.returncode == 1
    assert "lib/libx.so needs GLIBCXX_3.4.32" in r.stdout


def test_cxxabi_over_exits_1(tmp_path):
    r = run(make_bundle(tmp_path, {"libx.so": "lib_cxxabi_over.txt"}))
    assert r.returncode == 1
    assert "lib/libx.so needs CXXABI_1.3.14" in r.stdout


def test_numeric_not_string_compare(tmp_path):
    # As strings "2.4" > "2.34" and "3.4.9" > "3.4.29": a string compare would fail this bundle.
    r = run(make_bundle(tmp_path, {"libn.so": "lib_numeric.txt"}))
    assert r.returncode == 0, r.stdout
    assert "libn.so: GLIBC=2.17 GLIBCXX=3.4.19 CXXABI=-" in r.stdout


def test_numeric_limit_is_numeric_too(tmp_path):
    # limit 2.4: 2.14 is above it numerically (a string compare says 2.14 < 2.4).
    r = run(make_bundle(tmp_path, {"liba.so": "lib_ok.txt"}), "--glibc", "2.4")
    assert r.returncode == 1
    assert "GLIBC_2.34" in r.stdout


def test_limits_are_options(tmp_path):
    b = make_bundle(tmp_path, {"libbad.so": "lib_glibc_over.txt"})
    assert run(b, "--glibc", "2.38").returncode == 0


def test_sqlite_from_the_system_exits_1_naming_it(tmp_path):
    r = run(make_bundle(tmp_path, {"liba.so": "lib_ok.txt", "libcore.so": "lib_system_sqlite.txt"}))
    assert r.returncode == 1
    assert "FAIL lib/libcore.so takes SQLite from the system (sqlite3_set_clientdata)" in r.stdout
    assert "liba.so takes" not in r.stdout


def test_missing_bundle_is_usage_error(tmp_path):
    assert run(tmp_path / "nope").returncode == 2
