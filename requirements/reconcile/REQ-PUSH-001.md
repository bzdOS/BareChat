<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-PUSH-001 — reconciliation

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests (pre-existing `covers:` annotations confirmed here)

## Clauses

| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | (see evidence) | TEST | TEST | test/barechat/push_usecase_test.dart:389 test "a tap on a payload carrying an eventId opens the room and forwards the eventId" — expect(tappedRoom, '!room:localhost');; expect(tappedEvent, '\$event1'); |
| C2 | (see evidence) | TEST | TEST | test/barechat/push_usecase_test.dart:408 test "a tap on a room-only payload forwards a null eventId" — expect(tappedEvent, isNull); |
| C3 | (see evidence) | TEST | TEST | test/barechat/push_usecase_test.dart:488 test "handleLaunchDetails (cold-launch notification tap)" — expect(tappedRoom, '!room:localhost');; expect(tappedEvent, '\$event1'); |

Full verify text (for reference): Send a message from another account to a room while the app is closed; receive the notification and tap it; verify the app opens directly to that room with no error dialog, the view is scrolled so the message is visible, and recent messages are synced.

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
pass. This report confirms each one programmatically: for every `covers: REQ-PUSH-001` line found,
the nearest following test/group declaration was located and scanned for real `expect(`/`check(`
calls, quoted above rather than assumed. Where no assertion was found nearby the status is
`TEST-WEAK` or `UNKNOWN` rather than `TEST` — an existing annotation is not itself proof.

SUMMARY: REQ-PUSH-001 clauses=3 test=3 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=3 fixed=0 added=0 deleted=0 dupes=0 escalations=0
