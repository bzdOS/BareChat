#!/usr/bin/env python3
"""Lint: the "not protected by end-to-end encryption" banner is drawn only from
a room confirmed plain, never from the state "unknown".

Parses lib/ Dart source (parenthesis-matched `if (...)` conditions, not a bare
text search) and checks:
  1. Every use of `chatViewUnencryptedBannerText` sits under an `if (...)`
     whose condition also tests `_unencryptedBannerDismissed` (the banner's
     own visibility gate) AND `isConfirmedUnencrypted`; the nearest such `if`
     before the use is the one examined.
  2. No `if (...)` condition tests `_unencryptedBannerDismissed` together with
     a bare `isEncrypted` (the "unknown reads as open" shape).
  3. In ChatController, `isConfirmedUnencrypted` is `encryption ==
     RoomEncryption.plain`, and `encryption` answers `unknown` first while
     `encryptionKnown` is false.
Usage: check_unencrypted_banner_guard.py [repo_root]
Exit 1 with the offending places on a violation.
"""
import pathlib
import re
import sys

ROOT = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else pathlib.Path(__file__).resolve().parent.parent)
KEY = "chatViewUnencryptedBannerText"
GATE = "_unencryptedBannerDismissed"


def conditions(text):
    """Yield (start_offset, condition_text) for every `if (...)`."""
    for m in re.finditer(r"\bif\s*\(", text):
        i = m.end()
        depth = 1
        while i < len(text) and depth:
            c = text[i]
            depth += (c == "(") - (c == ")")
            i += 1
        yield m.start(), text[m.end():i - 1]


bad = []
for p in sorted((ROOT / "lib").rglob("*.dart")):
    rel = p.relative_to(ROOT).as_posix()
    if rel.startswith("lib/l10n/"):
        continue  # generated: defines the string, never draws the banner
    text = p.read_text(encoding="utf-8")
    conds = list(conditions(text))
    for start, cond in conds:
        if GATE in cond and re.search(r"(?<![\w.])!\s*\w*\.?isEncrypted\b", cond.replace("!c.", "!")) \
                and "isConfirmedUnencrypted" not in cond:
            bad.append(f"{rel}: banner gate reads a bare !isEncrypted: {' '.join(cond.split())}")
    for m in re.finditer(KEY, text):
        gate = [c for s, c in conds if s < m.start() and GATE in c]
        if not gate:
            bad.append(f"{rel}: {KEY} used with no {GATE} gate before it")
        elif "isConfirmedUnencrypted" not in gate[-1]:
            bad.append(f"{rel}: {KEY} not gated by isConfirmedUnencrypted: {' '.join(gate[-1].split())}")

ctl = (ROOT / "lib/barechat/ui/chat_controller.dart").read_text(encoding="utf-8")
g = re.search(r"bool get isConfirmedUnencrypted\s*=>\s*([^;]*);", ctl)
if not g or " ".join(g.group(1).split()) != "encryption == RoomEncryption.plain":
    bad.append("chat_controller.dart: isConfirmedUnencrypted must be `encryption == RoomEncryption.plain`")
e = re.search(r"RoomEncryption get encryption\s*=>\s*([^;]*);", ctl)
if not e or not " ".join(e.group(1).split()).startswith("!encryptionKnown ? RoomEncryption.unknown"):
    bad.append("chat_controller.dart: `encryption` must answer unknown first while !encryptionKnown")

if bad:
    print("\n".join(bad))
    sys.exit(1)
print("unencrypted banner guard: ok")
