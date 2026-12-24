#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_AI_HEADER
# purpose: Refuse a session_backend.g.dart that no longer matches the facade: a changed signature would
#   otherwise surface only in the analyzer, after a merge.
# input: the tree; dart on PATH or under FLUTTER_ROOT.
# output: rc 0 when the generator would write the same file; rc 1 otherwise, also when there is no dart.
# END_AI_HEADER
"""Run the generator of the screen handle in --check mode."""
import os
import pathlib
import shutil
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parents[1]


def main():
    flutter = os.environ.get("FLUTTER_ROOT")
    dart = shutil.which("dart") or (flutter and shutil.which("dart", path=os.path.join(flutter, "bin")))
    if not dart:
        print("check_session_backend: no dart to run the generator with")
        return 1
    return subprocess.run([dart, "run", "scripts/gen_session_backend.dart", "--check"], cwd=ROOT).returncode


if __name__ == "__main__":
    sys.exit(main())
