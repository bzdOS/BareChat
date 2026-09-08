<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-ROOM-022 — reconciliation
VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 2
ANNOTATED: 2 tests now carry `covers: REQ-ROOM-022`
## Clauses
| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | Click collapse button on spaces sidebar; verify it collapses | NONE | TEST | chat_list.dart:1995-2004 collapse button; :2059-2070 collapsed placeholder |
| C2 | Click expand; verify it reopens | NONE | TEST | chat_list.dart:2059-2072 expand restores `_roomListSlivers` |
| C3 | Verify collapse works with empty spaces list and reopens correctly | NONE | TEST | chat_list.dart:1354-1381 unconditional collapse header; :1425-1434 placeholder replaces list |
## Test quality
| test | check | action |
|------|-------|--------|
| chat_list_di_seam_test.dart: REQ-ROOM-022 collapse/expand | C1+C2+C3: collapse shows placeholder, expand restores, works empty | NEW — proven can fail |
| chat_list_di_seam_test.dart: REQ-ROOM-022 collapse empty | C3: empty spaces list collapse/expand | NEW — proven can fail |
## Duplicates
None
## ESCALATE
None
## Notes
Added 2 tests to existing chat_list_di_seam_test.dart. Both proven to fail by temporarily changing 'Collapse spaces' to 'Collapse rooms' in production code.
SUMMARY: REQ-ROOM-022 clauses=3 test=3 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=1 fixed=0 added=2 deleted=0 dupes=0 escalations=0
