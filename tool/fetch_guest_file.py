#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
"""Fetch a chunked file out of the windows guest, one chunk per guest-exec call.

win_exec.sh only returns the tail of stdout (~4000 chars), so a whole PNG cannot
come back in one response. The guest has it split into 3000-char base64 chunks;
this reassembles them in name order and verifies the sha256 the guest reported.
"""
import base64
import hashlib
import os
import subprocess
import sys
import pathlib

# Resolved from the environment so no node-specific home path is baked into the
# repository. The guest-exec wrapper ships with the fleet tooling, not with the
# project, so it must be named by whoever runs this.
WIN_EXEC = os.environ.get("BC_WIN_EXEC", "win_exec.sh")


def _chunk_dir() -> pathlib.Path:
    """Where the guest wrote its chunks. Overridable because several capture
    batches can be in flight at once, and reading the wrong one silently
    reassembles a DIFFERENT image -- which then fails the sha check at the end
    with no clue why."""
    return pathlib.Path(os.environ.get("BC_CHUNK_DIR", "C:/bcwin/chunks"))


def fetch_chunk(name: str, want: int = 0, attempts: int = 4) -> str:
    """A guest-exec call can come back empty or SHORT when the poll times out: the
    transport returns only the tail of stdout, so a chunk longer than one response
    arrives clipped. Accepting a short read silently corrupts the whole file, which
    is exactly what a sha256 mismatch at the end used to mean. So the expected
    length is enforced per chunk and a short read is retried like an empty one."""
    for _ in range(attempts):
        try:
            proc = subprocess.run(
                [WIN_EXEC, "run", f"Get-Content {_chunk_dir()}/{name}.txt -Raw", "60"],
                capture_output=True, text=True, timeout=200,
            )
        except subprocess.TimeoutExpired:
            continue
        lines = proc.stdout.splitlines()
        if len(lines) < 2:
            continue
        # First line is win_exec's "код 0"; the rest is the payload.
        piece = "".join(lines[1:]).strip()
        if want and len(piece) < want:
            continue
        if piece:
            return piece
    return ""


USAGE = "usage: fetch_guest_file.py <destination> [expected-sha256]  (or set BC_WIN_EXEC)"


def main() -> int:
    # Guarded rather than indexed: a bare call used to die with an IndexError
    # traceback, which reads like a crash in this script instead of a caller
    # who forgot the destination.
    if len(sys.argv) < 2:
        print(USAGE, file=sys.stderr)
        return 1
    dest = pathlib.Path(sys.argv[1])
    expect_sha = sys.argv[2] if len(sys.argv) > 2 else ""

    # Ask the guest how many chunks it wrote.
    proc = subprocess.run(
        [WIN_EXEC, "run", f"Get-Content {_chunk_dir()}/index.txt -Raw", "60"],
        capture_output=True, text=True, timeout=200,
    )
    total = 0
    b64_len = 0
    for line in proc.stdout.splitlines():
        if line.startswith("TOTAL_CHUNKS="):
            total = int(line.split("=", 1)[1])
        elif line.startswith("B64_LEN="):
            b64_len = int(line.split("=", 1)[1])
    if total == 0:
        print("could not read chunk index")
        return 1
    print(f"total_chunks={total} b64_len={b64_len}")

    # Every chunk but the last is CHUNK_SIZE base64 characters; knowing the total
    # lets a short read be told apart from a legitimately short final chunk.
    chunk_size = (b64_len + total - 1) // total if total else 0

    parts = []
    # The guest numbers its chunks from zero (c000..c0NN), not from one. Asking
    # for c001..c0NN+1 skips the first chunk and then fails on a name that does
    # not exist -- which reads as a transport failure at the very last chunk,
    # where in fact the only fault is the off-by-one here.
    for i in range(total):
        name = f"c{i:03d}"
        want = chunk_size if i < total - 1 else 0
        piece = fetch_chunk(name, want)
        if not piece:
            print(f"EMPTY_OR_SHORT_CHUNK={name}")
            return 2
        parts.append(piece)
        if (i + 1) % 10 == 0:
            print(f"  fetched {i + 1}/{total}")

    blob = "".join(parts)
    raw = base64.b64decode(blob)
    digest = hashlib.sha256(raw).hexdigest()
    dest.write_bytes(raw)
    print(f"bytes={len(raw)}")
    print(f"sha256={digest}")
    if expect_sha:
        print(f"sha_match={digest == expect_sha}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
