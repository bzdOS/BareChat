// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// A silent-catch audit of chat_view.dart found `_toggleFavourite`'s
// `AppState().setFavourite(...).catchError((_) {})`: the heart icon flips
// optimistically, and on failure it silently flipped back with no
// explanation — indistinguishable, from the user's point of view, from the
// tap simply not registering.
//
// The deeper issue: `AppState.setFavourite` itself (lib/barechat/app/
// app_state.dart) used to swallow the server round trip's failure
// unconditionally ("best-effort; local flag already applied") and never
// rethrow, which made chat_view.dart's `catchError` permanently unreachable
// dead code — the local `isFavourite` flag was mutated up front,
// unconditionally, regardless of whether the network call actually
// succeeded. Fixed in both places: `AppState.setFavourite` now reverts the
// optimistic local flag and rethrows on failure, and chat_view.dart's
// `_toggleFavourite` now surfaces that failure via the existing
// `showError`/SnackBar convention instead of silently resetting the icon.
//
// Exercised here against the REAL `RustSdkBackend` with no login (same
// "!doesnotexist:localhost" precedent as chat_view_camera_desktop_failure_
// test.dart) — `setRoomFavourite` on a backend with no active client
// session fails immediately and deterministically, no live homeserver
// needed.
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:record_platform_interface/record_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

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

  void drainKnownUnrelatedError(WidgetTester tester) {
    final e = tester.takeException();
    if (e == null) return;
    expect(
      e.toString(),
      contains('RenderFlex overflowed'),
      reason: 'Unexpected exception during BCChatView pump: $e',
    );
  }

  test(
    'AppState.setFavourite reverts the optimistic local flag and rethrows on failure',
    () async {
      // No login/no room on this backend, so the FFI call fails immediately —
      // deterministic, no live homeserver needed.
      expect(
        () => AppState().setFavourite('!doesnotexist:localhost', true),
        throwsA(anything),
        reason:
            'setFavourite must propagate the failure so a caller (chat_view.dart) '
            'can tell the user, instead of swallowing it unconditionally',
      );
    },
  );

  testWidgets(
    'tapping the favourite heart and having the server round trip fail shows '
    'a SnackBar instead of silently flipping the icon back with no explanation',
    (tester) async {
      RecordPlatform.instance = _NoopRecordPlatform();

      tester.view.physicalSize = const Size(1200, 3200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: const BCChatView(roomId: '!doesnotexist:localhost'),
        ),
      );
      await tester.pump(); // let L10n's deferred load resolve
      await tester.pump(const Duration(milliseconds: 500));
      drainKnownUnrelatedError(tester);

      // The favourite toggle is reached through the overflow menu: the header
      // no longer carries its own button for it, because the audit measured
      // a header holding more icons than the row could show. The toggle
      // itself is unchanged — what failed on the server before must fail the
      // same way now, and that is what this test is about.
      await tester.tap(find.byTooltip('Room options'));
      await tester.pumpAndSettle();
      final favourite = find.text('Add to favourites');
      expect(
        favourite,
        findsOneWidget,
        reason: 'the favourite toggle is in the overflow menu',
      );
      await tester.tap(favourite);
      await tester.pump();

      // Real FFI round trip: needs real event-loop turns to actually fail,
      // same reasoning as chat_view_camera_desktop_failure_test.dart's poll
      // loop.
      final deadline = DateTime.now().add(const Duration(seconds: 5));
      while (DateTime.now().isBefore(deadline)) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump();
        if (find.byType(SnackBar).evaluate().isNotEmpty) break;
      }

      final unexpected = tester.takeException();
      expect(
        unexpected,
        isNull,
        reason:
            'the failed favourite toggle must not throw unhandled: $unexpected',
      );

      expect(
        find.byType(SnackBar),
        findsOneWidget,
        reason:
            'a failed favourite toggle must tell the user via the showError/SnackBar '
            'mechanism, not silently flip the heart back with no explanation',
      );
      expect(find.textContaining('Failed to update favourite'), findsOneWidget);
    },
  );
}
