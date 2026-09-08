<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-EMOJI-002 — reconciliation

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests (pre-existing `covers:` annotations confirmed here)

## Clauses

| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | (see evidence) | TEST | TEST | test/barechat/emoji_picker_focus_test.dart:62 test "REQ-EMOJI-002: ESC closes the picker and returns focus to the composer" — expect(composerFocus.hasFocus, isTrue);; expect(find.byType(BCEmojiPicker), findsOneWidget); |
| C2 | (see evidence) | TEST | TEST | test/barechat/emoji_picker_focus_test.dart:85 test "REQ-EMOJI-002: selecting an emoji still closes the picker and refocuses (regression check)" — expect(find.byType(BCEmojiPicker), findsNothing);; expect(state.lastSelected, '🔥'); |
| C3 | (see evidence) | TEST | TEST | test/barechat/emoji_picker_focus_test.dart:105 test "REQ-EMOJI-002: tapping outside the sheet to dismiss also returns focus" — expect(find.byType(BCEmojiPicker), findsOneWidget);; expect(find.byType(BCEmojiPicker), findsNothing); |

Full verify text (for reference): Open emoji picker, press arrow keys to move through emoji, press Enter to select, press ESC; picker closes and focus returns to message input.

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
pass. This report confirms each one programmatically: for every `covers: REQ-EMOJI-002` line found,
the nearest following test/group declaration was located and scanned for real `expect(`/`check(`
calls, quoted above rather than assumed. Where no assertion was found nearby the status is
`TEST-WEAK` or `UNKNOWN` rather than `TEST` — an existing annotation is not itself proof.

SUMMARY: REQ-EMOJI-002 clauses=3 test=3 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=3 fixed=0 added=0 deleted=0 dupes=0 escalations=0
