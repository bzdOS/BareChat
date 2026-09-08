<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-EMOJI-018 — reconciliation
VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests now carry `covers: REQ-EMOJI-018`

## Clauses
| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | Open emoji picker, select an emoji | TEST | TEST | chat_view.dart:2010-2027 `onSelected` calls `Navigator.pop(ctx)` first (closing picker) |
| C2 | Picker closes and returns focus to input field | TEST | TEST | emoji_picker_focus_test.dart:83-106 REQ-EMOJI-002 tests assert `BCEmojiPicker` is gone and composer focus is restored after selection |

## Test quality
| test | check | action |
|------|-------|--------|
| emoji_picker_focus_test: REQ-EMOJI-002: selecting an emoji still closes the picker and refocuses | Verifies picker is dismissed and focus returns to composer after selection | Pre-existing test in `test/barechat/emoji_picker_focus_test.dart` — directly covers REQ-EMOJI-018 C1-C2 |

## Duplicates
| a | b | identical in | action |
|---|---|-------------|--------|
| (none) | | | |

## ESCALATE
- (none)

## Notes
SUMMARY: REQ-EMOJI-018 clauses=2 test=2 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=1 fixed=0 added=0 deleted=0 dupes=0 escalations=0
