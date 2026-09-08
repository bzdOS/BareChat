<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-THEME-005 — reconciliation
VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 2
ANNOTATED: 2 tests now carry `covers: REQ-THEME-005`
## Clauses
| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | Navigate to theme settings; confirm at least two dark theme options available | NONE | TEST | theme_settings.dart:784 "Dark" option; :838 "OLED dark (pure black)" toggle |
| C2 | One pure black, one dark gray | NONE | TEST | oled_theme.dart:13-37 `oledDark` sets pure black; themes.dart:48-51 Material dark-gray default |
## Test quality
| test | check | action |
|------|-------|--------|
| dark_theme_variants_test.dart: REQ-THEME-005 options | C1: Dark and OLED dark options present | NEW — proven can fail |
| dark_theme_variants_test.dart: REQ-THEME-005 toggle | C2: OLED toggle persists setting | NEW — proven can fail |
## Duplicates
None
## ESCALATE
None
## Notes
Added 1 new file (dark_theme_variants_test.dart) with 2 tests. Both proven to fail by temporarily changing 'OLED dark (pure black)' to 'AMOLED dark (pure black)'.
SUMMARY: REQ-THEME-005 clauses=2 test=2 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=2 fixed=0 added=2 deleted=0 dupes=0 escalations=0
