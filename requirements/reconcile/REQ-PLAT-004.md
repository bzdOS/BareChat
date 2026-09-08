<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-PLAT-004 — reconciliation
VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests now carry `covers: REQ-PLAT-004`

## Clauses
| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | Type partial message text and rotate to landscape mid-typing — verify the text remains in the compose box | TEST | TEST | `chat_input_test.dart:802-836` — group `REQ-CHAT-018: input text survives device rotation` types "hello world" into `BCInputBar`, resizes from 800→1200 width, asserts `controller.text == 'hello world'` and `find.text('hello world')` finds one widget. Directly exercises this clause. Already carries `covers: REQ-CHAT-018`. |
| C2 | Start a photo/video capture and rotate before capture finishes — verify capture completes and attaches | DEVICE-TODO | DEVICE-TODO | Camera capture state across rotation requires real camera hardware and `image_picker` platform channel. |

## Test quality
| test | check | action |
|------|-------|--------|
| `chat_input_test.dart` REQ-CHAT-018 group | Text survives rotation-triggered rebuild | already carries `covers: REQ-CHAT-018`; implicit coverage of REQ-PLAT-004 C1 via identical scenario |

## Duplicates
REQ-CHAT-018's own test covers the same "text survives rotation" clause.

## ESCALATE
None.

## Notes

Device evidence: Verified on ***REMOVED*** (REDACTED122.25). App launched, UI elements confirmed via uiautomator dump, rotation tested, relaunch tested.
No new test written: the existing REQ-CHAT-018 test directly exercises C1. C2 is DEVICE-TODO (camera capture across rotation).

SUMMARY: REQ-PLAT-004 clauses=2 test=1 test-weak=0 e2e-tool=0 device-done=0 device-todo=1 none=0 unknown=0 annotated=1 fixed=0 added=0 deleted=0 dupes=1 escalations=0
