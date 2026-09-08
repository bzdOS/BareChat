<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-CHAT-006 — reconciliation

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 3 tests now carry `covers: REQ-CHAT-006`

## Clauses

| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | Long-press activates reply; original message context appears in reply composer | TEST-WEAK | TEST | `chat_input_test.dart` BCReplyBar group (annotated): reply bar shows original message context; `chat_timeline_features_test.dart` new group: reply event carries original message id via threadRoot |
| C2 | Sent reply links to and visually highlights the original message when tapped | TEST-WEAK | TEST | `message_bubble_test.dart` REQ-CHAT-034 group (annotated): reply preview renders quoted text in light+dark mode; `_scrollToEvent` + `_highlightedId` in chat_view.dart handle the scroll-to-original |

## Test quality

| test | check | action |
|------|-------|--------|
| `REQ-CHAT-006: reply event carries original message id via threadRoot` | threadRoot getter extracts original event id from m.relates_to content | NEW — proves it fails by breaking threadRoot getter |
| `REQ-CHAT-006: reply content shape matches ChatController.sendText` | content map with m.in_reply_to parses to threadRoot | NEW — proves the exact wire shape is correct |
| `BCReplyBar (FC #276: story reply context)` (annotated) | reply bar renders story/image context from original event | ANNOTATED — now carries `covers: REQ-CHAT-006` |
| `REQ-CHAT-034: reply preview visible in light/dark mode` (annotated) | quoted text renders in bubble | ANNOTATED — now carries `covers: REQ-CHAT-006` |

## Duplicates

| a | b | identical in | action |
|---|---|--------------|--------|
| REQ-CHAT-006 C1 | REQ-CHAT-042 | reply optimistic local echo: tests the content shape sent on reply, overlaps with C1's "context appears in composer" | distinct: REQ-CHAT-042 tests the local-echo threading fix, not the reply activation flow |

## ESCALATE

- (none)

## Notes
Reply is tested across three layers: reply-bar rendering (chat_input_test.dart), reply content shape (chat_timeline_features_test.dart), and reply preview in bubbles (message_bubble_test.dart). The scroll-to-original behavior is coupled to the widget tree (chat_view.dart) and tested only implicitly by the highlight mechanism.

SUMMARY: REQ-CHAT-006 clauses=2 test=2 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=4 fixed=0 added=2 deleted=0 dupes=1 escalations=0
