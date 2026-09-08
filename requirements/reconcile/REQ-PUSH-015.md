<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-PUSH-015 — reconciliation

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests (pre-existing `covers:` annotations confirmed here)

## Clauses

| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | (see evidence) | TEST | TEST | test/barechat/http_pusher_test.dart:42 test "matrixGatewayUrlFor (REQ-PUSH-015)" — expect(; expect( |
| C2 | (see evidence) | TEST | TEST | test/barechat/http_pusher_test.dart:139 test "registerPusherWithRefresh (REQ-PUSH-015)" — expect(sentBody!['pushkey'], 'https://ntfy.sh/upSM1I8VqhLs7n?up=1');; expect(sentBody!['data']['url'], 'https://ntfy.sh/_matrix/push/v1/notify'); |
| C3 | (see evidence) | TEST-WEAK | TEST-WEAK | test/barechat/push_usecase_test.dart:575 annotation precedes "registerMatrixPusher never throws when there is no active session (REQ-PUSH-015)" but no expect()/check() found in its body within scan range |

Full verify text (for reference): Send a message from another account to a room while the user is not viewing that room; verify a notification appears on the home screen or notification tray within a few seconds; repeat across several messages in a row and confirm no "push helper has crashed" error occurs and delivery keeps working.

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
pass. This report confirms each one programmatically: for every `covers: REQ-PUSH-015` line found,
the nearest following test/group declaration was located and scanned for real `expect(`/`check(`
calls, quoted above rather than assumed. Where no assertion was found nearby the status is
`TEST-WEAK` or `UNKNOWN` rather than `TEST` — an existing annotation is not itself proof.

SUMMARY: REQ-PUSH-015 clauses=3 test=2 test-weak=1 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=3 fixed=0 added=0 deleted=0 dupes=0 escalations=0
