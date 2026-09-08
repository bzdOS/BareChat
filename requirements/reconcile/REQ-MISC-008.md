<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-MISC-008 — reconciliation

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests (pre-existing `covers:` annotations confirmed here)

## Clauses

| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | (see evidence) | TEST | TEST | test/barechat/global_error_handling_test.dart:28 test "a widget that throws during build renders the friendly fallback, not the default error box" — expect(reported, isA<Exception>());; expect( |
| C2 | (see evidence) | TEST | TEST | test/barechat/global_error_handling_test.dart:69 test "a normal, non-throwing widget tree is completely unaffected" — expect(find.text('all good'), findsOneWidget);; expect(find.text('Something went wrong displaying this.'), findsNothing); |

Full verify text (for reference): Trigger various error conditions throughout the app (invalid server connection, permission denied, network failure, runtime exception). Verify error messages display with readable text, proper formatting, and clear information; user can dismiss or recover by navigating cleanly. Disable network connectivity while the app is open and in active use (e.g. mid-sync); verify a specific, readable message about the lost connection appears instead of the screen going unresponsive with no message, or showing a raw stack trace/exception dialog.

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
pass. This report confirms each one programmatically: for every `covers: REQ-MISC-008` line found,
the nearest following test/group declaration was located and scanned for real `expect(`/`check(`
calls, quoted above rather than assumed. Where no assertion was found nearby the status is
`TEST-WEAK` or `UNKNOWN` rather than `TEST` — an existing annotation is not itself proof.

SUMMARY: REQ-MISC-008 clauses=2 test=2 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=2 fixed=0 added=0 deleted=0 dupes=0 escalations=0
