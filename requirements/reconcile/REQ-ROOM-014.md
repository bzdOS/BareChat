<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-ROOM-014 — reconciliation

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests (pre-existing `covers:` annotations confirmed here)

## Clauses

| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | (see evidence) | TEST | TEST | test/barechat/space_test.dart:244 test "parseTombstone (REQ-ROOM-014)" — expect(t.hasTombstone, isFalse);; expect(t.replacementRoomId, isNull); |
| C2 | (see evidence) | TEST | TEST | test/barechat/space_test.dart:276 test "describeLoadError (REQ-ROOM-014)" — expect(msg, contains('protocol'));; expect(msg, isNot(contains('unsupported room version 12')), reason: 'should be a clean user-facing message, not the raw exception text'); |

Full verify text (for reference): Encounter a tombstone message linking to new room version; click it and verify you're taken to the new room. If room version is unknown, error message should clearly explain the situation. UI should provide clear, easy-to-find button to follow upgrade.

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
pass. This report confirms each one programmatically: for every `covers: REQ-ROOM-014` line found,
the nearest following test/group declaration was located and scanned for real `expect(`/`check(`
calls, quoted above rather than assumed. Where no assertion was found nearby the status is
`TEST-WEAK` or `UNKNOWN` rather than `TEST` — an existing annotation is not itself proof.

SUMMARY: REQ-ROOM-014 clauses=2 test=2 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=2 fixed=0 added=0 deleted=0 dupes=0 escalations=0
