<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-THEME-032 — reconciliation
VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests now carry `covers: REQ-THEME-032`
## Clauses
| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | Open room options menu; verify "Leave room" icon depicts leaving (door/exit arrow) | NONE | NONE | chat_view.dart:3602 `Icons.exit_to_app` on Leave Room menu item |
## Test quality
| test | check | action |
|------|-------|--------|
(No tests exist — visual icon verification)
## Duplicates
None
## ESCALATE
None
## Notes
Icon matching is a visual check. The code clearly uses `Icons.exit_to_app` which depicts a door/exit arrow. Not worth a widget test.
SUMMARY: REQ-THEME-032 clauses=1 test=0 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=1 unknown=0 annotated=1 fixed=0 added=0 deleted=0 dupes=0 escalations=0
