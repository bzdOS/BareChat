<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-CHAT-056 — reconciliation

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests (pre-existing `covers:` annotations confirmed here)

## Clauses

| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1, C2 | (see evidence) | TEST | TEST | test/barechat/message_bubble_test.dart:2108 test "REQ-CHAT-056: a preview card per link, not just the first" — expect(find.text('Title A'), findsOneWidget);; expect(find.text('Title B'), findsOneWidget); |
| C3, C4 | (see evidence) | TEST | TEST | test/barechat/message_bubble_test.dart:2163 test "link previews off: the collapsed per-message hint" — expect(find.textContaining('Show preview'), findsOneWidget);; expect(find.textContaining('a.example.org'), findsWidgets); |
| C3 | (see evidence) | TEST | TEST | test/barechat/chat_controller_test.dart:100 test "shouldPrefetchLinkPreviews" — expect(shouldPrefetchLinkPreviews(), isFalse);; expect(shouldPrefetchLinkPreviews(), isTrue); |

Full verify text (for reference): Turn on Settings -> Media -> "Show link previews" (off by default, so no link is fetched until the user asks for it). Send a message with a URL to a website. Verify a preview card appears with the page title and description. Receive a message with multiple links and verify each link shows its own distinct preview card matching its title, description, and image, with no preview missing or mixed up between links. Verify no 403 errors occur. Then turn the setting back off and verify a message with a link shows the muted "Show preview" hint row instead of a card, and that tapping that row reveals a card for that one message only.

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
pass. This report confirms each one programmatically: for every `covers: REQ-CHAT-056` line found,
the nearest following test/group declaration was located and scanned for real `expect(`/`check(`
calls, quoted above rather than assumed. Where no assertion was found nearby the status is
`TEST-WEAK` or `UNKNOWN` rather than `TEST` — an existing annotation is not itself proof.

SUMMARY: REQ-CHAT-056 clauses=1 test=1 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=3 fixed=0 added=0 deleted=0 dupes=0 escalations=0
