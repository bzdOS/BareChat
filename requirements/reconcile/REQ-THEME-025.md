<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-THEME-025 — reconciliation

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests (pre-existing `covers:` annotations confirmed here)

## Clauses

| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | (see evidence) | TEST | TEST | test/barechat/theme_file_ui_test.dart:118 test "REQ-THEME-025: " — expect(find.textContaining('Theme exported to'), findsOneWidget);; expect(written, hasLength(1), reason: 'expected exactly one exported theme file'); |
| C2 | (see evidence) | TEST | TEST | test/barechat/theme_file_ui_test.dart:152 test "REQ-THEME-025: " — expect(find.text('Theme imported'), findsOneWidget);; expect(prefs.getBool('oledMode'), isTrue); |
| C3 | (see evidence) | TEST | TEST | test/barechat/theme_file_ui_test.dart:189 test "REQ-THEME-025: importing a corrupt file shows an error and " — expect(find.textContaining('Not a valid BareChat theme file'), findsOneWidget);; expect(prefs.getBool('oledMode'), isNull, reason: 'nothing should have been persisted'); |

Full verify text (for reference): Navigate to theme settings; verify option to change appearance via custom theme file is available. Check theme selection screen shows multiple theme variants/sub-themes available for selection.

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
pass. This report confirms each one programmatically: for every `covers: REQ-THEME-025` line found,
the nearest following test/group declaration was located and scanned for real `expect(`/`check(`
calls, quoted above rather than assumed. Where no assertion was found nearby the status is
`TEST-WEAK` or `UNKNOWN` rather than `TEST` — an existing annotation is not itself proof.

SUMMARY: REQ-THEME-025 clauses=3 test=3 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=3 fixed=0 added=0 deleted=0 dupes=0 escalations=0
