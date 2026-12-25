// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-CHAT-015: two previously-unaddressed issues from this requirement's
// own gap.
//  - FluffyChat issue #245, "clickable commands": the slash-command help
//    sheet (_showSlashHelp/_slashHelpItem in chat_view.dart) used to render
//    each command as plain, non-interactive text — a user had to
//    remember/retype whatever they'd just read instead of tapping it
//    straight into the composer. Confirms tapping an entry now does that.
//  - FluffyChat issue #163, "/alias command for aliasing commands": there
//    was no way to define a shorthand for a longer command at all. Confirms
//    /alias defines one (persisted via AppState), typing the alias actually
//    re-dispatches as the aliased command, and /unalias removes it again.
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:record_platform_interface/record_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'support/glyph_finder.dart';
import 'support/finders.g.dart';

/// BCChatView eagerly constructs a VoiceUseCase/AudioRecorder (unrelated to
/// slash commands) whose constructor calls RecordPlatform.instance.create()
/// — with no fake installed that hits a real, unregistered platform channel
/// and throws MissingPluginException. Same fake chat_view_camera_test.dart/
/// chat_view_gif_picker_test.dart already use.
class _NoopRecordPlatform extends RecordPlatform {
  @override
  Future<void> create(String recorderId) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await BareChatBackend().init();
    await initializeDateFormatting();
  });

  setUp(() {
    RecordPlatform.instance = _NoopRecordPlatform();
  });

  /// Same pre-existing, unrelated overflow chat_view_camera_test.dart's own
  /// drainKnownUnrelatedError documents — the AppBar's custom `leading` Row
  /// is wider than AppBar's fixed 56dp leading slot. Unlike that test's
  /// single-drain use (its own flow only ever pumps BCChatView's header
  /// once), this flow rebuilds the header on every subsequent pump too
  /// (each pump re-lays-out the same overflowing Row), so every pump in
  /// this file drains through this helper instead of a bare
  /// `tester.pump()`, or a second still-pending overflow from an earlier
  /// frame gets reported as an "unexpected" exception alongside it.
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

  Future<void> pumpAndDrain(WidgetTester tester, [Duration? duration]) async {
    await tester.pump(duration);
    drainKnownExceptions(tester);
  }

  /// Waits out an animation (the sheet's slide-up entrance/slide-down
  /// exit) via pumpAndSettle instead of guessing a fixed duration — a
  /// single fixed-duration pump left the sheet's content (including
  /// commands near the top of the list, like /join) positioned below the
  /// visible viewport mid-transition, so a tap on it "missed" entirely.
  Future<void> pumpSettledAndDrain(WidgetTester tester) async {
    await tester.pumpAndSettle();
    drainKnownExceptions(tester);
  }

  // find.byTooltip('Send').tap() lands outside the actual IconButton's
  // hit-test area in this tree (empirically confirmed — it silently
  // no-ops); tapping the icon itself is the reliable target.
  Future<void> sendComposerText(WidgetTester tester, String text) async {
    await tester.enterText(find.byType(TextField).first, text);
    await tester.pump();
    await tester.tap(ChatFinders.chatSendButtonByKey);
    await pumpSettledAndDrain(tester);
  }

  Future<void> openSlashHelp(WidgetTester tester) =>
      sendComposerText(tester, '/help');

  // covers: REQ-CHAT-015
  group('BCChatView slash-command help sheet (REQ-CHAT-015)', () {
    testWidgets(
      'tapping a command inserts it into the composer and closes the sheet',
      (tester) async {
        tester.view.physicalSize = const Size(1200, 3200);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);

        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            home: const BCChatView(roomId: '!doesnotexist:localhost'),
          ),
        );
        await pumpAndDrain(tester); // let L10n's deferred load resolve
        await pumpAndDrain(tester, const Duration(milliseconds: 500));

        await openSlashHelp(tester);
        expect(
          find.text('Slash Commands'),
          findsOneWidget,
          reason: 'sanity check: the help sheet actually opened',
        );

        await tester.tap(find.text('/join'));
        await pumpSettledAndDrain(tester);

        // The sheet closed...
        expect(find.text('Slash Commands'), findsNothing);
        // ...and the composer now has the tapped command staged, ready for
        // the user to type its arguments and hit Send themselves.
        final field = tester.widget<TextField>(find.byType(TextField).first);
        expect(field.controller!.text, '/join ');
      },
    );

    testWidgets('a command that takes no arguments (e.g. /lenny) still just '
        'stages the bare command', (tester) async {
      tester.view.physicalSize = const Size(1200, 3200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: const BCChatView(roomId: '!doesnotexist:localhost'),
        ),
      );
      await pumpAndDrain(tester); // let L10n's deferred load resolve
      await pumpAndDrain(tester, const Duration(milliseconds: 500));

      await openSlashHelp(tester);
      await tester.tap(find.text('/lenny'));
      await pumpSettledAndDrain(tester);

      final field = tester.widget<TextField>(find.byType(TextField).first);
      expect(field.controller!.text, '/lenny ');
    });
  });

  group('BCChatView /alias and /unalias (REQ-CHAT-015, issue #163)', () {
    tearDown(() async {
      // AppState is a singleton — undo whatever a test defined so it can't
      // leak into another test in this file (or another file).
      for (final name in AppState().slashAliases.keys.toList()) {
        await AppState().removeSlashAlias(name);
      }
    });

    testWidgets('/alias defines an alias that actually re-dispatches as the '
        'aliased command', (tester) async {
      tester.view.physicalSize = const Size(1200, 3200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: const BCChatView(roomId: '!doesnotexist:localhost'),
        ),
      );
      await pumpAndDrain(tester); // let L10n's deferred load resolve
      await pumpAndDrain(tester, const Duration(milliseconds: 500));

      // Alias /h to /help — chosen deliberately because 'help' has an
      // observable, network-free effect (opening the sheet), unlike most
      // other commands here which need a live backend to see anything.
      await sendComposerText(tester, '/alias h help');
      expect(find.text('Alias /h saved'), findsOneWidget);

      // Clear the confirmation SnackBar before sending the next command —
      // the same idiom the '/unalias' test below already uses. A Material
      // SnackBar floats at the bottom of the screen, over body content, which
      // is where the composer is, so a blind tap on the send glyph
      // lands on the SnackBar instead of the button. That overlap used to be
      // invisible: with two permanent toolbar rows under the input the send
      // button sat above the SnackBar's band. With the composer one row
      // shorter it does not, and the second command would never be sent — for
      // a user too, who cannot tap through a SnackBar.
      ScaffoldMessenger.of(
        tester.element(find.byType(Scaffold).first),
      ).clearSnackBars();
      await pumpSettledAndDrain(tester);

      await sendComposerText(tester, '/h');
      expect(
        find.text('Slash Commands'),
        findsOneWidget,
        reason:
            'typing the alias must expand to /help and actually open the sheet, '
            'not just silently do nothing (which is what falling through to the '
            'default case would look like)',
      );
    });

    test(
      'an alias target is stored as typed, ready for chat_view.dart to '
      "append trailing args to (verified via AppState's storage directly, "
      'since /nick itself needs a live backend to observe end-to-end)',
      () async {
        await AppState().setSlashAlias('n', 'nick');
        expect(AppState().aliasExpansion('n'), 'nick');
        // chat_view.dart's _handleSlashCommand builds '/nick Alice' from this
        // expansion plus whatever args followed '/n' — covered directly here
        // since the pure expansion/storage logic is what's actually novel;
        // /nick itself (setDisplayName) is pre-existing, already-tested
        // behavior.
      },
    );

    testWidgets('/unalias removes a previously-defined alias', (tester) async {
      tester.view.physicalSize = const Size(1200, 3200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: const BCChatView(roomId: '!doesnotexist:localhost'),
        ),
      );
      await pumpAndDrain(tester); // let L10n's deferred load resolve
      await pumpAndDrain(tester, const Duration(milliseconds: 500));

      await sendComposerText(tester, '/alias h help');
      // The SnackBar from /alias above queues behind any prior one and
      // has its own multi-second display duration — clear it so /unalias's
      // own SnackBar isn't stuck waiting in the queue when checked next.
      ScaffoldMessenger.of(
        tester.element(find.byType(Scaffold).first),
      ).clearSnackBars();
      await pumpSettledAndDrain(tester);

      await sendComposerText(tester, '/unalias h');
      expect(find.text('Alias /h removed'), findsOneWidget);
      ScaffoldMessenger.of(
        tester.element(find.byType(Scaffold).first),
      ).clearSnackBars();
      await pumpSettledAndDrain(tester);

      // No longer an alias, /h goes out as a plain message; with no server
      // its send indicator keeps animating, so pumpAndSettle would never
      // settle. Two seconds of frames is far past the sheet's entrance.
      await tester.enterText(find.byType(TextField).first, '/h');
      await tester.pump();
      await tester.tap(ChatFinders.chatSendButtonByKey);
      for (var i = 0; i < 10; i++) {
        await pumpAndDrain(tester, const Duration(milliseconds: 200));
      }
      expect(
        find.text('Slash Commands'),
        findsNothing,
        reason: 'once removed, /h must no longer expand to /help',
      );
    });

    testWidgets('/alias with no arguments lists currently-defined aliases', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1200, 3200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: const BCChatView(roomId: '!doesnotexist:localhost'),
        ),
      );
      await pumpAndDrain(tester); // let L10n's deferred load resolve
      await pumpAndDrain(tester, const Duration(milliseconds: 500));

      await sendComposerText(tester, '/alias h help');
      // Same reason as above: the "Alias /h saved" SnackBar covers the send
      // button until it is gone.
      ScaffoldMessenger.of(
        tester.element(find.byType(Scaffold).first),
      ).clearSnackBars();
      await pumpSettledAndDrain(tester);
      await sendComposerText(tester, '/alias');
      expect(find.text('/h → /help'), findsOneWidget);
    });
  });
}
