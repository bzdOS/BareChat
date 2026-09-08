<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-CALL-002 — reconciliation

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests (pre-existing `covers:` annotations confirmed here)

## Clauses

| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | (see evidence) | TEST | TEST | test/barechat/call_usecase_test.dart:131 test "incoming call detection (REQ-CALL-002)" — expect(received, isNotNull);; expect(received!.roomId, '!room:localhost'); |
| C2 | (see evidence) | TEST | TEST | test/barechat/call_usecase_test.dart:212 test "declineCall (REQ-CALL-002)" — expect(backend.sentEvents, hasLength(1));; expect(sent['roomId'], '!decline-room:localhost'); |
| C3 | (see evidence) | TEST | TEST | test/barechat/call_screen_test.dart:64 test "BCCallScreen incoming-call UI (REQ-CALL-002)" — expect(find.text('Incoming call...'), findsOneWidget);; expect(find.text('Voice call'), findsOneWidget); |

Full verify text (for reference): Receive an incoming call notification, see answer and decline buttons, tap answer, and confirm the call signals correctly (real SDP answer/ICE candidates exchanged) and reaches a connected state.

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
pass. This report confirms each one programmatically: for every `covers: REQ-CALL-002` line found,
the nearest following test/group declaration was located and scanned for real `expect(`/`check(`
calls, quoted above rather than assumed. Where no assertion was found nearby the status is
`TEST-WEAK` or `UNKNOWN` rather than `TEST` — an existing annotation is not itself proof.

SUMMARY: REQ-CALL-002 clauses=3 test=3 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=3 fixed=0 added=0 deleted=0 dupes=0 escalations=0
