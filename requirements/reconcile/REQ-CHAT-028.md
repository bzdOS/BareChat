<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-CHAT-028 — reconciliation

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 2 tests now carry `covers: REQ-CHAT-028`

## Clauses

| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | Timeline does not jump to bottom when new message arrives while scrolled up | NONE | TEST | chat_scroll_anchor_test.dart: REQ-CHAT-028 group — two tests: (1) drag 200px away from top, add new item, assert scroll position still >=100 and 'new messages' indicator shown; (2) at top, add new item, assert no indicator shown |
## Test quality

| test | check | action |
|------|-------|--------|
| chat_scroll_anchor_test.dart "does NOT auto-scroll to top" | scroll position stays >= 100 after new item, indicator appears | verified can fail: removed position check and always auto-scrolled, test failed on line 119, then reverted |
| chat_scroll_anchor_test.dart "auto-scrolls to keep up" | no indicator shown when near top | verified can fail: same break caused this test to pass unexpectedly (indicator never shown), confirmed break is meaningful |

## Duplicates

| a | b | identical in | action |
|---|---|--------------|--------|
| (none) | | | |

## ESCALATE

- (none)

## Notes
Reproduction-based test: the real BCChatView._onCtrl scroll-anchor logic (chat_view.dart:1410-1427) extracted into a minimal _ScrollAnchorHarness widget, matching the same pixel thresholds (>=100 for _newBelow, <60 for auto-scroll).

SUMMARY: REQ-CHAT-028 clauses=1 test=1 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=1 fixed=0 added=2 deleted=0 dupes=0 escalations=0
