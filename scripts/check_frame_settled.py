#!/usr/bin/env python3

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Check that a frame's screen had settled before it was taken.

A screenshot is a claim about a screen in a state. Taken while the screen is
still moving, it is a claim about a moment nobody can return to: the frame
records a spinner that has gone, a sheet that has closed, a list mid-scroll.

Two dumps of the same screen, taken an interval apart, decide it. Identical
means the screen held still across the interval and the frame between them
describes a state that exists; different means something was in motion and
the frame may show any part of the transition.

Measured on 2026-10-02 while judging a grey band across the bottom of an audit
frame: the band was in every capture, and the question was whether it was a
defect or something still loading. Two dumps five seconds apart came back
byte-identical, and the band turned out to be the device's own navigation bar
present on the launcher too -- a fact the interval settled, not the pixels.

Which is also why this compares dumps and not frames. The same pair of
captures had two PNGs that were NOT identical: 417 pixels out of 1,024,000,
all of them inside x=51..96, y=11..30 -- the status bar clock, which had ticked
across a minute boundary. A frame-fingerprint rule would call a screen that
provably stood still unsettled every time the shot landed on a minute.

Usage:
  scripts/check_frame_settled.py second.xml first.xml
  scripts/check_frame_settled.py second.xml first.xml --dump-label 2

Exit codes:
  0  the two dumps are identical -- the screen held still
  1  the dumps differ -- the screen was still moving when the frame was taken
  2  the pair is unusable (a dump is missing or unreadable)
"""

from __future__ import annotations

import argparse
import hashlib
import sys
from pathlib import Path


def _digest(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("later", type=Path, help="dump taken second")
    ap.add_argument("earlier", type=Path, help="dump taken first")
    ap.add_argument(
        "--dump-label",
        default="uiautomator",
        help="what the files are, for the message",
    )
    args = ap.parse_args(argv)

    for path in (args.earlier, args.later):
        if not path.is_file():
            print(
                f"FAIL {path}: no such dump -- the settle check needs both "
                f"dumps, take the second one at least three seconds after the "
                f"first"
            )
            return 2

    first = _digest(args.earlier)
    second = _digest(args.later)

    if first == second:
        print(
            f"ok   settled: {args.dump_label} dumps identical "
            f"({first[:16]}); the screen held still between "
            f"{args.earlier.name} and {args.later.name}"
        )
        return 0

    print(
        f"FAIL not settled: {args.dump_label} dumps differ "
        f"({args.earlier.name} {first[:16]}, {args.later.name} {second[:16]}) "
        f"-- something was still moving when the frame between them was taken; "
        f"wait for the screen to hold still and shoot again"
    )
    return 1


if __name__ == "__main__":
    sys.exit(main())
