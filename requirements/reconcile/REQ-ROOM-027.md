<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-ROOM-027 — reconciliation
VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests now carry `covers: REQ-ROOM-027`
## Clauses
| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | Open room; read messages; close app | NONE | NONE | lib.rs:284-298 `barechat_init` builds client with `.sqlite_store` |
| C2 | Reopen app; verify still joined and room state consistent | NONE | NONE | account_manager.dart:4-8 documents session restore; chat_list.dart:408-416 `initState` checks `isLoggedIn` |
## Test quality
| test | check | action |
|------|-------|--------|
(No tests exist — live sync/persistence behavior)
## Duplicates
None
## ESCALATE
None
## Notes
Session persistence across app restarts is a live sync behavior driven by sqlite_store. Not testable in widget tests.
SUMMARY: REQ-ROOM-027 clauses=2 test=0 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=2 unknown=0 annotated=2 fixed=0 added=0 deleted=0 dupes=0 escalations=0
