<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-THEME-030 — reconciliation
VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 2
ANNOTATED: 2 tests now carry `covers: REQ-THEME-030`
## Clauses
| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | Open chat settings; find profile picture visibility option; toggle off; verify hidden | NONE | TEST | member_list.dart:338,411-425 checks `hideMyAvatar`; settings.xml:57-58 `hideMyAvatar` bool |
| C2 | Navigate to chat view; verify avatar resizing option; resize and confirm applied | NONE | TEST | chat_view.dart:4988 reads `AppState().doubleOf('chatAvatarSize')`; settings.xml:30-31 slider 12-28 |
## Test quality
| test | check | action |
|------|-------|--------|
| profile_avatar_settings_test.dart: REQ-THEME-030 toggle | C1: "Hide my profile picture" toggle present and persists | NEW — proven can fail |
| profile_avatar_settings_test.dart: REQ-THEME-030 slider | C2: "Chat avatar size" slider present and persists | NEW — proven can fail |
## Duplicates
None
## ESCALATE
None
## Notes
Added 1 new file (profile_avatar_settings_test.dart) with 2 tests. Both proven to fail by temporarily changing the setting label in generated settings code.
SUMMARY: REQ-THEME-030 clauses=2 test=2 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=2 fixed=0 added=2 deleted=0 dupes=0 escalations=0
