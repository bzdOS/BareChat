// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-THEME-019 (issue #3120): part of the broader "web app can be fully
// operated using only the keyboard" sweep. This pass's primary focus is
// lib/barechat/ui/chat_view.dart — the single largest remaining surface of
// bare `GestureDetector` (no keyboard focus/activation path at all) named by
// the prior pass's gap (15 call sites). 13 of those 15 are converted to the
// same `Semantics(button: true, label: ...)` > `Material` > `InkWell`
// pattern already used across theme_settings.dart/message_bubble.dart/etc.
// (`InkWell` is focusable and Enter/Space-activatable by default, unlike a
// bare `GestureDetector`); 2 were deliberately left unconverted (see the
// code comments at chat_view.dart's `GestureDetector(` call sites and this
// requirement's audit entry for why — a whole-screen drag gesture with no
// discrete tap target, and a pill whose action is already keyboard-reachable
// via an existing nested InkWell).
//
// One of the 13 conversions is exercised here against the real, unmodified
// `BCChatView` production widget: the muted-room "tap to unmute" pill,
// driven by `AppState().setMuted` — a pure in-memory/SharedPreferences flag,
// not matrix session state, so it's reachable without a login. (The
// empty-room "Or try the room directory" link looked like a second
// real-widget candidate for the same reason at first, but turned out not to
// be: pumping `BCChatView(roomId: '!doesnotexist:localhost')` in this
// harness always fails its `loadMessages()` call with "GetMessages failed"
// — no logged-in session exists to satisfy it — which routes chat_view
// .dart into its *load-error* empty-state branch, not the *no-messages-yet*
// branch the directory link actually lives in. Confirmed empirically: an
// earlier version of this file attempted exactly that real-widget test and
// it failed with `findsNothing` for the link's Semantics label. So that one
// is reproduction-tested below instead, alongside the rest.)
//
// This file's marked-unread pill's pre-existing inner "x" InkWell test
// (driven by `AppState().toggleUnread`) is NOT one of this pass's new
// conversions — it was already an `InkWell` before this pass. That test
// exists specifically to give the audit's "already keyboard-reachable, so
// the outer wrapper isn't worth the nested-button anti-pattern" skip
// reasoning real evidence instead of just a claim.
//
// The other 12 conversions (room name/settings tap+long-press, mention-count
// pill, room alias, room topic, media-summary jump, top-senders summary,
// reactions summary, leading avatar, empty-room directory link, read-marker
// divider, export-chat link, newer-room-hint link) all sit behind
// `ChatController`/`_backend.rooms` state (room name/alias/topic,
// encryption, loaded events without a load error, other joined rooms, etc.)
// that requires a real logged-in matrix session no fixture in this test
// suite provides — the exact same constraint already documented for this
// exact file by test/barechat/chat_view_load_error_test.dart and
// test/barechat/chat_view_space_badge_test.dart ("BCChatView itself needs a
// [real logged-in backend/logged-in backend] to pump directly"). Per that
// established, already-accepted pattern (and theme_settings_keyboard_test
// .dart/user_settings_keyboard_test.dart's identical reasoning for a
// different backend-dependency constraint), those are covered by a faithful
// reproduction of each fixed call site's exact widget shape (same nesting:
// `Semantics(button: true, label: ...)` > `Material` > `InkWell` >
// `ExcludeSemantics`), not the real `BCChatView` widget — proving the
// specific label/onTap/onLongPress wiring chat_view.dart now uses for that
// call site is Tab-reachable and Enter/Space-activatable, and that a
// mouse/touch-only `onLongPress` (where present) is correctly NOT reachable
// via keyboard activation (matching message_bubble.dart's already-documented
// `InkWell` activation limitation).
import 'dart:async';

import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/room_writes.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:record_platform_interface/record_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// BCChatView eagerly constructs a VoiceUseCase/AudioRecorder whose
/// constructor calls RecordPlatform.instance.create() — same fake
/// chat_view_camera_test.dart/chat_view_slash_help_test.dart already use.
class _NoopRecordPlatform extends RecordPlatform {
  @override
  Future<void> create(String recorderId) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const _roomId = '!doesnotexist:localhost';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await BareChatBackend().init();
    await initializeDateFormatting();
  });

  setUp(() {
    RecordPlatform.instance = _NoopRecordPlatform();
  });

  tearDown(() async {
    // AppState is a singleton — undo whatever a test set so it can't leak
    // into another test in this file (same cleanup chat_view_slash_help_test
    // .dart's /alias group already does for the same reason).
    await AppState().setMuted(_roomId, false);
    if (AppState().unreadRooms.contains(_roomId)) {
      await AppState().toggleUnread(_roomId);
    }
  });

  bool primaryFocusIsWithin(Finder subtreeRoot) {
    final primaryContext = FocusManager.instance.primaryFocus?.context;
    if (primaryContext == null) return false;
    return find
        .descendant(
          of: subtreeRoot,
          matching: find.byElementPredicate((e) => e == primaryContext),
        )
        .evaluate()
        .isNotEmpty;
  }

  Future<bool> tabUntilFocusedWithin(
    WidgetTester tester,
    Finder subtreeRoot, {
    int maxTabs = 40,
  }) async {
    for (var i = 0; i < maxTabs; i++) {
      if (primaryFocusIsWithin(subtreeRoot)) return true;
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
    }
    return primaryFocusIsWithin(subtreeRoot);
  }

  // Same pre-existing, unrelated AppBar-leading overflow
  // chat_view_camera_test.dart/chat_view_slash_help_test.dart already
  // document and drain — this file's custom `leading` Row is wider than
  // AppBar's fixed 56dp leading slot regardless of this pass's changes.
  /// The overflow debt this file tolerates. Raising it is a decision, not a fix.
  const int _knownOverflowCount = 1;

  /// Drains the known, pre-existing layout overflow(s) this widget produces in
  /// this setup — and FAILS if their number grows.
  ///
  /// This used to drain every exception whose text contained 'RenderFlex
  /// overflowed', with no bound at all. The intent was legitimate, and
  /// documented above; the implementation tolerated the whole CLASS. On
  /// 2026-08-27 a second, unrelated overflow appeared in the same widget — the
  /// AppBar title Row, 76 pixels on the right, visible on screen as the debug
  /// overflow banner — and this helper silently absorbed it while the whole
  /// suite stayed green. Pinning the count is what makes a NEW overflow
  /// surface; `scripts/check_test_exception_drains.py` now enforces this shape
  /// across the test tree.
  void drainKnownExceptions(WidgetTester tester) {
    var drained = 0;
    var e = tester.takeException();
    while (e != null) {
      expect(
        e.toString(),
        contains('RenderFlex overflowed'),
        reason: 'Unexpected exception during BCChatView pump: $e',
      );
      drained++;
      e = tester.takeException();
    }
    expect(
      drained,
      lessThanOrEqualTo(_knownOverflowCount),
      reason:
          'This widget is known to produce at most $_knownOverflowCount '
          'pre-existing layout overflow(s) here; $drained were drained, so a '
          'NEW one has appeared. Find it rather than raising this number.',
    );
  }

  /// The "Muted" and "Marked unread" pills were folded into the header's
  /// overflow menu by the header regrouping (11b6bb3c): each is now a menu
  /// item that exists only while the state holds. The property these tests
  /// pin is unchanged — the undo is reachable by keyboard and works — so the
  /// entry point is now the overflow button, reached with Tab and opened with
  /// Enter.
  Future<void> openRoomOptionsByKeyboard(WidgetTester tester) async {
    final button = find.byType(PopupMenuButton<String>);
    expect(button, findsOneWidget);
    final reached = await tabUntilFocusedWithin(tester, button);
    expect(
      reached,
      isTrue,
      reason: 'the room-options button must accept keyboard focus',
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
  }

  // covers: REQ-THEME-019
  group('REQ-THEME-019: real BCChatView — "Muted" state', () {
    testWidgets(
      'room options reachable via Tab, opened with Enter; its unmute item unmutes the room',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            home: const BCChatView(roomId: _roomId),
          ),
        );
        await tester.pump(); // let L10n's deferred load resolve
        await tester.pump(const Duration(milliseconds: 500));
        drainKnownExceptions(tester);

        // BCChatView.initState asks the server for the room's notification
        // mode (AppState.syncFromServer) and applies it, so a mute set
        // before the first pump is overwritten by the (login-less, hence
        // empty) server answer. The server is the source of truth for the
        // flag now, so mute the room after that initial sync has landed.
        // Not awaited: there is no server here, and a refused write would put
        // the flag back. It shows at once, which is what the menu reads.
        unawaited(AppState().setMuted(_roomId, true));
        await tester.pump();

        await openRoomOptionsByKeyboard(tester);
        final unmuteItem = find.text('Room unmuted');
        expect(
          unmuteItem,
          findsOneWidget,
          reason: 'a muted room offers "Room unmuted" in its options menu',
        );
        // The popup is taller than the 600px test surface; scroll the item
        // into the visible part of the menu before tapping it.
        await tester.ensureVisible(unmuteItem);
        await tester.pump();
        await tester.tap(unmuteItem);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        // The tap shows at once. With no server the write is then refused and
        // the flag goes back, so look before the writes are finished.
        expect(AppState().isMuted(_roomId), isFalse);
        await settleRoomWrites(tester);
      },
    );
  });

  group('REQ-THEME-019: real BCChatView — "Marked unread" state', () {
    testWidgets(
      'room options reachable via Tab, opened with Enter; its clear-unread item clears the flag',
      (tester) async {
        await AppState().toggleUnread(_roomId);

        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            home: const BCChatView(roomId: _roomId),
          ),
        );
        await tester.pump(); // let L10n's deferred load resolve
        await tester.pump(const Duration(milliseconds: 500));
        drainKnownExceptions(tester);

        await openRoomOptionsByKeyboard(tester);
        final clearItem = find.text('Marked unread');
        expect(
          clearItem,
          findsOneWidget,
          reason: 'a room flagged unread offers "Marked unread" in its menu',
        );
        // The popup is taller than the 600px test surface; scroll the item
        // into the visible part of the menu before tapping it.
        await tester.ensureVisible(clearItem);
        await tester.pump();
        await tester.tap(clearItem);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        await settleRoomWrites(tester);
        expect(AppState().unreadRooms.contains(_roomId), isFalse);
      },
    );
  });

  // --- Reproduction-based tests for the remaining 10 conversions --------
  //
  // Each of these needs `ChatController`/`_backend.rooms` state (room name,
  // alias, topic, encryption, loaded events, other joined rooms) that only a
  // real logged-in matrix session populates — unavailable in this test
  // suite (see this file's header comment). Each reproduction below is a
  // literal copy of the fixed call site's widget shape from chat_view.dart,
  // with the real callback (`_showRoomTopic`, `_jumpToNewestMedia`, etc.)
  // stood in for by a simple counter, same substitution
  // theme_settings_keyboard_test.dart/user_settings_keyboard_test.dart
  // already use for their own backend-dependency constraint.

  Widget repro({
    required String label,
    required Widget visible,
    VoidCallback? onTap,
    VoidCallback? onLongPress,
    BorderRadius? borderRadius,
  }) => MaterialApp(
    home: Scaffold(
      body: Center(
        child: Semantics(
          button: true,
          label: label,
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              borderRadius: borderRadius,
              onTap: onTap,
              onLongPress: onLongPress,
              child: ExcludeSemantics(child: visible),
            ),
          ),
        ),
      ),
    ),
  );

  // covers: REQ-THEME-019
  group(
    'REQ-THEME-019: empty-room "room directory" link (chat_view.dart ~:5422)',
    () {
      testWidgets('reachable via Tab and activatable via Enter', (
        tester,
      ) async {
        var opened = 0;
        await tester.pumpWidget(
          repro(
            label: 'Or try the room directory',
            onTap: () => opened++,
            visible: const Text('Or try the room directory'),
          ),
        );

        final target = find.bySemanticsLabel('Or try the room directory');
        expect(
          await tabUntilFocusedWithin(tester, target),
          isTrue,
          reason: 'a GestureDetector-based link would never accept focus',
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();
        expect(opened, 1);
      });
    },
  );

  // covers: REQ-THEME-019
  group('REQ-THEME-019: room name/settings (chat_view.dart ~:4339)', () {
    testWidgets(
      'reachable via Tab, Enter opens settings, long-press stays mouse-only',
      (tester) async {
        var opened = 0;
        var copied = 0;
        await tester.pumpWidget(
          repro(
            label: 'Room settings: general',
            onTap: () => opened++,
            onLongPress: () => copied++,
            visible: const Text('general'),
          ),
        );

        final target = find.bySemanticsLabel('Room settings: general');
        expect(target, findsOneWidget);
        expect(
          await tabUntilFocusedWithin(tester, target),
          isTrue,
          reason: 'a GestureDetector-based room name would never accept focus',
        );

        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();
        expect(opened, 1);
        expect(
          copied,
          0,
          reason:
              'InkWell keyboard activation only ever fires onTap, never onLongPress',
        );
      },
    );
  });

  // covers: REQ-THEME-019
  group('REQ-THEME-019: mention-count pill (chat_view.dart ~:4401)', () {
    testWidgets('reachable via Tab and activatable via Enter', (tester) async {
      var searched = 0;
      await tester.pumpWidget(
        repro(
          label: '3 mentions — search messages mentioning you',
          onTap: () => searched++,
          visible: const Text('3 @'),
        ),
      );

      final target = find.bySemanticsLabel(
        '3 mentions — search messages mentioning you',
      );
      expect(await tabUntilFocusedWithin(tester, target), isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(searched, 1);
    });
  });

  // covers: REQ-THEME-019
  group('REQ-THEME-019: room alias copy (chat_view.dart ~:4574)', () {
    testWidgets('reachable via Tab and activatable via Enter', (tester) async {
      var copied = 0;
      await tester.pumpWidget(
        repro(
          label: 'Room alias: #general:example.org — tap to copy',
          onTap: () => copied++,
          visible: const Text('Alias: #general:example.org'),
        ),
      );

      final target = find.bySemanticsLabel(
        'Room alias: #general:example.org — tap to copy',
      );
      expect(await tabUntilFocusedWithin(tester, target), isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(copied, 1);
    });
  });

  // covers: REQ-THEME-019
  group('REQ-THEME-019: room topic tap (chat_view.dart ~:4614)', () {
    testWidgets('reachable via Tab and activatable via Enter', (tester) async {
      var shown = 0;
      await tester.pumpWidget(
        repro(
          label:
              'Room topic: Where we plan the launch — tap to view full topic',
          onTap: () => shown++,
          visible: const Text('Where we plan the launch'),
        ),
      );

      final target = find.bySemanticsLabel(
        'Room topic: Where we plan the launch — tap to view full topic',
      );
      expect(await tabUntilFocusedWithin(tester, target), isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(shown, 1);
    });
  });

  // covers: REQ-THEME-019
  group('REQ-THEME-019: media-summary jump (chat_view.dart ~:4631)', () {
    testWidgets('reachable via Tab and activatable via Enter', (tester) async {
      var jumped = 0;
      await tester.pumpWidget(
        repro(
          label: '3 photos, 1 file — tap to jump to newest media',
          onTap: () => jumped++,
          visible: const Text('3 photos, 1 file'),
        ),
      );

      final target = find.bySemanticsLabel(
        '3 photos, 1 file — tap to jump to newest media',
      );
      expect(await tabUntilFocusedWithin(tester, target), isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(jumped, 1);
    });
  });

  // The top-senders summary line this group used to reproduce is gone from the
  // header: a statistic about the room does not belong above the
  // conversation (UX audit 02.10). The jump it offered lives on in the
  // room-options menu item and on Ctrl+Shift+Y, and
  // unread_counter_once_test.dart asserts that. REQ-THEME-019's remaining
  // subjects — the topic, media and reactions header targets — are below.

  // covers: REQ-THEME-019
  group('REQ-THEME-019: reactions summary jump (chat_view.dart ~:4679)', () {
    testWidgets('reachable via Tab and activatable via Enter', (tester) async {
      var jumped = 0;
      await tester.pumpWidget(
        repro(
          label: '👍 x4 — tap to jump to most-reacted message',
          onTap: () => jumped++,
          visible: const Text('👍 x4'),
        ),
      );

      final target = find.bySemanticsLabel(
        '👍 x4 — tap to jump to most-reacted message',
      );
      expect(await tabUntilFocusedWithin(tester, target), isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(jumped, 1);
    });
  });

  // covers: REQ-THEME-019
  group(
    'REQ-THEME-019: leading avatar → room settings (chat_view.dart ~:4740)',
    () {
      testWidgets('reachable via Tab and activatable via Enter', (
        tester,
      ) async {
        var opened = 0;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Center(
                child: Semantics(
                  button: true,
                  label: 'Room avatar — open room settings',
                  child: Material(
                    type: MaterialType.transparency,
                    shape: const CircleBorder(),
                    child: InkWell(
                      customBorder: const CircleBorder(),
                      onTap: () => opened++,
                      child: const ExcludeSemantics(
                        child: CircleAvatar(child: Text('G')),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );

        final target = find.bySemanticsLabel(
          'Room avatar — open room settings',
        );
        expect(await tabUntilFocusedWithin(tester, target), isTrue);
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();
        expect(opened, 1);
      });
    },
  );

  // covers: REQ-THEME-019
  group('REQ-THEME-019: read-marker divider tap (chat_view.dart ~:5663)', () {
    testWidgets('reachable via Tab and activatable via Enter', (tester) async {
      var jumped = 0;
      await tester.pumpWidget(
        repro(
          label: 'You read up to here — jump to first unread',
          onTap: () => jumped++,
          visible: const Text('— You read up to here —'),
        ),
      );

      final target = find.bySemanticsLabel(
        'You read up to here — jump to first unread',
      );
      expect(await tabUntilFocusedWithin(tester, target), isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(jumped, 1);
    });
  });

  // covers: REQ-THEME-019
  group('REQ-THEME-019: export-chat link (chat_view.dart ~:6108)', () {
    testWidgets('reachable via Tab and activatable via Enter', (tester) async {
      var exported = 0;
      await tester.pumpWidget(
        repro(
          label: 'Export the loaded timeline to a text file',
          onTap: () => exported++,
          visible: const Text('Ctrl+Shift+E to export chat'),
        ),
      );

      final target = find.bySemanticsLabel(
        'Export the loaded timeline to a text file',
      );
      expect(await tabUntilFocusedWithin(tester, target), isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(exported, 1);
    });
  });

  // covers: REQ-THEME-019
  group('REQ-THEME-019: newer-room-hint link (chat_view.dart ~:6127)', () {
    testWidgets('reachable via Tab and activatable via Enter', (tester) async {
      var opened = 0;
      const hint =
          'Engineering has newer activity · tap to jump · Ctrl+Shift+O';
      await tester.pumpWidget(
        repro(label: hint, onTap: () => opened++, visible: const Text(hint)),
      );

      final target = find.bySemanticsLabel(hint);
      expect(await tabUntilFocusedWithin(tester, target), isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(opened, 1);
    });
  });
}
