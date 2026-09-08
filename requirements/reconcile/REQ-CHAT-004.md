<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-CHAT-004 — reconciliation

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 1 test now carries `covers: REQ-CHAT-004`

## Clauses

| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | Mark a message as unread; clear visual marker appears in timeline and room list | TEST-WEAK | TEST | `chat_list_item_test.dart` REQ-PLAT-025 group: manually-marked-unread dot shows "Marked as unread" tooltip; `chat_view_header_keyboard_test.dart` REQ-THEME-019 group: "Marked unread" pill renders in chat header; `room_store_test.dart`: marked-unread exemption from removal |

## Test quality

| test | check | action |
|------|-------|--------|
| `REQ-PLAT-025: manually-marked-unread dot` (annotated) | tooltip "Marked as unread" appears when manuallyUnread=true | ANNOTATED — now carries `covers: REQ-CHAT-004` |
| `REQ-THEME-019: marked-unread pill` | "Marked unread" chip renders in chat header | pre-existing, covers C1 from chat header side |
| `room_store_test.dart: marked unread exempted from removal` | unread state persists across room-store operations | pre-existing, covers persistence of C1 state |

## Duplicates

| a | b | identical in | action |
|---|---|--------------|--------|
| REQ-CHAT-004 C1 | REQ-PLAT-025 | unread dot tooltip: same visual marker tested from room-list side | annotate as `covers: REQ-CHAT-004` |
| REQ-CHAT-004 C1 | REQ-THEME-019 | unread pill in header: same marker tested from chat-view side | distinct file/coverage angle — no action needed |

## ESCALATE

- (none)

## Notes
Mark-as-unread is tested at three layers: room-list dot (chat_list_item_test.dart), chat-header pill (chat_view_header_keyboard_test.dart), and persistence (room_store_test.dart). All three cover C1 from different UI entry points.

SUMMARY: REQ-CHAT-004 clauses=1 test=1 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=1 fixed=0 added=0 deleted=0 dupes=2 escalations=0
