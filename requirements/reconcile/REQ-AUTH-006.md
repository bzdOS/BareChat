<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-AUTH-006 — reconciliation

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests (pre-existing `covers:` annotations confirmed here)

## Clauses

| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | (see evidence) | TEST | TEST | test/barechat/account_manager_test.dart:110 test "REQ-AUTH-006: removeAccountByUserId removes the matching account " — expect(AccountManager().accounts.map((a) => a.userId), contains('@a:localhost'));; expect(AccountManager().accounts.map((a) => a.userId), isNot(contains('@a:localhost'))); |
| C2 | (see evidence) | TEST | TEST | test/barechat/account_manager_test.dart:124 test "REQ-AUTH-006: removeAccountByUserId is a no-op for an unknown user id" — expect(AccountManager().accounts.length, before); |
| C3 | (see evidence) | TEST | TEST | test/barechat/deactivate_account_uia_test.dart:38 test "DeactivateUiaInfo.needs (REQ-AUTH-006)" — expect(info.needs('m.login.password'), isTrue);; expect(info.needs('m.login.sso'), isFalse); |

Full verify text (for reference): In account settings, select Logout; verify the account is removed from the app but remains on the server. For SSO accounts, delete the account without being prompted for a password.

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
pass. This report confirms each one programmatically: for every `covers: REQ-AUTH-006` line found,
the nearest following test/group declaration was located and scanned for real `expect(`/`check(`
calls, quoted above rather than assumed. Where no assertion was found nearby the status is
`TEST-WEAK` or `UNKNOWN` rather than `TEST` — an existing annotation is not itself proof.

SUMMARY: REQ-AUTH-006 clauses=3 test=3 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=3 fixed=0 added=0 deleted=0 dupes=0 escalations=0
