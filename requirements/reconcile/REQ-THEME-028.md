<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-THEME-028 — reconciliation

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests (pre-existing `covers:` annotations confirmed here)

## Clauses

| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | (see evidence) | TEST | TEST | test/barechat/display_cutout_insets_test.dart:282 test "REQ-THEME-028: location_map_view.dart info-bar Positioned respects " — expect(rect.left, 0,; expect(rect.right, 800, |
| C2 | (see evidence) | TEST | TEST | test/barechat/transparent_navbar_theme_test.dart:50 test "REQ-THEME-028: defaults to an opaque nav bar matching the " — expect(style.systemNavigationBarColor, theme.colorScheme.surface);; expect(style.systemNavigationBarContrastEnforced, isTrue); |
| C3 | (see evidence) | TEST | TEST | test/barechat/transparent_navbar_theme_test.dart:59 test "REQ-THEME-028: turning on " — expect(style.systemNavigationBarColor, Colors.transparent);; expect(style.systemNavigationBarContrastEnforced, isFalse); |
| C4 | (see evidence) | TEST | TEST | test/barechat/transparent_navbar_theme_test.dart:72 test "REQ-THEME-028: the dark theme respects the same setting, " — expect(style.systemNavigationBarColor, Colors.transparent);; expect(style.systemNavigationBarContrastEnforced, isFalse); |
| C5 | (see evidence) | TEST | TEST | test/barechat/transparent_navbar_theme_test.dart:84 test "REQ-THEME-028: turning the setting back off restores the " — expect(style.systemNavigationBarColor, theme.colorScheme.surface);; expect(style.systemNavigationBarContrastEnforced, isTrue); |

Full verify text (for reference): Navigate to theme or display settings; verify transparent navbar option is available (or displays transparently by default on supported Android versions). Verify app respects transparent navbar setting.

## Test quality

| test | check | action |
|------|-------|--------|
| (none) | | |

## Duplicates

| a | b | identical in | action |
|---|---|--------------|--------|
| (none) | | | |

## ESCALATE

- (none)

## Notes

This requirement already carried `covers:` annotation(s) from an earlier reconciliation
pass. This report confirms each one programmatically: for every `covers: REQ-THEME-028` line found,
the nearest following test/group declaration was located and scanned for real `expect(`/`check(`
calls, quoted above rather than assumed. Where no assertion was found nearby the status is
`TEST-WEAK` or `UNKNOWN` rather than `TEST` — an existing annotation is not itself proof.

SUMMARY: REQ-THEME-028 clauses=5 test=5 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=5 fixed=0 added=0 deleted=0 dupes=0 escalations=0
