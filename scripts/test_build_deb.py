#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Tests for the Depends: computation of scripts/build-deb.sh.

They run the REAL script on a tiny fake bundle built in a temporary directory:
a stub executable that needs no system library, a plugin .so that NEEDs
libsecret, a bundled helper .so that the plugin also NEEDs (it ships in the
package, so it must not become a requirement), and a libdartjni.so stub that
NEEDs zlib (stands in for the real one's libjvm: it must not add a requirement).

The script under test can be overridden with BUILD_DEB_SCRIPT (used to prove the
test fails on the old, executable-only version). Skipped when gcc, dpkg-deb,
dpkg-shlibdeps or libsecret are missing.

Run: python3 scripts/test_build_deb.py
"""

from __future__ import annotations

import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
SCRIPT = Path(os.environ.get("BUILD_DEB_SCRIPT", REPO / "scripts" / "build-deb.sh"))


def find_lib(soname: str):
    out = subprocess.run(["ldconfig", "-p"], capture_output=True, text=True).stdout
    for line in out.splitlines():
        if line.strip().startswith(soname + " ") and ("x86-64" in line or "aarch64" in line):
            return line.split("=>")[-1].strip()
    return None


NEEDED_TOOLS = all(shutil.which(t) for t in ("gcc", "dpkg-deb", "dpkg-shlibdeps"))
SECRET = find_lib("libsecret-1.so.0") if NEEDED_TOOLS else None
ZLIB = find_lib("libz.so.1") if NEEDED_TOOLS else None


def gcc(*args):
    subprocess.run(["gcc", *args], check=True, capture_output=True, text=True)


@unittest.skipUnless(SECRET and ZLIB, "needs gcc, dpkg tools, libsecret and zlib")
class BuildDebDepends(unittest.TestCase):
    def build(self) -> str:
        tmp = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, tmp, ignore_errors=True)
        src = tmp / "stub.c"
        src.write_text("int stub(void){return 0;}\n")
        main_c = tmp / "main.c"
        main_c.write_text("int main(void){return 0;}\n")
        bundle = tmp / "bundle"
        (bundle / "lib").mkdir(parents=True)
        gcc(str(main_c), "-o", str(bundle / "barechat"))
        gcc("-shared", "-fPIC", str(src), "-o", str(bundle / "lib" / "libbundled_helper.so"))
        gcc("-shared", "-fPIC", str(src), "-o", str(bundle / "lib" / "libplugin_linux_plugin.so"),
            "-Wl,--no-as-needed", SECRET, str(bundle / "lib" / "libbundled_helper.so"),
            "-Wl,-rpath,$ORIGIN")
        gcc("-shared", "-fPIC", str(src), "-o", str(bundle / "lib" / "libdartjni.so"),
            "-Wl,--no-as-needed", ZLIB)
        arch = "arm64" if os.uname().machine == "aarch64" else "amd64"
        out = tmp / "out" / "barechat.deb"
        r = subprocess.run(["bash", str(SCRIPT), str(bundle), arch, "0.0.1", str(out)],
                           capture_output=True, text=True, timeout=120)
        self.assertEqual(r.returncode, 0, r.stderr)
        return subprocess.run(["dpkg-deb", "-f", str(out), "Depends"],
                              capture_output=True, text=True, check=True).stdout

    def test_plugin_dependency_is_in_depends(self):
        deps = self.build()
        self.assertIn("libsecret-1-0", deps)

    def test_bundled_and_dartjni_libraries_add_no_requirement(self):
        deps = self.build()
        self.assertNotIn("bundled_helper", deps)
        self.assertNotIn("zlib1g", deps, "libdartjni.so must be left out of the scan")
        self.assertNotIn("jvm", deps)


if __name__ == "__main__":
    unittest.main()
