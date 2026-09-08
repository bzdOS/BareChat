<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-ROOM-012 — reconciliation

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests (pre-existing `covers:` annotations confirmed here)

## Clauses

| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | (see evidence) | TEST | TEST | test/barechat/chat_view_mention_room_space_test.dart:93 test "buildMentionSuggestions (REQ-ROOM-012)" — expect(results, hasLength(3));; expect(results[0].kind, MentionSuggestionKind.person); |
| C2 | (see evidence) | TEST | TEST | test/barechat/chat_view_mention_room_space_test.dart:147 test "applyMentionSuggestion (REQ-ROOM-012)" — expect(result, isNotNull);; expect(result!.text, 'hey @Alice '); |
| C3 | (see evidence) | TEST | TEST | test/barechat/chat_view_mention_room_space_test.dart:209 test "mention suggestion list widget (REQ-ROOM-012)" — expect(results, hasLength(3), reason: 'sanity check on the fixture before asserting on the widget tree');; expect(find.text('General Bot'), findsOneWidget); |

Full verify text (for reference): Type @ in message to trigger mention autocomplete; verify suggestions show whether item is a room or space. In dialogs and lists, verify spaces and rooms are visually distinguished. Verify distinction works in both light and dark themes.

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
pass. This report confirms each one programmatically: for every `covers: REQ-ROOM-012` line found,
the nearest following test/group declaration was located and scanned for real `expect(`/`check(`
calls, quoted above rather than assumed. Where no assertion was found nearby the status is
`TEST-WEAK` or `UNKNOWN` rather than `TEST` — an existing annotation is not itself proof.

SUMMARY: REQ-ROOM-012 clauses=3 test=3 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=3 fixed=0 added=0 deleted=0 dupes=0 escalations=0
