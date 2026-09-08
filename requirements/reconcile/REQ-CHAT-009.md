<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-CHAT-009 — reconciliation

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests (pre-existing `covers:` annotations confirmed here)

## Clauses

| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | (see evidence) | TEST | TEST | test/barechat/chat_timeline_features_test.dart:150 test "REQ-CHAT-001/009/019/035: mergeIncomingEvents" — expect(merged.map((e) => e.id).toList(), ['\$new1', '\$old2', '\$old1']);; expect(merged.map((e) => e.id).toList(), ['\$new2', '\$new1', '\$old1']); |
| C2 | (see evidence) | TEST | TEST | test/barechat/chat_timeline_features_test.dart:154 test "REQ-CHAT-001/009/019/035: mergeIncomingEvents" — expect(merged.map((e) => e.id).toList(), ['\$new1', '\$old2', '\$old1']);; expect(merged.map((e) => e.id).toList(), ['\$new2', '\$new1', '\$old1']); |
| C3 | (see evidence) | TEST | TEST | test/barechat/chat_timeline_features_test.dart:211 test "REQ-CHAT-009/019/039: appendOlderPage" — expect(merged.map((e) => e.id).toList(), ['\$new2', '\$new1', '\$old2', '\$old1'],; expect(identical(appendOlderPage(current, const []), current), isTrue); |
| C4 | (see evidence) | TEST | TEST | test/barechat/chat_timeline_features_test.dart:214 test "REQ-CHAT-009/019/039: appendOlderPage" — expect(merged.map((e) => e.id).toList(), ['\$new2', '\$new1', '\$old2', '\$old1'],; expect(identical(appendOlderPage(current, const []), current), isTrue); |

Full verify text (for reference): Scroll to the top of a room's message timeline; verify older messages load progressively. In a room with hundreds or thousands of messages and many non-message events, scroll up and verify no messages are missing or hidden. Load a previously-visited room; verify its history is accessible.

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
pass. This report confirms each one programmatically: for every `covers: REQ-CHAT-009` line found,
the nearest following test/group declaration was located and scanned for real `expect(`/`check(`
calls, quoted above rather than assumed. Where no assertion was found nearby the status is
`TEST-WEAK` or `UNKNOWN` rather than `TEST` — an existing annotation is not itself proof.

SUMMARY: REQ-CHAT-009 clauses=4 test=4 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=4 fixed=0 added=0 deleted=0 dupes=0 escalations=0
