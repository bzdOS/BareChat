#!/usr/bin/env python3
"""Lint: the chat-list preview of a room is chosen in ONE place.

Rules (lib/ and native/barechat_core/src):
  1. `.hydratePreview(` is called only from lib/barechat/domain/sync_usecase.dart.
  2. Every function there that reads `_cachedVisibleEvents(` also calls
     `RoomStore.previewBehind(` (a cache older than the room's latest event
     time must not settle the preview).
  3. native/barechat_core/src holds no preview-selection function: the core
     keeps the latest event Dart chose (`set_latest_event`) and never picks
     one itself (read_local_preview/pick_preview/needs_preview/
     hydrate_preview/apply_hydrated are gone and must not come back).
Exit 1 with the offending places on a violation.
"""
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
OWNER = "lib/barechat/domain/sync_usecase.dart"
NATIVE = ROOT / "native" / "barechat_core" / "src"
NATIVE_PREVIEW_NAMES = (
    "read_local_preview",
    "pick_preview",
    "needs_preview",
    "hydrate_preview",
    "apply_hydrated",
)
bad = []
for p in sorted((ROOT / "lib").rglob("*.dart")):
    rel = p.relative_to(ROOT).as_posix()
    text = p.read_text(encoding="utf-8")
    if rel != OWNER and re.search(r"\.hydratePreview\(", text):
        bad.append(f"{rel}: second path choosing a preview (.hydratePreview)")
owner = (ROOT / OWNER).read_text(encoding="utf-8")
# split into top-level-ish chunks at member declarations (2-space indent)
chunks = re.split(r"\n(?=  (?:@\w+\s+)?(?:static\s+)?(?:Future<[^\n]*>|void|bool|int|String)\s+\w+\()", owner)
for c in chunks:
    reads = [m for m in re.finditer(r"await _cachedVisibleEvents\(", c)]
    if reads and "previewBehind(" not in c:
        name = c.strip().splitlines()[0][:80]
        bad.append(f"{OWNER}: cache read without previewBehind in: {name}")
for p in sorted(NATIVE.rglob("*.rs")):
    rel = p.relative_to(ROOT).as_posix()
    text = p.read_text(encoding="utf-8")
    for name in NATIVE_PREVIEW_NAMES:
        if re.search(rf"\b{name}\b", text):
            bad.append(f"{rel}: native core chooses a preview again ({name})")
if bad:
    print("\n".join(bad))
    sys.exit(1)
print("preview single path: ok")
