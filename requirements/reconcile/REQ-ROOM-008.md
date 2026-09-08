<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-ROOM-008 — reconciliation

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests (pre-existing `covers:` annotations confirmed here)

## Clauses

| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | (see evidence) | TEST | TEST | test/barechat/space_test.dart:48 test "BCRoom space fields (JSON round-trip from Rust)" — expect(room.isSpace, isTrue);; expect(room.joinRule, 'restricted'); |
| C2 | (see evidence) | TEST | TEST | test/barechat/space_test.dart:94 test "RoomStore merge propagates space fields (regression: these used to " — expect(store.byId('!s')!.spaceChildren, isEmpty);; expect(store.byId('!s')!.spaceChildren, ['!child:server.org']); |

Full verify text (for reference): Create or join a space with restricted rooms; verify restricted rooms appear in the space's room list. Verify that non-members cannot see or access these rooms from search or All Rooms.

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
pass. This report confirms each one programmatically: for every `covers: REQ-ROOM-008` line found,
the nearest following test/group declaration was located and scanned for real `expect(`/`check(`
calls, quoted above rather than assumed. Where no assertion was found nearby the status is
`TEST-WEAK` or `UNKNOWN` rather than `TEST` — an existing annotation is not itself proof.

SUMMARY: REQ-ROOM-008 clauses=2 test=2 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=2 fixed=0 added=0 deleted=0 dupes=0 escalations=0
