<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-CHAT-039 — reconciliation

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests (pre-existing `covers:` annotations confirmed here)

## Clauses

| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | (see evidence) | TEST | TEST | test/barechat/chat_timeline_features_test.dart:213 test "REQ-CHAT-009/019/039: appendOlderPage" — expect(merged.map((e) => e.id).toList(), ['\$new2', '\$new1', '\$old2', '\$old1'],; expect(identical(appendOlderPage(current, const []), current), isTrue); |
| C2 | (see evidence) | TEST | TEST | test/barechat/chat_timeline_features_test.dart:216 test "REQ-CHAT-009/019/039: appendOlderPage" — expect(merged.map((e) => e.id).toList(), ['\$new2', '\$new1', '\$old2', '\$old1'],; expect(identical(appendOlderPage(current, const []), current), isTrue); |
| C3 | (see evidence) | TEST | TEST | test/barechat/permalink_test.dart:73 test "REQ-CHAT-039: permalinkTargetsCurrentRoomEvent" — expect(permalinkTargetsCurrentRoomEvent(parsed, '!room:matrix.org'), isTrue);; expect(permalinkTargetsCurrentRoomEvent(parsed, '!room:matrix.org'), isFalse); |

Full verify text (for reference): Click a link to jump to a message 50+ messages up in history. Click it again and verify it jumps to the same message again (not just once). Scroll down from an old message when more messages are being loaded. Verify the view does not jump to the bottom before all messages are loaded. Send a message with an image in dark mode. Verify text overlaid on the image is readable and does not blend into the background.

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
pass. This report confirms each one programmatically: for every `covers: REQ-CHAT-039` line found,
the nearest following test/group declaration was located and scanned for real `expect(`/`check(`
calls, quoted above rather than assumed. Where no assertion was found nearby the status is
`TEST-WEAK` or `UNKNOWN` rather than `TEST` — an existing annotation is not itself proof.

SUMMARY: REQ-CHAT-039 clauses=3 test=3 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=3 fixed=0 added=0 deleted=0 dupes=0 escalations=0
