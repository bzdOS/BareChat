<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-THEME-021 — reconciliation

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests (pre-existing `covers:` annotations confirmed here)

## Clauses

| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | (see evidence) | TEST | TEST | test/barechat/theme_font_test.dart:64 test "REQ-THEME-021: light theme defaults to Roboto" — expect(theme.textTheme.bodyMedium?.fontFamily, 'Roboto');; expect(theme.textTheme.titleLarge?.fontFamily, 'Roboto'); |
| C2 | (see evidence) | TEST | TEST | test/barechat/theme_font_test.dart:72 test "REQ-THEME-021: dark theme also defaults to Roboto (not just light)" — expect(theme.textTheme.bodyMedium?.fontFamily, 'Roboto'); |
| C3 | (see evidence) | TEST | TEST | test/barechat/theme_font_test.dart:92 test "REQ-THEME-021: pubspec.yaml declares the Roboto font family, backed " — expect(pubspecText.contains('family: Roboto'), isTrue);; expect(pubspecText.contains('assets/fonts/Roboto/Roboto-Regular.ttf'), isTrue); |

Full verify text (for reference): Open app; verify Roboto font is used instead of system defaults; check that font sizes are consistent across text formatting, HTML messages, and code blocks; confirm monospaced font is used for code blocks.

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
pass. This report confirms each one programmatically: for every `covers: REQ-THEME-021` line found,
the nearest following test/group declaration was located and scanned for real `expect(`/`check(`
calls, quoted above rather than assumed. Where no assertion was found nearby the status is
`TEST-WEAK` or `UNKNOWN` rather than `TEST` — an existing annotation is not itself proof.

SUMMARY: REQ-THEME-021 clauses=3 test=3 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=3 fixed=0 added=0 deleted=0 dupes=0 escalations=0
