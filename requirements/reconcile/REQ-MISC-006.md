<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-MISC-006 — reconciliation

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests (pre-existing `covers:` annotations confirmed here)

## Clauses

| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | (see evidence) | TEST | TEST | test/barechat/message_bubble_test.dart:454 test "REQ-CHAT-046/REQ-MISC-006: tapping a location/beacon bubble opens the in-app map" — expect(find.text('fake map screen'), findsOneWidget);; expect(lastMapExtra, isNotNull); |
| C2 | (see evidence) | TEST | TEST | test/barechat/message_bubble_test.dart:456 test "REQ-CHAT-046/REQ-MISC-006: tapping a location/beacon bubble opens the in-app map" — expect(find.text('fake map screen'), findsOneWidget);; expect(lastMapExtra, isNotNull); |
| C3 | (see evidence) | TEST | TEST | test/barechat/message_bubble_test.dart:2464 test "REQ-CHAT-046/REQ-MISC-006: live location beacon rendering" — expect(find.textContaining('is sharing their live location'), findsOneWidget);; expect(find.text('Alice stopped sharing their live location'), findsOneWidget); |
| C4 | (see evidence) | TEST | TEST | test/barechat/message_bubble_test.dart:2466 test "REQ-CHAT-046/REQ-MISC-006: live location beacon rendering" — expect(find.textContaining('is sharing their live location'), findsOneWidget);; expect(find.text('Alice stopped sharing their live location'), findsOneWidget); |
| C5 | (see evidence) | TEST | TEST | test/barechat/media_sheet_test.dart:75 test "REQ-MISC-006: location entry gated by showLocation" — expect(find.text('Location'), findsOneWidget);; expect(find.text('Live Location'), findsOneWidget); |

Full verify text (for reference): Enable location sharing in settings and verify map feature works. Access app documentation or settings to review data sharing practices.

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
pass. This report confirms each one programmatically: for every `covers: REQ-MISC-006` line found,
the nearest following test/group declaration was located and scanned for real `expect(`/`check(`
calls, quoted above rather than assumed. Where no assertion was found nearby the status is
`TEST-WEAK` or `UNKNOWN` rather than `TEST` — an existing annotation is not itself proof.

SUMMARY: REQ-MISC-006 clauses=5 test=5 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=5 fixed=0 added=0 deleted=0 dupes=0 escalations=0
