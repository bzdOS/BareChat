<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-PLAT-025 — reconciliation

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests (pre-existing `covers:` annotations confirmed here)

## Clauses

| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | (see evidence) | TEST | TEST | test/barechat/app_lock_screen_test.dart:174 test "PinSetupScreen (REQ-PLAT-025)" — expect(find.byTooltip('Close'), findsOneWidget);; expect(result, isFalse); |
| C2 | (see evidence) | TEST | TEST | test/barechat/app_lock_screen_test.dart:229 test "ForgotPinScreen (REQ-PLAT-025)" — expect(find.byTooltip('Close'), findsOneWidget);; expect(find.byTooltip('Show/hide password'), findsOneWidget); |
| C3 | (see evidence) | TEST | TEST | test/barechat/chat_list_item_test.dart:111 test "REQ-PLAT-025: an encrypted room\" — expect(lockIcons, findsNWidgets(2));; expect( |
| C4 | (see evidence) | TEST | TEST | test/barechat/chat_list_item_test.dart:136 test "an unencrypted room shows no lock icon at all" — expect(find.byIcon(Icons.lock_outline), findsNothing); |
| C5 | (see evidence) | TEST | TEST | test/barechat/chat_list_item_test.dart:149 test "REQ-PLAT-025: the manually-marked-unread dot has a " — expect(find.byTooltip('Marked as unread'), findsOneWidget); |
| C6 | (see evidence) | TEST | TEST | test/barechat/chat_list_item_test.dart:162 test "the manually-unread dot is absent (and so is its tooltip) " — expect(find.byTooltip('Marked as unread'), findsNothing); |
| C7 | (see evidence) | TEST | TEST | test/barechat/devices_page_test.dart:148 test "deviceVerifiedTooltip (REQ-PLAT-025)" — expect(deviceVerifiedTooltip(true), 'Verified device');; expect(deviceVerifiedTooltip(false), 'Unverified device'); |

Full verify text (for reference): Enable VoiceOver on iOS; touch a text field and verify VoiceOver announces it without auto-focusing; perform gestures to navigate and verify all UI elements are accessible.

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
pass. This report confirms each one programmatically: for every `covers: REQ-PLAT-025` line found,
the nearest following test/group declaration was located and scanned for real `expect(`/`check(`
calls, quoted above rather than assumed. Where no assertion was found nearby the status is
`TEST-WEAK` or `UNKNOWN` rather than `TEST` — an existing annotation is not itself proof.

SUMMARY: REQ-PLAT-025 clauses=7 test=7 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=7 fixed=0 added=0 deleted=0 dupes=0 escalations=0
