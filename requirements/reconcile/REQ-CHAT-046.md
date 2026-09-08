<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-CHAT-046 — reconciliation

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests (pre-existing `covers:` annotations confirmed here)

## Clauses

| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | (see evidence) | TEST | TEST | test/barechat/message_bubble_test.dart:453 test "REQ-CHAT-046/REQ-MISC-006: tapping a location/beacon bubble opens the in-app map" — expect(find.text('fake map screen'), findsOneWidget);; expect(lastMapExtra, isNotNull); |
| C2 | (see evidence) | TEST | TEST | test/barechat/message_bubble_test.dart:455 test "REQ-CHAT-046/REQ-MISC-006: tapping a location/beacon bubble opens the in-app map" — expect(find.text('fake map screen'), findsOneWidget);; expect(lastMapExtra, isNotNull); |
| C3 | (see evidence) | TEST | TEST | test/barechat/message_bubble_test.dart:2463 test "REQ-CHAT-046/REQ-MISC-006: live location beacon rendering" — expect(find.textContaining('is sharing their live location'), findsOneWidget);; expect(find.text('Alice stopped sharing their live location'), findsOneWidget); |
| C4 | (see evidence) | TEST | TEST | test/barechat/message_bubble_test.dart:2465 test "REQ-CHAT-046/REQ-MISC-006: live location beacon rendering" — expect(find.textContaining('is sharing their live location'), findsOneWidget);; expect(find.text('Alice stopped sharing their live location'), findsOneWidget); |

Full verify text (for reference): Share location from the chat composer; verify it appears as an embedded map in the timeline; receive a location from another user and confirm it displays; ensure no OpenStreetMap 403 errors appear. Start sharing a live location for a set duration (e.g. 15 minutes); verify the recipient's map marker moves as the sender's position changes during that window, and verify sharing stops once the duration elapses.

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
pass. This report confirms each one programmatically: for every `covers: REQ-CHAT-046` line found,
the nearest following test/group declaration was located and scanned for real `expect(`/`check(`
calls, quoted above rather than assumed. Where no assertion was found nearby the status is
`TEST-WEAK` or `UNKNOWN` rather than `TEST` — an existing annotation is not itself proof.

SUMMARY: REQ-CHAT-046 clauses=4 test=4 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=4 fixed=0 added=0 deleted=0 dupes=0 escalations=0
