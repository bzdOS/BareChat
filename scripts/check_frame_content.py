#!/usr/bin/env python3

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Verify that a captured frame actually shows the app, not an empty surface.

The audit's previous gate was brightness and colour count: a frame passed
when its mean luminance was above 0.05 and it held more than 100 distinct
colours. That gate is blind to the failure it was built to catch.

Measured on 2026-10-01, on the frame the app's own window was covered by a
maximised console: `windows/adv_01_chatlist_NOTREADY.png` passed with
luma=252.87 and 130 colours. 93.4% of its pixels were pure white. The
colours it did hold came from the taskbar strip along the bottom edge, so
a frame showing nothing but a blank window and the desktop passed on the
pixels of the desktop.

A bright frame is not a frame with content. What distinguishes them is how
much of the frame is ink -- so this gate measures the share of pixels that
are not background, and requires the frame to have structure as well as
light.

The second failure this catches is a repeat: the same blank surface
photographed again passes a brightness gate just as easily as the first.
Frames of one screen are compared by fingerprint, so a run cannot quietly
submit the same empty image under several names.
"""

from __future__ import annotations

import argparse
import hashlib
import re
import struct
import sys
import zlib
from dataclasses import dataclass
from pathlib import Path

# A frame whose mean luminance is below this is a black surface, not a screen.
MIN_LUMA = 0.05

# Fraction of pixels that must differ from the frame's own background. A real
# screen is text and icons on a flat background, so it is mostly background and
# this bar stays low.
#
# Measured over the frames on hand, worst real screen first:
#   rejected  0.0516  proof_printwindow          (PrintWindow, 9 colours)
#   rejected  0.0789  adv_01_chatlist_NOTREADY   (blank window, 93% white)
#   accepted  0.0937  window-wide                (linux, sparse)
#   accepted  0.0996  window-narrow              (linux, sparse)
#   accepted  0.1306  login                      (linux)
# The two groups do not overlap, but the gap is narrow -- 0.079 to 0.094 --
# so this sits in the middle of it. A real screen sparser than the 0.0937
# measurement would be rejected; that is the trade this threshold makes, and
# it is why MIN_COLORS below still has to hold independently.
MIN_INK = 0.086

# ...and the ink must not be one stray corner. A frame with content covers
# more than this fraction of its rows and columns; the blank frame's ink sat
# in a strip along one edge.
MIN_ROW_COVERAGE = 0.10

# Distinct colours, kept from the old gate. A real screen clears this easily;
# a uniform surface does not.
MIN_COLORS = 100

# Flutter's debug banner is a red ribbon pinned to the top-right corner of the
# window, drawn by the framework's own `debugShowCheckedModeBanner` -- outside
# every application switch, so `-Pbarechat.devOverlay=false` removes the FABs
# and leaves the ribbon standing. Measured 2026-10-02 on
# `android/460-overlay-off-20261002T1044Z.png`, a frame I had reported as clean:
# the ribbon is a dark saturated red, ~1070 pixels inside the corner box, and it
# is separable from the app's own red text by its value -- (119,22,22) for the
# ribbon against (177,80,80) for a red label in the linux frame, which has no
# banner at all.
DEBUG_BANNER_MAX_G = 45
DEBUG_BANNER_MAX_B = 45
DEBUG_BANNER_MIN_R = 100
DEBUG_BANNER_MIN_PIXELS = 150

# What the ribbon actually looks like, measured rather than assumed, because
# the rule above is a colour test and a colour test cannot tell the framework's
# ribbon from anything else the corner happens to contain.
#
# On two independent captures (android/460-overlay-off-20261002T1044Z.png and
# android/audit-apk-nobanner-20261004T0635Z.png) the corner holds 1115 matching
# pixels spread over 84 rows, y=0..83, and the shape is a DIAGONAL BAND: every
# row contributes exactly 25 pixels and the run moves one pixel to the right per
# row (y=0 spans x=1196..1220, y=1 spans x=1197..1221, and the last row is the
# single pixel x=1279). Two properties of that shape carry the weight:
#
#   * it starts at y=0, so it reaches INTO the status bar band. Skipping rows
#     above the status bar to tell a status-bar icon from the ribbon would
#     delete the ribbon's own top third — on the capture above, 466 of the 1115
#     counted pixels are in the first 40 rows.
#   * it is a band whose x-range advances one pixel per row, which is what
#     separates it from anything else that happens to be red up there. A
#     green battery icon is not separable by this rule at all: the corner of
#     that same capture holds 610 pixels of exactly (24,204,71), and the test
#     above rejects every one of them twice over — 24 is below the minimum red,
#     and 204 is far above the maximum green. A status-bar icon cannot be
#     counted as ribbon pixels; if one ever is, the predicate has changed.

# The corner box the ribbon lives in, as a share of the frame.
DEBUG_BANNER_BOX_X = 140
DEBUG_BANNER_BOX_Y = 100

# A red band that runs across the whole frame is the app's own error banner,
# not Flutter's ribbon, and the ribbon is never that wide. Rows whose red
# reaches this far left are therefore not counted: the app is allowed to show
# a red error message, the framework's DEBUG ribbon is not something a capture
# can carry.
DEBUG_BANNER_FULL_WIDTH_X = 256
DEBUG_BANNER_FULL_WIDTH_MIN = 40

PNG_SIGNATURE = b"\x89PNG\r\n\x1a\n"

# --- Content rules -----------------------------------------------------------
#
# Measured 2026-10-02, on the three frames this gate accepted and should not
# have: 352-chat-long-20261002T0854Z.png, 352-chat-media-...0855Z.png and
# 352-chat-decrypt-error-...0857Z.png all returned rc=0 while the screen showed
# a room header, a composer and NOT ONE message. The pixel gate cannot see that
# -- a chat with nothing in it is a well-lit, well-coloured screen -- so the
# frame's own pixels are not enough and the a11y tree captured beside the frame
# has to be read as well.
#
# The rules below are keyed on the frame's screen name, because a frame is a
# claim about one screen: `chat-*` claims a conversation is on it.

# A frame whose screen name carries one of these is claiming a conversation.
#
# `chat-` is the original marker. A `-typed` one joins it because of what it
# let through: on 2026-10-02 the Windows frame `shot-04-typed.png` was captured
# on the login form -- "Вход в BareChat", a homeserver field, the featured
# server list -- and returned rc=0 with luma=0.934, ink=0.162, colors=8307,
# banner=0. The screen under test was a composer holding typed text; what got
# photographed was a bright, well-coloured, entirely wrong screen, and the name
# carried no `chat-` for the content rules to key on.
#
# The marker has no trailing hyphen because that is how these frames are named:
# `shot-04-typed`, and `shot-04-typed-2` for the re-take. Written as `-typed-`
# it matches only the second and misses the frame the rule was written for.
CHAT_SCREEN_MARKERS = ("chat-", "-typed")

# uiautomator dumps are written beside the frame under one of these names; the
# audit captures them as `<stem>.uiautomator.xml`.
DUMP_SUFFIXES = (".uiautomator.xml", "-a11y.xml", ".xml")

# Vertical band, as a share of frame height, where a chat's messages live:
# below the app bar, above the composer. Measured on 1280x800 frames with the
# header occupying the top ~19% and the composer starting at ~52% down an
# empty screen; the band is set wide because a busy timeline pushes the
# composer off the bottom of the frame entirely.
TIMELINE_TOP = 0.20
TIMELINE_BOTTOM = 0.72

# Text a chat shows INSTEAD of messages. An empty room is not short of words,
# it explains itself, and those lines are the ones that made the pixel gate
# call an empty timeline a screen full of content. Lower-cased, matched as
# substrings.
EMPTY_STATE_TEXT = (
    "введите сообщение",
    "сообщений сегодня",
    "сообщений в этой",
    "участник",
    "активност",
    "экспорт",
    "синхронизировано",
    "ctrl+shift",
    "нет комнат",
    "нет сообщени",
    "пусто",
    "пока нет",
)

# The composer is not a message. On an empty screen it sits inside the band
# this rule reads, and its placeholder ("Message...") is a line of text like any
# other, so it is excluded by class and by label.
COMPOSER_LABELS = (
    "message...",
    "message",
    "написать сообщение",
    "введите сообщение",
)

# The one screen whose emptiness is not the failure: `chat-decrypt-error` is
# supposed to show a placeholder standing in for a message that cannot be
# decrypted, so a placeholder counts as content there.
DECRYPT_PLACEHOLDER_MARKERS = (
    "не удалось расшифровать",
    "не удалось прочитать",
    "cannot decrypt",
    "unable to decrypt",
    "could not decrypt",
    "расшифровать",
)


class FrameError(Exception):
    """The file is not a PNG this gate can measure."""


@dataclass
class Measurement:
    width: int
    height: int
    luma: float
    ink: float
    colors: int
    rows_with_ink: float
    cols_with_ink: float
    debug_banner_px: int
    fingerprint: str

    def why_rejected(self) -> str | None:
        """The first gate this frame fails, or None when it passes."""
        if self.luma <= MIN_LUMA:
            return f"luma {self.luma:.4f} <= {MIN_LUMA}: black surface"
        if self.ink < MIN_INK:
            return (
                f"ink {self.ink:.4f} < {MIN_INK}: frame is bright but empty "
                f"({self.ink * 100:.1f}% of pixels are background) -- this is "
                f"the blank-window frame the old gate passed"
            )
        if self.rows_with_ink < MIN_ROW_COVERAGE or self.cols_with_ink < MIN_ROW_COVERAGE:
            return (
                f"ink covers {self.rows_with_ink:.1%} of rows and "
                f"{self.cols_with_ink:.1%} of columns, below "
                f"{MIN_ROW_COVERAGE:.0%}: content is confined to an edge"
            )
        if self.colors < MIN_COLORS:
            return f"colors {self.colors} < {MIN_COLORS}: too few to be a screen"
        if self.debug_banner_px >= DEBUG_BANNER_MIN_PIXELS:
            return (
                f"debug banner: {self.debug_banner_px} ribbon pixels in the "
                f"top-right corner (>= {DEBUG_BANNER_MIN_PIXELS}) -- this is a "
                f"debug build photographed with Flutter's DEBUG banner showing, "
                f"which devOverlay does not switch off"
            )
        return None


def _chunks(data: bytes) -> list[tuple[str, bytes]]:
    """Walk every chunk and verify its CRC.

    A PNG whose signature is intact but whose payload is corrupt decodes to
    nothing useful, and the real case found on 2026-10-02
    (`windows/shot-04-typed.png`, a truncated write from a capture that was
    interrupted) would pass a signature check. Each chunk carries a CRC32 of
    its own type and payload; checking it here is what makes "decodable" a
    property of the whole file rather than of its first eight bytes.
    """
    if not data.startswith(PNG_SIGNATURE):
        raise FrameError("not a PNG (bad signature)")
    pos = len(PNG_SIGNATURE)
    out: list[tuple[str, bytes]] = []
    seen_iend = False
    while pos + 8 <= len(data):
        (length,) = struct.unpack(">I", data[pos : pos + 4])
        ctype = data[pos + 4 : pos + 8].decode("ascii", "replace")
        start = pos + 8
        payload = data[start : start + length]
        if len(payload) != length:
            raise FrameError(
                f"decode: chunk {ctype} claims {length} bytes, only "
                f"{len(payload)} present (truncated file)"
            )
        stored = struct.unpack(">I", data[start + length : start + length + 4])[0]
        if zlib.crc32(ctype.encode("ascii", "replace") + payload) & 0xFFFFFFFF != stored:
            raise FrameError(f"decode: chunk {ctype} fails its CRC32")
        out.append((ctype, payload))
        pos = start + length + 4
        if ctype == "IEND":
            seen_iend = True
            break
    if not seen_iend:
        raise FrameError("decode: no IEND chunk (file is truncated)")
    return out


def _inflate(idat: bytes) -> bytes:
    """Decompress the image data completely, or say why it could not be.

    `zlib.decompress` and an incremental decompressor differ on a stream that
    stops early: the first may hand back what it has, the second knows whether
    the stream actually ended. A frame that stopped halfway through is exactly
    what this gate has to refuse.
    """
    obj = zlib.decompressobj()
    try:
        raw = obj.decompress(bytes(idat))
        raw += obj.flush()
    except zlib.error as exc:
        raise FrameError(f"decode: zlib refused the image data ({exc})") from exc
    if not obj.eof:
        raise FrameError("decode: image data stream ends before its zlib terminator")
    return raw


def _paeth(a: int, b: int, c: int) -> int:
    p = a + b - c
    pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
    if pa <= pb and pa <= pc:
        return a
    if pb <= pc:
        return b
    return c


def _unfilter(raw: bytes, width: int, height: int, channels: int) -> bytearray:
    """Reverse the per-scanline PNG filters, so pixels can be read."""
    stride = width * channels
    out = bytearray(stride * height)
    prev = bytearray(stride)
    pos = 0
    for y in range(height):
        ftype = raw[pos]
        pos += 1
        line = bytearray(raw[pos : pos + stride])
        pos += stride
        if ftype == 1:
            for i in range(channels, stride):
                line[i] = (line[i] + line[i - channels]) & 0xFF
        elif ftype == 2:
            for i in range(stride):
                line[i] = (line[i] + prev[i]) & 0xFF
        elif ftype == 3:
            for i in range(stride):
                left = line[i - channels] if i >= channels else 0
                line[i] = (line[i] + ((left + prev[i]) >> 1)) & 0xFF
        elif ftype == 4:
            for i in range(stride):
                left = line[i - channels] if i >= channels else 0
                upleft = prev[i - channels] if i >= channels else 0
                line[i] = (line[i] + _paeth(left, prev[i], upleft)) & 0xFF
        elif ftype != 0:
            raise FrameError(f"unknown PNG filter {ftype} on row {y}")
        out[y * stride : (y + 1) * stride] = line
        prev = line
    return out


def measure(path: Path) -> Measurement:
    """Read a PNG and return what this gate measures about it."""
    data = path.read_bytes()
    idat = bytearray()
    width = height = depth = ctype = 0
    for name, payload in _chunks(data):
        if name == "IHDR":
            width, height, depth, ctype = struct.unpack(">IIBB", payload[:10])
        elif name == "IDAT":
            idat += payload
        elif name == "IEND":
            break
    if not width or not height:
        raise FrameError("no IHDR")
    if depth != 8 or ctype not in (2, 6):
        raise FrameError(f"unsupported PNG: depth={depth} colour_type={ctype}")

    channels = 3 if ctype == 2 else 4
    pixels = _unfilter(_inflate(bytes(idat)), width, height, channels)

    # The background is the most common colour, not white: a dark-theme frame
    # is mostly dark, and treating its background as ink would pass everything.
    counts: dict[tuple[int, int, int], int] = {}
    row_ink = [0] * height
    col_ink = [0] * width
    total = 0
    luma_sum = 0.0
    for y in range(height):
        base = y * width * channels
        for x in range(width):
            o = base + x * channels
            r, g, b = pixels[o], pixels[o + 1], pixels[o + 2]
            total += 1
            luma_sum += (0.299 * r + 0.587 * g + 0.114 * b) / 255.0
            key = (r, g, b)
            counts[key] = counts.get(key, 0) + 1

    background = max(counts.items(), key=lambda kv: kv[1])[0]
    ink_pixels = 0
    for y in range(height):
        base = y * width * channels
        for x in range(width):
            o = base + x * channels
            if (pixels[o], pixels[o + 1], pixels[o + 2]) != background:
                ink_pixels += 1
                row_ink[y] += 1
                col_ink[x] += 1

    # Flutter's debug ribbon, counted where it is drawn.
    def _is_ribbon_red(o: int) -> bool:
        r, g, b = pixels[o], pixels[o + 1], pixels[o + 2]
        return (
            DEBUG_BANNER_MIN_R <= r <= 140
            and g <= DEBUG_BANNER_MAX_G
            and b <= DEBUG_BANNER_MAX_B
        )

    banner_px = 0
    for y in range(min(DEBUG_BANNER_BOX_Y, height)):
        base = y * width * channels
        wide = 0
        for x in range(min(DEBUG_BANNER_FULL_WIDTH_X, width)):
            if _is_ribbon_red(base + x * channels):
                wide += 1
        if wide >= DEBUG_BANNER_FULL_WIDTH_MIN:
            continue  # a full-width red band: the app's own, not the ribbon
        for x in range(max(0, width - DEBUG_BANNER_BOX_X), width):
            if _is_ribbon_red(base + x * channels):
                banner_px += 1

    rows = sum(1 for c in row_ink if c > 0) / height
    cols = sum(1 for c in col_ink if c > 0) / width
    return Measurement(
        width=width,
        height=height,
        luma=luma_sum / total,
        ink=ink_pixels / total,
        colors=len(counts),
        rows_with_ink=rows,
        cols_with_ink=cols,
        debug_banner_px=banner_px,
        fingerprint=hashlib.sha256(data).hexdigest()[:16],
    )


def find_dump(path: Path) -> Path | None:
    """The a11y dump captured beside this frame, if there is one."""
    for suffix in DUMP_SUFFIXES:
        candidate = path.with_name(path.stem + suffix)
        if candidate.is_file():
            return candidate
    return None


def _attr(node: str, name: str) -> str:
    m = re.search(rf'\s{name}="([^"]*)"', node)
    return (m.group(1) if m else "").strip()


def _decode_entities(text: str) -> str:
    for entity, char in (("&#10;", " "), ("&amp;", "&"), ("&quot;", '"'), ("&apos;", "'")):
        text = text.replace(entity, char)
    return text


def _top_of(bounds: str) -> int | None:
    m = re.match(r"\[(\d+),(\d+)\]", bounds.strip())
    return int(m.group(2)) if m else None


def message_rows(dump: Path, width: int, height: int) -> list[str]:
    """Labels of nodes in the timeline band that read as messages.

    A frame of a conversation is only evidence of a conversation when the
    conversation is in it. This reads the uiautomator tree next to the frame
    and returns the labels of nodes inside the timeline band, minus the lines
    an empty room shows instead of messages.
    """
    top = int(height * TIMELINE_TOP)
    bottom = int(height * TIMELINE_BOTTOM)
    rows: list[str] = []
    for node in re.findall(r"<node [^>]*>", dump.read_text(encoding="utf-8", errors="replace")):
        bounds = _attr(node, "bounds")
        y = _top_of(bounds)
        if y is None or not (top <= y < bottom):
            continue
        label = _decode_entities(_attr(node, "content-desc") or _attr(node, "text"))
        if not label:
            continue
        low = label.lower()
        if "EditText" in _attr(node, "class"):
            continue
        if low in COMPOSER_LABELS or any(marker in low for marker in EMPTY_STATE_TEXT):
            continue
        rows.append(label)
    return rows


def decrypt_placeholders(dump: Path) -> list[str]:
    text = _decode_entities(dump.read_text(encoding="utf-8", errors="replace")).lower()
    return [m for m in DECRYPT_PLACEHOLDER_MARKERS if m in text]


def content_verdict(path: Path, width: int, height: int, allow_missing: bool) -> str | None:
    """Why this frame's screen name is not backed by content, or None."""
    stem = path.stem.lower()
    if not any(marker in stem for marker in CHAT_SCREEN_MARKERS):
        return None
    dump = find_dump(path)
    if dump is None:
        if allow_missing:
            return None
        return (
            f"content: {path.name} claims a conversation but carries no a11y "
            f"dump beside it ({path.stem}{DUMP_SUFFIXES[0]}) -- whether a "
            f"message is on the frame cannot be checked"
        )
    rows = message_rows(dump, width, height)
    wants_placeholder = "decrypt" in stem
    if wants_placeholder:
        found = decrypt_placeholders(dump)
        if not found:
            return (
                f"content: {path.name} claims the undecryptable-message screen "
                f"but {dump.name} holds no placeholder "
                f"({', '.join(DECRYPT_PLACEHOLDER_MARKERS[:3])})"
            )
        return None
    if not rows:
        return (
            f"content: {path.name} claims a conversation but {dump.name} has "
            f"no message row in the timeline band "
            f"({TIMELINE_TOP:.0%}-{TIMELINE_BOTTOM:.0%} of the frame) -- only "
            f"the empty-room lines are there"
        )
    return None


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("frames", nargs="+", type=Path)
    ap.add_argument(
        "--allow-repeat",
        action="store_true",
        help="do not fail when two frames of different names are identical",
    )
    ap.add_argument(
        "--skip-backups",
        action="store_true",
        default=True,
        help="skip *.b.png backup copies (default: on; they are not screens)",
    )
    ap.add_argument(
        "--allow-missing-a11y",
        action="store_true",
        help=(
            "do not fail a chat frame that has no a11y dump beside it; the "
            "content rule is then unchecked for that frame"
        ),
    )
    args = ap.parse_args(argv)

    seen: dict[str, str] = {}
    failures = 0
    skipped = 0

    for path in args.frames:
        # `.b.png` files are backup copies of a frame, not frames of their own:
        # they are byte-identical to the file they back up and none of them is
        # recorded as a screen in the shot index. Counting them would report
        # every backed-up frame as a duplicate of itself.
        if args.skip_backups and path.name.endswith(".b.png"):
            skipped += 1
            continue
        try:
            m = measure(path)
        except FrameError as exc:
            print(f"FAIL {path.name}: {exc}")
            failures += 1
            continue
        except (OSError, zlib.error) as exc:
            print(f"FAIL {path.name}: unreadable ({exc})")
            failures += 1
            continue

        reason = m.why_rejected() or content_verdict(
            path, m.width, m.height, args.allow_missing_a11y
        )
        if reason:
            print(f"FAIL {path.name}: {reason}")
            failures += 1
            continue

        note = ""
        if m.fingerprint in seen and not args.allow_repeat:
            print(
                f"FAIL {path.name}: identical to {seen[m.fingerprint]} "
                f"(fingerprint {m.fingerprint}) -- the same surface cannot be "
                f"two different screens"
            )
            failures += 1
            continue
        seen.setdefault(m.fingerprint, path.name)

        print(
            f"ok   {path.name}: {m.width}x{m.height} luma={m.luma:.3f} "
            f"ink={m.ink:.3f} colors={m.colors} "
            f"rows={m.rows_with_ink:.2f} cols={m.cols_with_ink:.2f} "
            f"banner={m.debug_banner_px} fp={m.fingerprint}{note}"
        )

    checked = len(args.frames) - skipped
    if failures:
        print(
            f"\n{failures} of {checked} checked frame(s) rejected"
            + (f" ({skipped} backup(s) skipped)" if skipped else ""),
            file=sys.stderr,
        )
        return 1
    print(
        f"\nall {checked} checked frame(s) accepted"
        + (f" ({skipped} backup(s) skipped)" if skipped else "")
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
