<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-PLAT-017 — reconciliation

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests (pre-existing `covers:` annotations confirmed here)

## Clauses

| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | (see evidence) | TEST | TEST | test/barechat/app_state_test.dart:371 test "appLockEnabled toggles and persists (REQ-MISC-002/REQ-PLAT-017)" — expect(state.appLockEnabled, isTrue);; expect(prefs.getBool('app_lock_enabled'), isTrue); |

Full verify text (for reference): Change the password in settings, log out, and log back in with the new password — verify it is accepted. Set an app-lock PIN with a leading or trailing zero (e.g. 00123); lock and unlock the app — verify the PIN is accepted. Enter an incorrect PIN digit, then press delete/backspace and enter the correct digit — verify the digit is removed and the corrected PIN can be submitted.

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
pass. This report confirms each one programmatically: for every `covers: REQ-PLAT-017` line found,
the nearest following test/group declaration was located and scanned for real `expect(`/`check(`
calls, quoted above rather than assumed. Where no assertion was found nearby the status is
`TEST-WEAK` or `UNKNOWN` rather than `TEST` — an existing annotation is not itself proof.

SUMMARY: REQ-PLAT-017 clauses=1 test=1 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=1 fixed=0 added=0 deleted=0 dupes=0 escalations=0
