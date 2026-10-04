#!/usr/bin/env python3

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Run the frame-content gate over a pulled frame directory.

Why this exists
---------------
The Windows frame run happens inside the guest, which has no Python
(measured: `python`, `python3` and `py` are all absent), so the gate cannot
run where the frames are produced. The frames are pulled to the host
afterwards, and that is where this runs.

`integration_test/ux_frames_test.dart` already refuses to finish green when a
required frame was not captured. This is the other half: it refuses to let a
captured-but-empty frame be filed as evidence. The two failures are different
-- a missing frame and a blank one -- and neither substitutes for the other.

Typical use
-----------
::

    python3 scripts/verify_frame_dir.py --from-guest 'C:\\bcwin\\frames' ./frames
"""

from __future__ import annotations

import argparse
import base64
import os
import shutil
import subprocess
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
GATE = HERE / "check_frame_content.py"

# Bytes pulled per guest call. The wrapper prints only the tail of the
# captured output, so a chunk has to fit inside that budget after its own
# base64 expansion, with room left for the wrapper's own lines. 3000 bytes
# encode to exactly 4000 characters and were measured clipped at 3999; 2000
# encode to 2668, which leaves headroom.
CHUNK_BYTES = 2000

# A cap so a wrong path cannot spin forever pulling from the guest.
MAX_FRAME_BYTES = 64 * 1024 * 1024


def _is_wrapper_noise(line: str) -> bool:
    """True for the wrapper's own status lines rather than guest output.

    The wrapper prints the guest command's exit status before the output, in
    the wrapper's own language, so matching it by a hardcoded word would tie
    this script to one locale. Base64 output is a single unbroken token, so
    anything containing whitespace is not a chunk.
    """
    return " " in line.strip() or "\t" in line


def pull(guest_dir: str, dest: Path) -> int:
    """Pull frames out of the guest and drop them into `dest`.

    The guest copy is the only copy, so this runs before the gate: a rejected
    frame has to still be there to be looked at.

    One file per guest call. The wrapper used to run the guest command prints
    the tail of the captured output, so a single call that base64-encodes four
    full-resolution frames is truncated -- and the truncation is silent, since
    the wrapped command itself succeeded. A truncated base64 line decodes to
    nothing, so the run would look like an empty directory rather than like an
    error. One frame at a time is the only shape that cannot be clipped: a
    single 4K PNG is a few hundred KB, and the caller still checks the PNG
    signature rather than trusting the length.
    """
    dest.mkdir(parents=True, exist_ok=True)
    runner = os.environ.get("BARECHAT_WIN_EXEC", "win_exec.sh")
    if shutil.which(runner) is None:
        print(
            f"guest command not found: {runner!r}\n"
            "set BARECHAT_WIN_EXEC to the wrapper that runs a PowerShell "
            "command in the guest, or put it on PATH",
            file=sys.stderr,
        )
        return 1

    def guest(args: str, seconds: int = 600) -> str:
        try:
            proc = subprocess.run(
                [runner, "run", args, str(seconds)],
                capture_output=True,
                text=True,
                timeout=seconds + 60,
            )
        except (OSError, subprocess.TimeoutExpired) as err:
            print(f"guest call failed: {err}", file=sys.stderr)
            return ""
        return proc.stdout

    listing = guest(
        "$src = '" + guest_dir.replace("'", "''") + "'; "
        "if (-not (Test-Path $src)) { Write-Output 'NO_GUEST_DIR'; exit 2 }; "
        "(Get-ChildItem $src -Filter *.png | Measure-Object).Count"
    )
    if "NO_GUEST_DIR" in listing:
        print(f"guest directory not found: {guest_dir}", file=sys.stderr)
        return 1

    names = guest(
        "$src = '" + guest_dir.replace("'", "''") + "'; "
        "Get-ChildItem $src -Filter *.png | ForEach-Object { $_.Name }"
    )
    frame_names = [
        line.strip()
        for line in names.splitlines()
        if line.strip().lower().endswith(".png")
    ]
    if not frame_names:
        print(f"no PNG frames in guest directory: {guest_dir}", file=sys.stderr)
        return 1

    written = 0
    for name in frame_names:
        # Read the file in slices. The wrapper prints the tail of the captured
        # output, so one call carrying a whole frame is clipped at ~4000
        # characters; the guest command still succeeds, so the clipping is
        # silent. Reading a fixed window per call and stopping on an empty
        # reply is the shape that cannot be clipped.
        pieces: list[bytes] = []
        offset = 0
        while True:
            out = guest(
                "$src = '" + guest_dir.replace("'", "''") + "'; "
                "$f = Get-ChildItem $src -Filter '" + name.replace("'", "''") + "' | "
                "Select-Object -First 1; if (-not $f) { exit 3 }; "
                f"$s = [IO.File]::OpenRead($f.FullName); "
                f"if ({offset} -ge $s.Length) {{ $s.Close(); Write-Output '***REMOVED***'; exit 0 }}; "
                f"$s.Position = {offset}; "
                f"$n = [Math]::Min({CHUNK_BYTES}, $s.Length - {offset}); "
                "$buf = New-Object byte[] $n; $read = $s.Read($buf, 0, $n); "
                "$s.Close(); "
                "[Convert]::ToBase64String($buf[0..($read-1)])"
            )
            body = "".join(
                line.strip()
                for line in out.splitlines()
                if line.strip() and not _is_wrapper_noise(line)
            )
            if not body or "***REMOVED***" in body:
                break
            # Decode each chunk on its own and concatenate the bytes. Padding
            # makes the base64 length not a clean multiple of four's worth of
            # bytes, so deriving the next offset from the encoded length walks
            # off by a byte per chunk and the frame never reassembles.
            try:
                pieces.append(base64.b64decode(body, validate=True))
            except (ValueError, base64.binascii.Error) as err:
                print(
                    f"{name}: chunk at offset {offset} is not base64 ({err}), "
                    f"stopped",
                    file=sys.stderr,
                )
                break
            offset += len(pieces[-1])
            if offset > MAX_FRAME_BYTES:
                print(
                    f"{name}: exceeded {MAX_FRAME_BYTES} bytes, stopped",
                    file=sys.stderr,
                )
                break
        data = b"".join(pieces)
        if not data.startswith(b"\x89PNG\r\n\x1a\n"):
            print(
                f"{name}: decoded {len(data)} bytes that are not a PNG "
                f"(guest output clipped?), skipped",
                file=sys.stderr,
            )
            continue
        (dest / name).write_bytes(data)
        written += 1

    print(f"pulled {written} of {len(frame_names)} frame(s) into {dest}")
    return 0 if written else 1


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("frames", type=Path, help="directory of frames to gate")
    ap.add_argument(
        "--from-guest",
        metavar="GUEST_DIR",
        help="pull frames from this guest path first (needs the guest pull to work)",
    )
    args = ap.parse_args(argv)

    if args.from_guest:
        if pull(args.from_guest, args.frames) != 0:
            return 1

    if not args.frames.is_dir():
        print(f"not a directory: {args.frames}", file=sys.stderr)
        return 1

    frames = sorted(args.frames.glob("*.png"))
    if not frames:
        print(f"no PNG frames in {args.frames}", file=sys.stderr)
        return 1

    return subprocess.run([sys.executable, str(GATE), *map(str, frames)]).returncode


if __name__ == "__main__":
    sys.exit(main())
