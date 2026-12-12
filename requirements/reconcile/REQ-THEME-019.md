<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-THEME-019 — reconciliation

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests (pre-existing `covers:` annotations confirmed here)

## Clauses

| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | (see evidence) | TEST | TEST | test/barechat/room_settings_keyboard_test.dart:97 test "REQ-THEME-019: real BCRoomSettings — avatar tap-to-change" — expect(tester.takeException(), isNull);; expect(avatarTarget, findsOneWidget); |
| C2 | (see evidence) | TEST | TEST | test/barechat/room_settings_keyboard_test.dart:147 test "REQ-THEME-019: room-alias-copy nested in the " — expect(aliasTarget, findsOneWidget);; expect(reached, isTrue, |
| C3 | (see evidence) | TEST | TEST | test/barechat/room_settings_keyboard_test.dart:219 test "REQ-THEME-019: members-summary row → member list (room_settings.dart ~:1230)" — expect(target, findsOneWidget);; expect(reached, isTrue, |
| C4 | (see evidence) | TEST | TEST | test/barechat/chat_view_header_keyboard_test.dart:145 test "REQ-THEME-019: real BCChatView — " — expect(mutedPill, findsOneWidget);; expect(reached, isTrue, |
| C5 | (see evidence) | TEST | TEST | test/barechat/chat_view_header_keyboard_test.dart:227 test "REQ-THEME-019: empty-room " — expect(await tabUntilFocusedWithin(tester, target), isTrue,; expect(opened, 1); |
| C6 | (see evidence) | TEST | TEST | test/barechat/chat_view_header_keyboard_test.dart:246 test "REQ-THEME-019: room name/settings (chat_view.dart ~:4339)" — expect(target, findsOneWidget);; expect(await tabUntilFocusedWithin(tester, target), isTrue, |
| C7 | (see evidence) | TEST | TEST | test/barechat/chat_view_header_keyboard_test.dart:271 test "REQ-THEME-019: mention-count pill (chat_view.dart ~:4401)" — expect(await tabUntilFocusedWithin(tester, target), isTrue);; expect(searched, 1); |
| C8 | (see evidence) | TEST | TEST | test/barechat/chat_view_header_keyboard_test.dart:289 test "REQ-THEME-019: room alias copy (chat_view.dart ~:4574)" — expect(await tabUntilFocusedWithin(tester, target), isTrue);; expect(copied, 1); |
| C9 | (see evidence) | TEST | TEST | test/barechat/chat_view_header_keyboard_test.dart:307 test "REQ-THEME-019: room topic tap (chat_view.dart ~:4614)" — expect(await tabUntilFocusedWithin(tester, target), isTrue);; expect(shown, 1); |
| C10 | (see evidence) | TEST | TEST | test/barechat/chat_view_header_keyboard_test.dart:325 test "REQ-THEME-019: media-summary jump (chat_view.dart ~:4631)" — expect(await tabUntilFocusedWithin(tester, target), isTrue);; expect(jumped, 1); |
| C11 | (see evidence) | TEST | TEST | test/barechat/chat_view_header_keyboard_test.dart:343 test "REQ-THEME-019: top-senders summary jump (chat_view.dart ~:4660)" — expect(await tabUntilFocusedWithin(tester, target), isTrue);; expect(jumped, 1); |
| C12 | (see evidence) | TEST | TEST | test/barechat/chat_view_header_keyboard_test.dart:361 test "REQ-THEME-019: reactions summary jump (chat_view.dart ~:4679)" — expect(await tabUntilFocusedWithin(tester, target), isTrue);; expect(jumped, 1); |
| C13 | (see evidence) | TEST | TEST | test/barechat/chat_view_header_keyboard_test.dart:379 test "REQ-THEME-019: leading avatar → room settings (chat_view.dart ~:4740)" — expect(await tabUntilFocusedWithin(tester, target), isTrue);; expect(opened, 1); |
| C14 | (see evidence) | TEST | TEST | test/barechat/chat_view_header_keyboard_test.dart:399 test "REQ-THEME-019: read-marker divider tap (chat_view.dart ~:5663)" — expect(await tabUntilFocusedWithin(tester, target), isTrue);; expect(jumped, 1); |
| C15 | (see evidence) | TEST | TEST | test/barechat/chat_view_header_keyboard_test.dart:417 test "REQ-THEME-019: export-chat link (chat_view.dart ~:6108)" — expect(await tabUntilFocusedWithin(tester, target), isTrue);; expect(exported, 1); |
| C16 | (see evidence) | TEST | TEST | test/barechat/chat_view_header_keyboard_test.dart:435 test "REQ-THEME-019: newer-room-hint link (chat_view.dart ~:6127)" — expect(await tabUntilFocusedWithin(tester, target), isTrue);; expect(opened, 1); |
| C17 | (see evidence) | TEST | TEST | test/barechat/focus_visibility_test.dart:569 test "REQ-THEME-019/focus-visible: room settings avatar-tap-to-change" — expect(tester.takeException(), isNull); |
| C18 | (see evidence) | TEST | TEST | test/barechat/message_bubble_keyboard_test.dart:155 test "REQ-THEME-019: sender avatar (view profile)" — expect(avatarArea, findsOneWidget);; expect( |
| C19 | (see evidence) | TEST | TEST | test/barechat/message_bubble_keyboard_test.dart:180 test "REQ-THEME-019: footer timestamp (tap to reveal send time/id)" — expect(timestampArea, findsOneWidget);; expect(reached, isTrue); |
| C20 | (see evidence) | TEST | TEST | test/barechat/message_bubble_keyboard_test.dart:201 test "REQ-THEME-019: copy message ID / copy permalink icons" — expect(copyIdArea, findsOneWidget);; expect(await tabUntilFocusedWithin(tester, copyIdArea), isTrue); |
| C21 | (see evidence) | TEST | TEST | test/barechat/message_bubble_keyboard_test.dart:225 test "REQ-THEME-019: retry-on-error status icon" — expect(retryArea, findsOneWidget);; expect(await tabUntilFocusedWithin(tester, retryArea), isTrue); |
| C22 | (see evidence) | TEST | TEST | test/barechat/message_bubble_keyboard_test.dart:245 test "REQ-THEME-019: " — expect(viewSourceArea, findsOneWidget);; expect(await tabUntilFocusedWithin(tester, viewSourceArea), isTrue); |
| C23 | (see evidence) | TEST | TEST | test/barechat/message_bubble_keyboard_test.dart:262 test "REQ-THEME-019: @mention pill (tap to copy)" — expect(pill, findsOneWidget);; expect(await tabUntilFocusedWithin(tester, pill), isTrue, |
| C24 | (see evidence) | TEST | TEST | test/barechat/message_bubble_keyboard_test.dart:286 test "REQ-THEME-019: a bare link in message text" — expect(link, findsOneWidget);; expect(await tabUntilFocusedWithin(tester, link), isTrue, |
| C25 | (see evidence) | TEST | TEST | test/barechat/message_bubble_keyboard_test.dart:315 test "REQ-THEME-019: per-message reaction chip" — expect(chip, findsOneWidget);; expect( |
| C26 | (see evidence) | TEST | TEST | test/barechat/message_bubble_keyboard_test.dart:352 test "REQ-THEME-019: " — expect(moreChip, findsOneWidget);; expect(await tabUntilFocusedWithin(tester, moreChip), isTrue); |
| C27 | (see evidence) | TEST | TEST | test/barechat/message_bubble_keyboard_test.dart:383 test "REQ-THEME-019: sticker name caption" — expect(caption, findsOneWidget);; expect(await tabUntilFocusedWithin(tester, caption), isTrue); |
| C28 | (see evidence) | TEST | TEST | test/barechat/message_bubble_keyboard_test.dart:408 test "REQ-THEME-019: audio filename caption" — expect(caption, findsOneWidget);; expect(await tabUntilFocusedWithin(tester, caption), isTrue); |
| C29 | (see evidence) | TEST | TEST | test/barechat/message_bubble_keyboard_test.dart:434 test "REQ-THEME-019: spoiler reveal" — expect(spoiler, findsOneWidget);; expect(await tabUntilFocusedWithin(tester, spoiler), isTrue, |
| C30 | (see evidence) | TEST | TEST | test/barechat/message_bubble_keyboard_test.dart:468 test "REQ-THEME-019: image thumbnail (view full image)" — expect(imageArea, findsOneWidget);; expect(await tabUntilFocusedWithin(tester, imageArea), isTrue); |
| C31 | (see evidence) | TEST | TEST | test/barechat/message_bubble_keyboard_test.dart:518 test "REQ-THEME-019: video thumbnail (open video)" — expect(videoArea, findsOneWidget);; expect(await tabUntilFocusedWithin(tester, videoArea), isTrue); |
| C32 | (see evidence) | TEST | TEST | test/barechat/message_bubble_keyboard_test.dart:553 test "REQ-THEME-019: hover-select checkbox (desktop/mouse)" — expect(find.byIcon(Icons.radio_button_unchecked), findsNothing);; expect(find.byIcon(Icons.radio_button_unchecked), findsOneWidget); |
| C33 | (see evidence) | TEST | TEST | test/barechat/emoji_picker_grid_keyboard_test.dart:65 test "REQ-THEME-019: arrow-left/up move the highlight back, still Enter-activatable" — expect(picked, '❤️', |
| C34 | (see evidence) | TEST | TEST | test/barechat/keyboard_a11y_part4_test.dart:158 test "REQ-THEME-019: real StoryViewerScreen — reply affordance" — expect(target, findsOneWidget);; expect(reached, isTrue, |
| C35 | (see evidence) | TEST | TEST | test/barechat/keyboard_a11y_part4_test.dart:212 test "REQ-THEME-019: real StoriesBar — avatar tap-to-open" — expect(target, findsOneWidget);; expect(reached, isTrue, |
| C36 | (see evidence) | TEST | TEST | test/barechat/keyboard_a11y_part4_test.dart:254 test "REQ-THEME-019: real StoriesBar — add-your-story slot" — expect(target, findsOneWidget);; expect(reached, isTrue, |
| C37 | (see evidence) | TEST | TEST | test/barechat/keyboard_a11y_part4_test.dart:291 test "REQ-THEME-019: real BCVideoPreview — toggle playback controls" — expect(opacities, isNotEmpty);; expect(o.opacity, 0, reason: 'chrome should start hidden once the video is ready'); |
| C38 | (see evidence) | TEST | TEST | test/barechat/sticker_tile_keyboard_test.dart:55 test "REQ-THEME-019: a recent-sticker tile is reachable via Tab, " — expect(tile, findsOneWidget,; expect(reached, isTrue, |
| C39 | (see evidence) | TEST | TEST | test/barechat/sticker_tile_keyboard_test.dart:92 test "REQ-THEME-019: a saved-sticker tile is reachable via Tab and " — expect(tile, findsOneWidget);; expect(reached, isTrue, |
| C40 | (see evidence) | TEST-WEAK | TEST-WEAK | test/barechat/focus_visibility_test.dart:360 annotation precedes "REQ-THEME-019/focus-visible: message bubble sender avatar" but no expect()/check() found in its body within scan range |
| C41 | (see evidence) | TEST-WEAK | TEST-WEAK | test/barechat/focus_visibility_test.dart:379 annotation precedes "REQ-THEME-019/focus-visible: message bubble footer timestamp" but no expect()/check() found in its body within scan range |
| C42 | (see evidence) | TEST-WEAK | TEST-WEAK | test/barechat/focus_visibility_test.dart:393 annotation precedes "REQ-THEME-019/focus-visible: message bubble copy-message-ID icon" but no expect()/check() found in its body within scan range |
| C43 | (see evidence) | TEST-WEAK | TEST-WEAK | test/barechat/focus_visibility_test.dart:407 annotation precedes "REQ-THEME-019/focus-visible: message bubble retry-on-error icon" but no expect()/check() found in its body within scan range |
| C44 | (see evidence) | TEST-WEAK | TEST-WEAK | test/barechat/focus_visibility_test.dart:429 annotation precedes "REQ-THEME-019/focus-visible: message bubble spoiler-reveal toggle" but no expect()/check() found in its body within scan range |
| C45 | (see evidence) | TEST-WEAK | TEST-WEAK | test/barechat/focus_visibility_test.dart:447 annotation precedes "REQ-THEME-019/focus-visible: message bubble " but no expect()/check() found in its body within scan range |
| C46 | (see evidence) | TEST-WEAK | TEST-WEAK | test/barechat/focus_visibility_test.dart:470 annotation precedes "REQ-THEME-019/focus-visible: stories bar " but no expect()/check() found in its body within scan range |
| C47 | (see evidence) | TEST-WEAK | TEST-WEAK | test/barechat/focus_visibility_test.dart:505 annotation precedes "REQ-THEME-019/focus-visible: story viewer reply affordance" but no expect()/check() found in its body within scan range |
| C48 | (see evidence) | TEST-WEAK | TEST-WEAK | test/barechat/focus_visibility_test.dart:594 annotation precedes "REQ-THEME-019/focus-visible: video preview fullscreen chrome-toggle" but no expect()/check() found in its body within scan range |

Full verify text (for reference): Use keyboard navigation and screen reader features across the app's real screens; confirm interactive elements are reachable, labeled, and show visible focus.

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
pass. This report confirms each one programmatically: for every `covers: REQ-THEME-019` line found,
the nearest following test/group declaration was located and scanned for real `expect(`/`check(`
calls, quoted above rather than assumed. Where no assertion was found nearby the status is
`TEST-WEAK` or `UNKNOWN` rather than `TEST` — an existing annotation is not itself proof.

SUMMARY: REQ-THEME-019 clauses=48 test=39 test-weak=9 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=46 fixed=0 added=0 deleted=0 dupes=0 escalations=0
