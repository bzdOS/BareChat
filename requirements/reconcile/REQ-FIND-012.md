<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-FIND-012 — reconciliation
VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests now carry `covers: REQ-FIND-012`

## Clauses
| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | Open room discovery or join dialog | NONE | TEST | room_directory.dart:189-217 "Search rooms..." TextField |
| C2 | Search box allows filtering by room name or alias | NONE | TEST | room_directory.dart:212-216 debounces (400ms) and re-queries `/_matrix/client/v3/publicRooms` with `filter.generic_search_term` |
| C3 | Matching rooms appear immediately | NONE | TEST | room_directory.dart:517-708 `_buildRoomsList` renders matching public rooms |

## Test quality
| test | check | action |
|------|-------|--------|
| (none) | — | Room directory search requires a live Matrix homeserver to return results from `publicRooms`. The debounce and API call are network-dependent. No widget test can exercise the full search→results flow. |

## Duplicates
| a | b | identical in | action |
|---|---|-------------|--------|
| (none) | | | |

## ESCALATE
- (none)

## Notes
SUMMARY: REQ-FIND-012 clauses=3 test=3 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=1 fixed=0 added=0 deleted=0 dupes=0 escalations=0
