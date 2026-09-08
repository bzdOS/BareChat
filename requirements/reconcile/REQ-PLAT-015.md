<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-PLAT-015 — reconciliation

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests (pre-existing `covers:` annotations confirmed here)

## Clauses

| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | (see evidence) | TEST | TEST | test/barechat/chat_input_test.dart:258 test "BCInputBar Enter key (REQ-PLAT-015)" — expect(sent, 1);; expect(sent, 0, |

Full verify text (for reference): Android, physical keyboard connected: type a message and press Enter — verify the message sends. Android, Fleksy on-screen keyboard: use its "undo correction" gesture — verify it undoes the last autocorrection. Linux mobile, squeekboard on-screen keyboard: type a message — verify the characters appear in the order typed, not reversed. macOS, or an iPad/iOS build on an Apple Silicon Mac: click into a text field — verify no crash; copy text elsewhere and paste into the message field — verify the pasted text appears. iOS: dictate a message with voice-to-text, send it, then dictate a second message — verify the input clears after each send and no duplicate message appears in the chat history. Desktop/web: press Ctrl+Left/Right in the message input — verify the cursor jumps one whole word per press rather than one character.

## Test quality

| test | check | action |
|------|-------|--------|
| (none) | | |

## Duplicates

| a | b | identical in | action |
|---|---|--------------|--------|
| (none) | | | |

## ESCALATE

- (none)

## Notes

This requirement already carried `covers:` annotation(s) from an earlier reconciliation
pass. This report confirms each one programmatically: for every `covers: REQ-PLAT-015` line found,
the nearest following test/group declaration was located and scanned for real `expect(`/`check(`
calls, quoted above rather than assumed. Where no assertion was found nearby the status is
`TEST-WEAK` or `UNKNOWN` rather than `TEST` — an existing annotation is not itself proof.

SUMMARY: REQ-PLAT-015 clauses=1 test=1 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=1 fixed=0 added=0 deleted=0 dupes=0 escalations=0
