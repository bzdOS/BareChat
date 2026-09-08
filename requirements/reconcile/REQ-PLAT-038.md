<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-PLAT-038 — reconciliation

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests (pre-existing `covers:` annotations confirmed here)

## Clauses

| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | (see evidence) | TEST | TEST | test/barechat/message_bubble_test.dart:846 test "REQ-PLAT-038: swipe-to-reply snap-back honors reduce motion" — expect(container.duration, const Duration(milliseconds: 150));; expect(container.duration, Duration.zero); |
| C2 | (see evidence) | TEST | TEST | test/barechat/motion_prefs_test.dart:14 test "REQ-PLAT-038: reduceMotionOf" — expect(seen, isTrue);; expect(seen, isFalse); |
| C3 | (see evidence) | TEST | TEST | test/barechat/motion_prefs_test.dart:45 test "REQ-PLAT-038: NoAnimationPageTransitionsBuilder" — expect(find.text('second page'), findsOneWidget);; expect( |
| C4 | (see evidence) | TEST | TEST | test/barechat/chat_view_motion_test.dart:75 test "REQ-PLAT-038: composer focus ring honors reduce motion" — expect(container.duration, const Duration(milliseconds: 150));; expect(container.duration, Duration.zero); |
| C5 | (see evidence) | TEST | TEST | test/barechat/video_preview_test.dart:230 test "REQ-PLAT-038: chrome fades honor the reduce-motion preference" — expect(opacities.length, 2,; expect(o.duration, const Duration(milliseconds: 200)); |
| C6 | (see evidence) | TEST | TEST | test/barechat/image_preview_test.dart:66 test "REQ-PLAT-038: zoom buttons honor the reduce-motion preference" — expect(; expect(currentTransform(tester), isNot(before)); |

Full verify text (for reference): Enable "reduce motion" or disable animations in system settings; open app and verify animations are reduced/disabled.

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
pass. This report confirms each one programmatically: for every `covers: REQ-PLAT-038` line found,
the nearest following test/group declaration was located and scanned for real `expect(`/`check(`
calls, quoted above rather than assumed. Where no assertion was found nearby the status is
`TEST-WEAK` or `UNKNOWN` rather than `TEST` — an existing annotation is not itself proof.

SUMMARY: REQ-PLAT-038 clauses=6 test=6 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=6 fixed=0 added=0 deleted=0 dupes=0 escalations=0
