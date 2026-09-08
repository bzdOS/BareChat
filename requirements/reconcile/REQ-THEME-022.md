<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-THEME-022 — reconciliation

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests (pre-existing `covers:` annotations confirmed here)

## Clauses

| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | (see evidence) | TEST | TEST | test/barechat/badge_and_date_scaling_test.dart:92 test "REQ-THEME-022: unread badge scales on a wide/desktop-scale window" — expect(text.style?.fontSize, 12);; expect(text.style?.fontSize, 14); |
| C2 | (see evidence) | TEST | TEST | test/barechat/badge_and_date_scaling_test.dart:124 test "REQ-THEME-022: day-divider (" — expect(tester.widget<Text>(find.byKey(const ValueKey('day_divider_text'))).style?.fontSize, 11);; expect(tester.widget<Icon>(find.byKey(const ValueKey('day_divider_icon'))).size, 12); |

Full verify text (for reference): Test on 4K display; verify text is legible (minimum 12pt equivalent), and UI elements are visible without requiring zoom. Test on large desktop monitors; verify badge sizing and floating date marks are proportional and visible. Test on mobile; verify elements are not oversized. Verify unread badge sizing is consistent and readable across all display sizes. Open display/appearance settings, select a denser message spacing option, and return to a chat; verify the vertical padding between consecutive messages is visibly reduced and more messages are visible in the same screen height.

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
pass. This report confirms each one programmatically: for every `covers: REQ-THEME-022` line found,
the nearest following test/group declaration was located and scanned for real `expect(`/`check(`
calls, quoted above rather than assumed. Where no assertion was found nearby the status is
`TEST-WEAK` or `UNKNOWN` rather than `TEST` — an existing annotation is not itself proof.

SUMMARY: REQ-THEME-022 clauses=2 test=2 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=2 fixed=0 added=0 deleted=0 dupes=0 escalations=0
