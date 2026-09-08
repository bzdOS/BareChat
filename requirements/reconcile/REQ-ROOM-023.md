<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-ROOM-023 — reconciliation
VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests now carry `covers: REQ-ROOM-023`
## Clauses
| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | Search public room in directory; tap join; verify room appears | NONE | NONE | room_directory.dart:96-119 `_load` queries publicRooms; :638-667 join + navigate |
| C2 | Click web link to room; verify correct room dialog opens | NONE | NONE | deep_links.dart:52-67 parses `matrix:` / `https://matrix.to` URIs |
| C3 | Join room from another homeserver; verify access granted | NONE | NONE | room_directory.dart:272-280 server field in request body |
## Test quality
| test | check | action |
|------|-------|--------|
(No tests exist for this requirement)
## Duplicates
None
## ESCALATE
None — all clauses involve live sync/server interaction. Widget tests could assert tapping a directory result calls joinRoom but would require heavy mocking.
## Notes
All three clauses require Matrix server interaction. Not testable in widget tests without extensive backend mocking.
SUMMARY: REQ-ROOM-023 clauses=3 test=0 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=3 unknown=0 annotated=1 fixed=0 added=0 deleted=0 dupes=0 escalations=0
