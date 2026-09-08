<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-EMOJI-014 — reconciliation

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests (pre-existing `covers:` annotations confirmed here)

## Clauses

| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | (see evidence) | TEST | TEST | test/barechat/message_bubble_test.dart:1538 test "REQ-EMOJI-014: Save sticker" — expect(find.text('Save sticker'), findsOneWidget);; expect(AppState().savedStickers, ['mxc://example.org/parrot']); |
| C2 | (see evidence) | TEST | TEST | test/barechat/app_state_test.dart:125 test "savedStickers (REQ-EMOJI-014)" — expect(AppState().savedStickers, isEmpty);; expect(state.savedStickers, ['mxc://example.org/two', 'mxc://example.org/one']); |

Full verify text (for reference): Receive a sticker in a message, save it via context menu; it appears in a "Saved Stickers" section in the sticker picker.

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
pass. This report confirms each one programmatically: for every `covers: REQ-EMOJI-014` line found,
the nearest following test/group declaration was located and scanned for real `expect(`/`check(`
calls, quoted above rather than assumed. Where no assertion was found nearby the status is
`TEST-WEAK` or `UNKNOWN` rather than `TEST` — an existing annotation is not itself proof.

SUMMARY: REQ-EMOJI-014 clauses=2 test=2 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=2 fixed=0 added=0 deleted=0 dupes=0 escalations=0
