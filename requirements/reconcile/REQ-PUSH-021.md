<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-PUSH-021 — reconciliation

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests (pre-existing `covers:` annotations confirmed here)

## Clauses

| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | (see evidence) | TEST | TEST | test/barechat/app_state_test.dart:458 test "pushUnavailableDialogDismissed defaults to false and persists once set" — expect(state.pushUnavailableDialogDismissed, isFalse);; expect(state.pushUnavailableDialogDismissed, isTrue); |
| C2 | (see evidence) | TEST | TEST | test/barechat/push_usecase_test.dart:312 test "onPushUnavailable fires exactly once when no distributor exists anywhere (#2320/#2374)" — expect(fired, 1); |

Full verify text (for reference): Trigger the dialog, tap "do not show again," rotate the device and verify the dialog doesn't reappear; also verify it doesn't show again after closing and reopening the app.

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
pass. This report confirms each one programmatically: for every `covers: REQ-PUSH-021` line found,
the nearest following test/group declaration was located and scanned for real `expect(`/`check(`
calls, quoted above rather than assumed. Where no assertion was found nearby the status is
`TEST-WEAK` or `UNKNOWN` rather than `TEST` — an existing annotation is not itself proof.

SUMMARY: REQ-PUSH-021 clauses=2 test=2 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=2 fixed=0 added=0 deleted=0 dupes=0 escalations=0
