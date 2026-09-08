<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-ROOM-024 — reconciliation
VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests now carry `covers: REQ-ROOM-024`
## Clauses
| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | Receive messages in room; verify unread indicator appears | NONE | NONE | chat_list.dart:181-184 `_markAllRead` / 523-533 `_markAllReadButton` |
| C2 | Tap message to mark read; verify indicator disappears | TEST-WEAK | TEST-WEAK | chat_view_header_keyboard_test.dart:168-193 tests marked-unread pill toggle |
| C3 | Open same room on different device; verify read status synchronized | NONE | NONE | lib.rs:1080-1087 `barechat_mark_read` sends `m.fully_read` receipt |
| C4 | Sending message should update room read status | NONE | NONE | lib.rs:194,234 reads `fully_read_event_id()` |
## Test quality
| test | check | action |
|------|-------|--------|
| chat_view_header_keyboard_test.dart:168 | C2: marked-unread pill toggle | Existing — weak (UI only, doesn't test full mark-read flow) |
## Duplicates
None
## ESCALATE
None
## Notes
C2 is weakly covered by the header keyboard test. C1/C3/C4 require server interaction or are live sync behavior.
SUMMARY: REQ-ROOM-024 clauses=4 test=0 test-weak=1 e2e-tool=0 device-done=0 device-todo=0 none=3 unknown=0 annotated=2 fixed=0 added=0 deleted=0 dupes=0 escalations=0
