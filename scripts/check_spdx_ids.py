#!/usr/bin/env python3

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_CHECK_SPDX_IDS
# purpose: Reject any license-identifier tag in a tracked file whose id is not
#   a file in the LICENSES directory (case-sensitive, so a wrong-case suffix
#   or a made-up version is caught).
# intent: A fast stand-in for the license linter, which is not always installed.
# context: usage is check_spdx_ids.py [repo-root]; exit 1 lists file:line:id.
# END_CHECK_SPDX_IDS

import os
import re
import subprocess
import sys

TAG = "SPDX-License" + "-Identifier:"
KEYWORDS = {"AND", "OR", "WITH"}


# START_FIND_BAD_IDS
# purpose: Collect every unknown license id in tracked files.
# input: root: str — repository root.
# output: list[tuple[str, int, str]] — file, line number, offending id.
# sideEffects: reads files; runs git ls-files.
# END_FIND_BAD_IDS
def find_bad_ids(root):
    allowed = {f[:-4] for f in os.listdir(os.path.join(root, "LICENSES")) if f.endswith(".txt")}
    names = subprocess.run(["git", "-C", root, "ls-files", "-z"], capture_output=True,
                           check=True).stdout.decode().split("\0")
    bad = []
    for name in filter(None, names):
        path = os.path.join(root, name)
        if not os.path.isfile(path) or os.path.islink(path):
            continue
        try:
            with open(path, encoding="utf-8") as fh:
                lines = fh.readlines()
        except (UnicodeDecodeError, OSError):
            continue
        for n, line in enumerate(lines, 1):
            if TAG not in line:
                continue
            expr = line.split(TAG, 1)[1]
            # A tag inside a string literal ends in an escape such as \n and a
            # quote; without this the tokenizer reads the n of \n as an id.
            expr = re.sub(r"\\[nrt]", " ", expr)
            for tok in re.findall(r"[A-Za-z0-9][A-Za-z0-9.+-]*", expr):
                if tok in KEYWORDS:
                    continue
                if tok.rstrip("+") not in allowed:
                    bad.append((name, n, tok))
            # one tag per line; trailing comment text is not scanned past the expression
    return bad


def main():
    root = sys.argv[1] if len(sys.argv) > 1 else "."
    bad = find_bad_ids(root)
    for name, n, tok in bad:
        print(f"{name}:{n}: unknown license id {tok!r}")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
