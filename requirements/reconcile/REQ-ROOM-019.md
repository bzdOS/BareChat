<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-ROOM-019 — reconciliation
VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests now carry `covers: REQ-ROOM-019`
## Clauses
| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | Clear/leave all chats and spaces; verify helpful message, not blank screen | TEST | TEST | chat_list_di_seam_test.dart:146-157 asserts "No rooms yet — join one from the directory" + buttons |
| C2 | Encounter error state; verify error message is clear and actionable | NONE | NONE | chat_list.dart:1024-1038 sync failure renders "Sync failed" + Retry button |
## Test quality
| test | check | action |
|------|-------|--------|
| chat_list_di_seam_test.dart:146 | C1: zero rooms renders empty state with message and buttons | Already covers C1 |
| chat_list_di_seam_test.dart:214 | C1: empty state survives backgrounding + rotation | Already covers C1 |
## Duplicates
None
## ESCALATE
None
## Notes
C1 is well-covered by chat_list_di_seam_test.dart. C2 (sync error state) has no test — would need backend failure mocking.
SUMMARY: REQ-ROOM-019 clauses=2 test=1 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=1 unknown=0 annotated=1 fixed=0 added=0 deleted=0 dupes=0 escalations=0
