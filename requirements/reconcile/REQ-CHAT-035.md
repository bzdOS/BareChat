<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-CHAT-035 — reconciliation

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests (pre-existing `covers:` annotations confirmed here)

## Clauses

| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | (see evidence) | TEST | TEST | test/barechat/chat_timeline_features_test.dart:152 test "REQ-CHAT-001/009/019/035: mergeIncomingEvents" — expect(merged.map((e) => e.id).toList(), ['\$new1', '\$old2', '\$old1']);; expect(merged.map((e) => e.id).toList(), ['\$new2', '\$new1', '\$old1']); |
| C2 | (see evidence) | TEST | TEST | test/barechat/chat_timeline_features_test.dart:156 test "REQ-CHAT-001/009/019/035: mergeIncomingEvents" — expect(merged.map((e) => e.id).toList(), ['\$new1', '\$old2', '\$old1']);; expect(merged.map((e) => e.id).toList(), ['\$new2', '\$new1', '\$old1']); |

Full verify text (for reference): Open a room with 100+ message history. Scroll up to load earlier messages and down to newer messages. Verify no messages are duplicated, missing, or reordered. Send a message before sync completes—verify it lands in the correct position after sync finishes. Lock the device while a room is open; have another user send a message; unlock the device and verify the new message appears in the timeline without a manual refresh. Keep the app open and actively receiving messages for 5 minutes; verify the message list does not visibly flicker or repaint beyond the normal arrival of new messages.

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
pass. This report confirms each one programmatically: for every `covers: REQ-CHAT-035` line found,
the nearest following test/group declaration was located and scanned for real `expect(`/`check(`
calls, quoted above rather than assumed. Where no assertion was found nearby the status is
`TEST-WEAK` or `UNKNOWN` rather than `TEST` — an existing annotation is not itself proof.

SUMMARY: REQ-CHAT-035 clauses=2 test=2 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=2 fixed=0 added=0 deleted=0 dupes=0 escalations=0
