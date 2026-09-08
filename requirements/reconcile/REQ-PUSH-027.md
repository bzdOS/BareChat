<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-PUSH-027 — reconciliation

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests (pre-existing `covers:` annotations confirmed here)

## Clauses

| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | (see evidence) | TEST | TEST | test/barechat/push_usecase_test.dart:591 test "handleBackgroundNotificationResponse (REQ-PUSH-027)" — expect(backend.calls, ['markRead', 'dispose']);; expect(backend.markReadRoomId, '!room:localhost'); |
| C2 | (see evidence) | TEST-WEAK | TEST-WEAK | test/barechat/push_usecase_test.dart:804 annotation precedes "handleBackgroundNotificationResponse against the real native library (REQ-PUSH-027)" but no expect()/check() found in its body within scan range |

Full verify text (for reference): Receive a notification, swipe/tap to reveal quick actions, select "Reply" or "Mark as Read," and verify the action completes without opening the app (or the app opens with the action pre-filled).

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
pass. This report confirms each one programmatically: for every `covers: REQ-PUSH-027` line found,
the nearest following test/group declaration was located and scanned for real `expect(`/`check(`
calls, quoted above rather than assumed. Where no assertion was found nearby the status is
`TEST-WEAK` or `UNKNOWN` rather than `TEST` — an existing annotation is not itself proof.

SUMMARY: REQ-PUSH-027 clauses=2 test=1 test-weak=1 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=2 fixed=0 added=0 deleted=0 dupes=0 escalations=0
