<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-PLAT-039 — reconciliation

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests (pre-existing `covers:` annotations confirmed here)

## Clauses

| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | (see evidence) | TEST | TEST | test/barechat/chat_input_test.dart:490 test "REQ-PLAT-039: touch target sizes" — expect(editSize.width, greaterThanOrEqualTo(minTarget.width));; expect(editSize.height, greaterThanOrEqualTo(minTarget.height)); |
| C2 | (see evidence) | TEST | TEST | test/barechat/message_bubble_test.dart:1516 test "REQ-PLAT-039: geolocation message action buttons meet the 48dp minimum" — expect(size.width, greaterThanOrEqualTo(48), reason: '$icon width');; expect(size.height, greaterThanOrEqualTo(48), reason: '$icon height'); |
| C3 | (see evidence) | TEST | TEST | test/barechat/fold_state_test.dart:25 test "REQ-PLAT-039: FoldSignal" — expect(FoldSignal.none.isBookPosture, isFalse);; expect( |
| C4 | (see evidence) | TEST | TEST | test/barechat/fold_state_test.dart:71 test "REQ-PLAT-039: FoldState" — expect(FoldState.current, FoldSignal.none);; expect(FoldState.current, FoldSignal.none); |
| C5 | (see evidence) | TEST | TEST | test/barechat/adaptive_chat_shell_test.dart:190 test "AdaptiveChatShell live fold-state override (REQ-PLAT-039)" — expect(find.byKey(const Key('sidebar-content')), findsOneWidget);; expect(find.byType(VerticalDivider), findsOneWidget); |
| C6 | (see evidence) | TEST | TEST | test/barechat/adaptive_chat_shell_test.dart:299 test "AdaptiveChatShell in-context collapse affordance (REQ-PLAT-039)" — expect(find.byKey(const Key('sidebar-content')), findsOneWidget);; expect(find.byKey(const Key('sidebar-content')), findsNothing); |

Full verify text (for reference): Open the app folded — verify a single-pane layout. Unfold — verify it switches to a layout using the extra width (e.g. list and chat panel side by side) and that the conversation list can be collapsed. Switch between folded and unfolded DPI configurations — verify text size and tap targets stay at or above the platform's minimum touch-target size in both states.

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
pass. This report confirms each one programmatically: for every `covers: REQ-PLAT-039` line found,
the nearest following test/group declaration was located and scanned for real `expect(`/`check(`
calls, quoted above rather than assumed. Where no assertion was found nearby the status is
`TEST-WEAK` or `UNKNOWN` rather than `TEST` — an existing annotation is not itself proof.

SUMMARY: REQ-PLAT-039 clauses=6 test=6 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=6 fixed=0 added=0 deleted=0 dupes=0 escalations=0
