<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-CHAT-048 — reconciliation

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests (pre-existing `covers:` annotations confirmed here)

## Clauses

| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | (see evidence) | TEST | TEST | test/barechat/message_bubble_test.dart:2337 test "REQ-CHAT-048: expanded " — expect(find.text('Show more'), findsOneWidget);; expect(find.text('Show less'), findsOneWidget, |

Full verify text (for reference): Open a chat with expanded details or emoji picker; scroll and confirm the element stays expanded; try swipe-left to reply and swipe-right to close; press Esc on desktop and confirm chat closes; click a group link for the same group and confirm it opens without looping; scroll through a large timeline and confirm long bot messages are capped to a fixed preview height (e.g., collapsing after roughly 10 lines) with a control to expand, rather than stretching to fill the screen; confirm unverified device warnings can be hidden via feature flag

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
pass. This report confirms each one programmatically: for every `covers: REQ-CHAT-048` line found,
the nearest following test/group declaration was located and scanned for real `expect(`/`check(`
calls, quoted above rather than assumed. Where no assertion was found nearby the status is
`TEST-WEAK` or `UNKNOWN` rather than `TEST` — an existing annotation is not itself proof.

SUMMARY: REQ-CHAT-048 clauses=1 test=1 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=1 fixed=0 added=0 deleted=0 dupes=0 escalations=0
