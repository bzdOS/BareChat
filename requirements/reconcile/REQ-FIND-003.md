<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-FIND-003 — reconciliation
VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests now carry `covers: REQ-FIND-003`

## Clauses
| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | Forward a message, a search box appears in the room picker | NONE | NONE | chat_view.dart:4639-4688 `_ForwardRoomPicker` has a "Search rooms..." TextField (:4666-4671) — chat_view.dart line refs are the implementation; status had been flipped NONE->TEST without naming a test |
| C2 | Type a room name, matching rooms appear in filtered results | NONE | NONE | chat_view.dart:4657-4660 filters `widget.rooms` by name/id on every keystroke; :4673-4683 renders filtered list live — same |

## Test quality
| test | check | action |
|------|-------|--------|
| (none) | — | Forward room picker is a widget requiring `BCChatView` with a full room list and backend. `_ForwardRoomPicker` is a private widget. No test gap can be filled without duplicating the filter logic. Re-investigated this pass: `_ForwardRoomPicker` (chat_view.dart:6775) itself is pure/data-driven (takes `List<BCRoom> rooms`, filters in `build()` with no backend calls) and would be cheap to test in isolation, but it is private and only reachable via `BCChatView._forwardEvent` (chat_view.dart:3421-3427), which reads `_backend.rooms` — `BareChatBackend().rooms` → `SyncUseCase._sync.rooms` → `RoomStore.rooms`, populated only by a real sync tick (`store.merge(...)`), with no `@visibleForTesting` seam to seed it directly (confirmed against `test/barechat/share_target_page_test.dart`'s own doc comment: "there's no DI seam to reach [BareChatBackend().rooms] hermetically", the same limitation this codebase already documents for an unrelated widget). `grep -rn "REQ-FIND-003" test/` -> no hits. |

## Duplicates
| a | b | identical in | action |
|---|---|-------------|--------|
| (none) | | | |

## ESCALATE
- (none)

## Notes

Correction (acceptance review): the clause statuses above were downgraded because their cited evidence was production source lines, not a test. Reading the implementation is how a requirement gets its audit verdict; it is not test coverage, and recording it as `TEST` reproduces inside these reports exactly the conflation the reconciliation exists to remove.

SUMMARY: REQ-FIND-003 clauses=2 test=0 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=2 unknown=0 annotated=0 fixed=0 added=0 deleted=0 dupes=0 escalations=0
