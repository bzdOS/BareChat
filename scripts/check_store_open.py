#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
"""A core client is made in two places only: the app's own backend and
openStoredAccount. Both take the store key from secure storage; a third one
would open an encrypted store without it and restore nothing, silently."""
import pathlib
import re
import sys

ALLOWED = {
    "lib/barechat/barechat_backend.dart",
    "lib/barechat/app/open_store.dart",
}
MADE = re.compile(r"\bRustSdkBackend(\.new\b|\()")
OWN = "lib/barechat/backend/rust_sdk_backend.dart"


def check(root: pathlib.Path) -> list[str]:
    found = []
    for path in sorted((root / "lib").rglob("*.dart")):
        name = path.relative_to(root).as_posix()
        if name in ALLOWED or name == OWN:
            continue
        for n, line in enumerate(path.read_text().splitlines(), 1):
            if not line.lstrip().startswith("//") and MADE.search(line):
                found.append(f"{name}:{n}: {line.strip()}")
    return found


if __name__ == "__main__":
    root = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else ".")
    bad = check(root)
    for b in bad:
        print(f"a store opened past openStoredAccount: {b}")
    sys.exit(1 if bad else 0)
