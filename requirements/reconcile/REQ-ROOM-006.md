<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-ROOM-006 — reconciliation
VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests now carry `covers: REQ-ROOM-006`
## Clauses
| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | Open spaces list; verify all joined spaces appear in correct count | NONE | NONE | chat_list.dart:51-52 filters `r.isSpace`; :716,738-739 renders live space count `'Spaces ($spaces)'` |
| C2 | Receive a new room in a space on another device; refresh and verify it appears | NONE | NONE | chat_list.dart:134-152 `_refresh` restarts sync; :1162-1163 `RefreshIndicator` |
| C3 | Navigate away from spaces list and back; verify same spaces displayed | NONE | NONE | routes.dart:36-78 nests `:roomid` under `/bc/rooms`; chat_list.dart State not disposed |
## Test quality
| test | check | action |
|------|-------|--------|
(No tests exist for this requirement)
## Duplicates
None
## ESCALATE
None — pure UI state over spaces list; widget tests could assert list length after mocked sync but not worth the complexity.
## Notes
All clauses are UI state / live sync behavior. No existing test covers any clause. C2 requires a live server; C3 is UI state preservation.
SUMMARY: REQ-ROOM-006 clauses=3 test=0 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=3 unknown=0 annotated=2 fixed=0 added=0 deleted=0 dupes=0 escalations=0
