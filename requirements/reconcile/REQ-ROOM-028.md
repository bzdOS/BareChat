<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-ROOM-028 — reconciliation

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests (pre-existing `covers:` annotations confirmed here)

## Clauses

| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | (see evidence) | TEST | TEST | test/barechat/chat_list_item_test.dart:87 test "REQ-ROOM-028: folder chip renders the assigned folder name" — expect(find.text('Work'), findsOneWidget); |
| C2 | (see evidence) | TEST | TEST | test/barechat/chat_list_item_test.dart:99 test "no folder chip when the room is not in one" — expect(find.byIcon(Icons.folder), findsNothing); |
| C3 | (see evidence) | TEST | TEST | test/barechat/app_state_test.dart:325 test "roomListFilter defaults to " — expect(state.roomListFilter, 'all');; expect(state.roomListFilter, 'direct'); |

Full verify text (for reference): Toggle filter to show only Direct Chats or only Groups; verify list updates to display only the selected category. Create folder; add rooms to folder; verify folder appears in list and persists after app restart. Verify the Direct Chats and Groups separation persists as configured after app launch.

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
pass. This report confirms each one programmatically: for every `covers: REQ-ROOM-028` line found,
the nearest following test/group declaration was located and scanned for real `expect(`/`check(`
calls, quoted above rather than assumed. Where no assertion was found nearby the status is
`TEST-WEAK` or `UNKNOWN` rather than `TEST` — an existing annotation is not itself proof.

SUMMARY: REQ-ROOM-028 clauses=3 test=3 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=3 fixed=0 added=0 deleted=0 dupes=0 escalations=0
