<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-PUSH-008 — reconciliation

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests (pre-existing `covers:` annotations confirmed here)

## Clauses

| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | (see evidence) | TEST | TEST | test/barechat/account_manager_test.dart:262 test "credentialsForPush/wakeBackgroundAccountForPush (REQ-AUTH-004/REQ-PUSH-008)" — expect(creds, isNull);; expect(AccountManager().backgroundSessionUserIdsForTest, isNot(contains('@active:localhost'))); |
| C2 | (see evidence) | TEST | TEST | test/barechat/push_usecase_test.dart:932 test "registerAccountInstanceUnguarded/unregisterAccountInstanceUnguarded " — expect(fake.registeredInstances, ['@alice:localhost', '@bob:localhost', '@carol:localhost'],; expect(fake.unregisteredInstances, ['@alice:localhost']); |
| C3 | (see evidence) | TEST | TEST | test/barechat/push_usecase_test.dart:978 test "routeNewEndpointForInstance (REQ-AUTH-004/REQ-PUSH-008: pusher registration per account)" — expect(resolverCalled, isFalse,; expect(seenInstance, '@bob:localhost', |
| C4 | (see evidence) | TEST | TEST | test/barechat/push_usecase_test.dart:1045 test "routeMessageForInstance (REQ-AUTH-004/REQ-PUSH-008: killed-process wake-up per account)" — expect(backgroundWakeCalled, isFalse,; expect(wokenUserId, '@bob:localhost', |

Full verify text (for reference): Sign in with two accounts, send messages to each in different rooms, and verify both accounts' notifications are delivered.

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
pass. This report confirms each one programmatically: for every `covers: REQ-PUSH-008` line found,
the nearest following test/group declaration was located and scanned for real `expect(`/`check(`
calls, quoted above rather than assumed. Where no assertion was found nearby the status is
`TEST-WEAK` or `UNKNOWN` rather than `TEST` — an existing annotation is not itself proof.

SUMMARY: REQ-PUSH-008 clauses=4 test=4 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=4 fixed=0 added=0 deleted=0 dupes=0 escalations=0
