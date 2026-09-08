<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-ROOM-007 — reconciliation

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests (pre-existing `covers:` annotations confirmed here)

## Clauses

| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | (see evidence) | TEST | TEST | test/barechat/chat_list_item_test.dart:68 test "REQ-ROOM-007: notificationCountOverride replaces the room\" — expect(find.text('9 unread'), findsOneWidget);; expect(find.text('2 unread'), findsNothing); |
| C2 | (see evidence) | TEST | TEST | test/barechat/space_test.dart:119 test "aggregatedNotificationCount (REQ-ROOM-007)" — expect(aggregatedNotificationCount(space, rooms), 6);; expect(aggregatedNotificationCount(outer, rooms), 1 + 1 + 5); |
| C3 | (see evidence) | TEST | TEST | test/barechat/space_test.dart:151 test "aggregatedHasUnread (REQ-ROOM-007)" — expect(aggregatedHasUnread(outer, [outer, inner, leaf]), isTrue);; expect(aggregatedHasUnread(space, [space, child]), isFalse); |
| C4 | (see evidence) | TEST | TEST | test/barechat/spaces_sidebar_test.dart:223 test "BCSpacesSidebar: unread aggregation (REQ-ROOM-007)" — expect(find.text('7'), findsOneWidget); |

Full verify text (for reference): Receive messages in space rooms while browsing other spaces; verify unread badge appears on the space. Open the space to mark messages as read; verify badge disappears. Unread count accurately reflects the number of unread messages.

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
pass. This report confirms each one programmatically: for every `covers: REQ-ROOM-007` line found,
the nearest following test/group declaration was located and scanned for real `expect(`/`check(`
calls, quoted above rather than assumed. Where no assertion was found nearby the status is
`TEST-WEAK` or `UNKNOWN` rather than `TEST` — an existing annotation is not itself proof.

SUMMARY: REQ-ROOM-007 clauses=4 test=4 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=4 fixed=0 added=0 deleted=0 dupes=0 escalations=0
