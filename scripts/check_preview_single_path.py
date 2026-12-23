#!/usr/bin/env python3
"""Lint: the chat-list preview of a room is chosen in ONE place.

Rules (lib/ and native/barechat_core/src):
  1. `.hydratePreview(` is called only from lib/barechat/domain/sync_usecase.dart.
  2. Every function there that reads `_cachedVisibleEvents(` also calls
     `RoomStore.previewBehind(` (a cache older than the room's latest event
     time must not settle the preview).
  3. native/barechat_core/src never chooses a preview from the local cache,
     which may be older than the room's latest event: the core keeps the event
     Dart chose (`set_latest_event`). One exception: chat_list_hydrate.rs calls
     `pick_preview` once, on the page it has just read from the server
     (`run_backwards_once`) for a room the sync left with no evidence.
     read_local_preview/needs_preview/hydrate_preview/apply_hydrated are gone
     and must not come back.
Exit 1 with the offending places on a violation.
"""
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
OWNER = "lib/barechat/domain/sync_usecase.dart"
NATIVE = "native/barechat_core/src"
NATIVE_GONE_NAMES = (
    "read_local_preview",
    "needs_preview",
    "hydrate_preview",
    "apply_hydrated",
)
PICKER_HOME = NATIVE + "/chat_list.rs"  # where pick_preview is defined
PICKER_CALLER = NATIVE + "/chat_list_hydrate.rs"  # its one caller
SERVER_READ = "run_backwards_once("


def dart_faults(root):
    bad = []
    for p in sorted((root / "lib").rglob("*.dart")):
        rel = p.relative_to(root).as_posix()
        text = p.read_text(encoding="utf-8")
        if rel != OWNER and re.search(r"\.hydratePreview\(", text):
            bad.append(f"{rel}: second path choosing a preview (.hydratePreview)")
    owner = (root / OWNER).read_text(encoding="utf-8")
    # split into top-level-ish chunks at member declarations (2-space indent)
    chunks = re.split(r"\n(?=  (?:@\w+\s+)?(?:static\s+)?(?:Future<[^\n]*>|void|bool|int|String)\s+\w+\()", owner)
    for c in chunks:
        reads = [m for m in re.finditer(r"await _cachedVisibleEvents\(", c)]
        if reads and "previewBehind(" not in c:
            name = c.strip().splitlines()[0][:80]
            bad.append(f"{OWNER}: cache read without previewBehind in: {name}")
    return bad


def native_faults(root):
    bad = []
    calls = 0
    for p in sorted((root / NATIVE).rglob("*.rs")):
        rel = p.relative_to(root).as_posix()
        code = re.sub(r"//[^\n]*", "", p.read_text(encoding="utf-8"))
        for name in NATIVE_GONE_NAMES:
            if re.search(rf"\b{name}\b", code):
                bad.append(f"{rel}: native core chooses a preview again ({name})")
        # an import and the definition are not uses
        uses = re.sub(r"\buse\s[^;]*;|\bfn\s+pick_preview\b", "", code)
        for m in re.finditer(r"\bpick_preview\b", uses):
            calls += 1
            # the enclosing top-level function, up to the call
            starts = list(re.finditer(r"^(?:pub(?:\([^)]*\))?\s+)?(?:async\s+)?fn\s", uses[:m.start()], re.M))
            before = uses[starts[-1].start():m.start()] if starts else ""
            if rel != PICKER_CALLER or SERVER_READ not in before or "\n}" in before:
                bad.append(f"{rel}: native core picks a preview outside the server page read (pick_preview)")
        if rel != PICKER_HOME and re.search(r"\bfn\s+pick_preview\b", code):
            bad.append(f"{rel}: second pick_preview definition")
    if calls > 1:
        bad.append(f"{NATIVE}: pick_preview is used {calls} times, the server page read is its one place")
    return bad


def main():
    bad = dart_faults(ROOT) + native_faults(ROOT)
    if bad:
        print("\n".join(bad))
        return 1
    print("preview single path: ok")
    return 0


if __name__ == "__main__":
    sys.exit(main())
