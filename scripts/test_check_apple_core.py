#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_AI_HEADER
# Module: tests of scripts/check_apple_core.sh with stubbed tools.
# Why: the check shares one cargo dir between work trees; a broken core must not
#   pass on what another tree built there.
# Usage: python3 scripts/test_check_apple_core.py
# END_AI_HEADER
import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
TARGET = "x86_64-apple-darwin"

# Fails when a member's fingerprint of an earlier build is still there: cargo
# would take that member as built.
STUB_CARGO = r"""#!/bin/sh
while [ $# -gt 0 ]; do case "$1" in --profile) P="$2";; --target) T="$2";; esac; shift; done
d="$CARGO_TARGET_DIR/$T/$P"
mkdir -p "$d/.fingerprint"
: > "$d/libbarechat_core.a"
if [ -d "$d/.fingerprint/barechat_core-0123456789abcdef" ]; then echo stale >> "$STUB_LOG"; else echo built >> "$STUB_LOG"; fi
mkdir -p "$d/.fingerprint/barechat_core-0123456789abcdef" "$d/.fingerprint/serde-0123456789abcdef"
"""


class CheckAppleCore(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.tmp = Path(tmp.name)
        self.bin = self.tmp / "bin"
        headers = self.tmp / "zig" / "libc" / "include" / "any-macos-any"
        headers.mkdir(parents=True)
        self.stub("cargo", STUB_CARGO)
        self.stub("rustup", f"#!/bin/sh\necho {TARGET}\n")
        self.stub("zig", f"#!/bin/sh\necho ' \"lib_dir\": \"{self.tmp}/zig\",'\n")
        self.stub("clang", "#!/bin/sh\n")
        self.stub("llvm-ar", "#!/bin/sh\n[ \"$1\" = t ] && echo barechat_core.o || : > barechat_core.o\n")
        self.stub("llvm-otool", "#!/bin/sh\nfor l in -lz -liconv; do echo LC_LINKER_OPTION; echo \"  string #1 $l\"; done\n")
        self.target = self.tmp / "target"
        self.log = self.tmp / "cargo.log"

    def stub(self, name, body):
        self.bin.mkdir(exist_ok=True)
        (self.bin / name).write_text(body)
        (self.bin / name).chmod(0o755)

    def tree(self, name):
        root = self.tmp / name
        (root / "scripts").mkdir(parents=True)
        (root / "native/barechat_core").mkdir(parents=True)
        for rel in ("scripts/check_apple_core.sh", "scripts/core_shared_tree.sh"):
            shutil.copy(REPO / rel, root / rel)
        (root / "native/barechat_core/Cargo.toml").write_text('[package]\nname = "barechat_core"\n')
        return root

    def check(self, root):
        env = {k: v for k, v in os.environ.items() if not k.startswith("BARECHAT_")}
        env.update(PATH=f"{self.bin}:{env['PATH']}", APPLE_CHECK_LLVM=str(self.bin),
                   CARGO_TARGET_DIR=str(self.target), STUB_LOG=str(self.log))
        r = subprocess.run(["bash", str(root / "scripts/check_apple_core.sh"), TARGET],
                           env=env, capture_output=True, text=True, timeout=60)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)

    # purpose: Another tree rebuilds the workspace members, the same tree and registry units do not.
    def test_another_tree_is_not_passed_on_the_previous_build(self):
        one, two = self.tree("one"), self.tree("two")
        for root in (one, one, two, one):
            self.check(root)
        self.assertEqual(self.log.read_text().split(), ["built", "stale", "built", "built"])
        self.assertTrue((self.target / TARGET / "check-fast/.fingerprint/serde-0123456789abcdef").is_dir())


if __name__ == "__main__":
    unittest.main()
