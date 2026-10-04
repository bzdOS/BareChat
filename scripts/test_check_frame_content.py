#!/usr/bin/env python3
"""Fixture tests for check_frame_content.py.

The gate exists to reject a capture run that photographs blank windows, and the
2026-10-02 frame inventory found 22 flat, identical screencaps that it let
through — every one of them a "screen" with nothing on it. A gate like that is
only trustworthy if the flat case is pinned by a test, because nothing about
the flat frame looks wrong to the eye of a reviewer running the gate by hand:
`rc=0` is the whole failure mode.

These frames are generated here, in pure Python, zlib plus struct — no Pillow,
no fixture binaries committed — so the test says exactly what it feeds in and
stays readable as the one place the thresholds are explained. They are written
to a temp directory and cleaned up; nothing is left in the repo.

Run: python3 scripts/test_check_frame_content.py
"""

from __future__ import annotations

import struct
import sys
import tempfile
import unittest
import zlib
from pathlib import Path

sys.path.insert(0, __file__.rsplit("/", 1)[0])
import check_frame_content as gate  # noqa: E402

W, H = 720, 1280


def write_png(path: Path, pixel) -> None:
    """A truecolour PNG whose pixel (x, y) is whatever `pixel` returns."""
    raw = bytearray()
    for y in range(H):
        raw.append(0)  # PNG filter type 0 for this scanline
        for x in range(W):
            raw.extend(pixel(x, y))
    def chunk(tag: bytes, payload: bytes) -> bytes:
        body = tag + payload
        return (
            struct.pack(">I", len(payload))
            + body
            + struct.pack(">I", zlib.crc32(body) & 0xFFFFFFFF)
        )
    header = struct.pack(">IIBBBBB", W, H, 8, 2, 0, 0, 0)
    path.write_bytes(
        b"\x89PNG\r\n\x1a\n"
        + chunk(b"IHDR", header)
        + chunk(b"IDAT", zlib.compress(bytes(raw), 9))
        + chunk(b"IEND", b"")
    )


def flat_grey(x, y):
    """One colour for the whole frame: bright, and empty."""
    return (128, 130, 132)


def almost_flat(x, y):
    """The shape that actually slips through a naive size check: a single
    surface plus a one-level dither. Real screens compress to a few kilobytes
    exactly like this."""
    n = 1 if (x * 7 + y * 13) % 3 else 0
    return (128 + n, 130 + n, 132 + n)


def with_content(x, y):
    """A screen-shaped frame: light background, dark text-like rows spread
    across the frame, and a little per-pixel variation so antialiased edges
    exist (which is where a real frame gets its colour count)."""
    background = 236 - (x + y) % 3
    in_row = 40 <= (y % 64) <= 52
    in_glyph = in_row and ((x + (y // 8)) % 97) < 58
    if in_glyph:
        return (24 + (x + y) % 7, 26 + (x + y) % 5, 30 + (x + y) % 9)
    return (background, background - 1, background - 2)


class FlatFramesAreRejected(unittest.TestCase):
    def _reject_reason(self, pixel) -> str | None:
        with tempfile.TemporaryDirectory() as tmp:
            frame = Path(tmp) / "frame.png"
            write_png(frame, pixel)
            reason = gate.measure(frame).why_rejected()
            self.assertEqual(gate.main([str(frame)]), 1, "flat frame passed the gate")
            return reason

    def test_one_colour_frame_is_rejected(self):
        reason = self._reject_reason(flat_grey)
        self.assertIsNotNone(reason)
        self.assertIn("ink", reason)

    def test_dithered_flat_frame_is_rejected(self):
        reason = self._reject_reason(almost_flat)
        self.assertIsNotNone(reason)
        self.assertIn("colors", reason)

    def test_black_surface_is_rejected(self):
        with tempfile.TemporaryDirectory() as tmp:
            frame = Path(tmp) / "frame.png"
            write_png(frame, lambda x, y: (0, 0, 0))
            self.assertEqual(gate.main([str(frame)]), 1)
            self.assertIn("luma", gate.measure(frame).why_rejected() or "")


class ContentFramesStillPass(unittest.TestCase):
    def test_a_frame_with_content_is_accepted(self):
        with tempfile.TemporaryDirectory() as tmp:
            frame = Path(tmp) / "frame.png"
            write_png(frame, with_content)
            measurement = gate.measure(frame)
            self.assertIsNone(
                measurement.why_rejected(),
                f"a frame with content was rejected: {measurement.why_rejected()}",
            )
            self.assertEqual(gate.main([str(frame)]), 0)


if __name__ == "__main__":
    unittest.main()
