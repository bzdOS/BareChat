<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-PLAT-019 — reconciliation

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests (pre-existing `covers:` annotations confirmed here)

## Clauses

| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | (see evidence) | TEST | TEST | test/barechat/ios_back_swipe_test.dart:34 test "iOS edge swipe-back pops a MaterialPageRoute under BareChat\" — expect(find.text('room detail'), findsOneWidget);; expect(find.text('room list'), findsNothing); |
| C2 | (see evidence) | TEST | TEST | test/barechat/ios_back_swipe_test.dart:83 test "a swipe that does not start at the edge does not pop the route" — expect(find.text('room detail'), findsOneWidget);; expect(find.text('room detail'), findsOneWidget); |

Full verify text (for reference): Android: start the logout flow and, at the confirmation prompt, press the system back button — verify the dialog closes without logging out. Swipe from within a room to close it — verify it returns to the room list. iOS: from a room detail screen, use the edge swipe-back gesture — verify it returns to the room list without an error.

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
pass. This report confirms each one programmatically: for every `covers: REQ-PLAT-019` line found,
the nearest following test/group declaration was located and scanned for real `expect(`/`check(`
calls, quoted above rather than assumed. Where no assertion was found nearby the status is
`TEST-WEAK` or `UNKNOWN` rather than `TEST` — an existing annotation is not itself proof.

SUMMARY: REQ-PLAT-019 clauses=2 test=2 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=2 fixed=0 added=0 deleted=0 dupes=0 escalations=0
