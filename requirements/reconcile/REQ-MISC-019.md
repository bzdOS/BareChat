<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-MISC-019 — reconciliation

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests (pre-existing `covers:` annotations confirmed here)

## Clauses

| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | (see evidence) | TEST | TEST | test/barechat/composer_keyboard_visibility_test.dart:78 test "REQ-MISC-019 (FC #1867): with a realistic keyboard open, the message " — expect(tester.takeException(), isNull);; expect(fieldFinder, findsOneWidget); |
| C2 | (see evidence) | TEST | TEST | test/barechat/composer_keyboard_visibility_test.dart:111 test "REQ-MISC-019 (FC #1867): a growing multi-line draft still stays above " — expect(tester.takeException(), isNull);; expect(tester.takeException(), isNull); |

Full verify text (for reference): Tap message input field to open keyboard and verify the last line of input is visible (not cut off).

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
pass. This report confirms each one programmatically: for every `covers: REQ-MISC-019` line found,
the nearest following test/group declaration was located and scanned for real `expect(`/`check(`
calls, quoted above rather than assumed. Where no assertion was found nearby the status is
`TEST-WEAK` or `UNKNOWN` rather than `TEST` — an existing annotation is not itself proof.

SUMMARY: REQ-MISC-019 clauses=2 test=2 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=2 fixed=0 added=0 deleted=0 dupes=0 escalations=0
