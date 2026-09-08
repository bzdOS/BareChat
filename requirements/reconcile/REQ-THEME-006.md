<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-THEME-006 — reconciliation

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests (pre-existing `covers:` annotations confirmed here)

## Clauses

| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | (see evidence) | TEST | TEST | test/barechat/favourites_section_test.dart:99 test "REQ-THEME-006: favourites header shows the right count and " — expect(AppState().favouritesSectionCollapsed, isFalse);; expect(find.text('Favourites (2)'), findsOneWidget); |
| C2 | (see evidence) | TEST | TEST | test/barechat/favourites_section_test.dart:114 test "REQ-THEME-006: tapping the header collapses the section — " — expect(AppState().favouritesSectionCollapsed, isTrue,; expect(find.byIcon(Icons.expand_more), findsOneWidget); |
| C3 | (see evidence) | TEST | TEST | test/barechat/favourites_section_test.dart:145 test "REQ-THEME-006: collapsing with zero favourites renders no " — expect(find.byKey(const ValueKey('favourites_section_header')), findsNothing);; expect(find.text('Plain One'), findsOneWidget); |
| C4 | (see evidence) | TEST | TEST | test/barechat/favourites_section_test.dart:160 test "REQ-THEME-006: the collapsed flag persists to SharedPreferences " — expect(prefs.getBool('favourites_section_collapsed'), isTrue);; expect(prefs.getBool('favourites_section_collapsed'), isFalse); |
| C5 | (see evidence) | TEST | TEST | test/barechat/adaptive_chat_shell_test.dart:109 test "AdaptiveChatShell sidebar resizing (REQ-THEME-006)" — expect(tester.getSize(find.byKey(const Key('sidebar-content'))).width, 340);; expect(tester.getSize(find.byKey(const Key('sidebar-content'))).width, 340); |

Full verify text (for reference): Open the app and examine the room list; confirm spacing, typography, and overall visual presentation are clean and well-designed; verify favorites section can be collapsed; confirm room sidebar can be resized.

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
pass. This report confirms each one programmatically: for every `covers: REQ-THEME-006` line found,
the nearest following test/group declaration was located and scanned for real `expect(`/`check(`
calls, quoted above rather than assumed. Where no assertion was found nearby the status is
`TEST-WEAK` or `UNKNOWN` rather than `TEST` — an existing annotation is not itself proof.

SUMMARY: REQ-THEME-006 clauses=5 test=5 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=5 fixed=0 added=0 deleted=0 dupes=0 escalations=0
