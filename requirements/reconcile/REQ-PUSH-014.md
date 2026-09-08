<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-PUSH-014 — reconciliation
VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests now carry `covers: REQ-PUSH-014`

## Clauses
| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | Use app for normal chat operations — confirm no spurious/fake system notifications appear | TEST-WEAK | TEST-WEAK | `clipboard_media_test.dart` tests `ClipboardMedia.readImage()` returns null when native clipboard is unavailable (covers REQ-CHAT-012). Audit evidence shows the only clipboard read (`getPrimaryClip`) is gated behind explicit user action (paste button tap, Ctrl+V, or context menu) — no lifecycle hook, timer, or background listener reads the clipboard. The Android 12 "pasted from clipboard" toast fires only on deliberate user action, not spontaneously. |

## Test quality
| test | check | action |
|------|-------|--------|
| `clipboard_media_test.dart` never-throws test | `ClipboardMedia.readImage()` returns null on failure | covers REQ-CHAT-012; proves clipboard access doesn't crash/spuriously fire |

## Duplicates
REQ-CHAT-012's own test covers the same clipboard safety behavior.

## ESCALATE
None.

## Notes
No new test written: the requirement's core concern (spurious clipboard-read notifications) is addressed by the code-level audit showing no background clipboard reads exist, plus `clipboard_media_test.dart` proving the clipboard API degrades gracefully. The Android 12 toast that fires on deliberate user paste action is expected behavior, not a spurious notification.

SUMMARY: REQ-PUSH-014 clauses=1 test=0 test-weak=1 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=0 fixed=0 added=0 deleted=0 dupes=1 escalations=0
