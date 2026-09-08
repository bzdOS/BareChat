<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-CHAT-031 — reconciliation

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests (no test exists)

## Clauses

| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | Desktop drag-select highlights text with copy menu | NONE | NONE | SelectionArea is Flutter built-in; intercepts synthetic taps in widget tests, making direct assertion impossible |
| C2 | Mobile long-press select with partial selection | NONE | NONE | Same as C1 — Flutter's SelectionArea handles long-press selection natively |
| C3 | Copy whole message / handle via options menu | NONE | NONE | Explicit menu items exist in code (message_bubble.dart:2871-2914) but are behind ChatController state requiring real backend |
| C4 | Copy code block retrieves full text | NONE | NONE | _CodeBlock's copy button (message_bubble.dart:4274-4284) exists but code block rendering requires loaded events |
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
NONE — references in message_bubble_test.dart (lines 241, 374, 642) are context-only comments noting SelectionArea presence; no assertion verifies selection/copy behaviour. SelectionArea intercepts synthetic taps, making direct widget-test verification of text selection impossible. The explicit copy menu items (C3, C4) require loaded events from a real backend session.

SUMMARY: REQ-CHAT-031 clauses=4 test=0 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=4 unknown=0 annotated=1 fixed=0 added=0 deleted=0 dupes=0 escalations=0
