// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-MISC-029 (half 1 of 2 — the logic bug, not the copy-content problem
// tracked separately as REQ-MISC-031): `_maybeShowWhatsNew`
// (lib/barechat/ui/chat_list.dart) used to treat "no `whats_new_seen_version`
// preference recorded at all" (a genuine first install — there is no
// PREVIOUS version for this build to have added anything relative to) as
// equivalent to "a different, older version was recorded" (a real upgrade).
// Both fell through the same `if (seen == current) return;` guard and pushed
// `/bc/whatsnew`, so a brand-new user's very first launch showed the ENTIRE
// historical feature list as if all of it just shipped.
//
// Drives the real BCChatList (via its existing rooms/isLoggedIn DI seam —
// same shape as chat_list_di_seam_test.dart) through its real
// `_maybeShowWhatsNew` postFrameCallback, varying only the seeded
// `whats_new_seen_version` SharedPreferences value, exactly the way that
// file's own setUp already documents this call reading it.
import 'package:barechat/barechat/generated/release_notes.g.dart';
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/ui/chat_list.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // the sheet opens only for a version that has release notes
  final noted = kReleaseNotes.keys.first;

  setUpAll(() async {
    // Same ordering precedent as chat_list_di_seam_test.dart: prefs mock
    // BEFORE backend init, in the same callback.
    PackageInfo.setMockInitialValues(
      appName: 'BareChat',
      packageName: 'chat.barechat.barechat',
      version: noted,
      buildNumber: '1',
      buildSignature: '',
    );
    SharedPreferences.setMockInitialValues({});
    await BareChatBackend().init();
  });

  setUp(() async {
    await AppState().setRoomListFilter(BCChatFilter.all.name);
    await AppState().setManualOrder(false);
  });

  /// Same minimal router shape as chat_list_di_seam_test.dart: `/bc/login`
  /// and `/bc/rooms/:roomid` registered only because chat_list.dart
  /// references them elsewhere and would throw if navigated to
  /// unexpectedly; `/bc/whatsnew` is the one this test actually watches.
  Widget harness() {
    final router = GoRouter(
      initialLocation: '/',
      routes: [
        GoRoute(
          path: '/',
          builder: (context, state) =>
              const BCChatList(rooms: [], isLoggedIn: true),
        ),
        GoRoute(
          path: '/bc/login',
          builder: (context, state) =>
              const Scaffold(body: Text('fake login screen')),
        ),
        GoRoute(
          path: '/bc/rooms/:roomid',
          builder: (context, state) =>
              const Scaffold(body: Text('fake room screen')),
        ),
        GoRoute(
          path: '/bc/whatsnew',
          builder: (context, state) =>
              const Scaffold(key: Key('fake-whatsnew')),
        ),
      ],
    );
    return MaterialApp.router(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      routerConfig: router,
    );
  }

  Future<void> pump(WidgetTester tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(harness());
    await tester.pumpAndSettle();
  }

  group('REQ-MISC-029: What\'s New does not open on a genuine first install', () {
    testWidgets(
      'no whats_new_seen_version recorded at all (fresh install) — sheet stays closed, '
      'and the version is now recorded so this counts as "seen" going forward',
      (tester) async {
        SharedPreferences.setMockInitialValues({});

        await pump(tester);

        expect(find.byKey(const Key('fake-whatsnew')), findsNothing);
        final p = await SharedPreferences.getInstance();
        expect(p.getString('whats_new_seen_version'), noted);
      },
    );

    testWidgets('an older recorded version (real upgrade) — sheet DOES open', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({
        'whats_new_seen_version': 'old-version',
      });

      await pump(tester);

      expect(find.byKey(const Key('fake-whatsnew')), findsOneWidget);
      final p = await SharedPreferences.getInstance();
      expect(p.getString('whats_new_seen_version'), noted);
    });

    testWidgets('an upgrade to a version without notes — sheet stays closed', (
      tester,
    ) async {
      PackageInfo.setMockInitialValues(
        appName: 'BareChat',
        packageName: 'chat.barechat.barechat',
        version: 'no-notes',
        buildNumber: '1',
        buildSignature: '',
      );
      SharedPreferences.setMockInitialValues({
        'whats_new_seen_version': 'old-version',
      });

      await pump(tester);

      expect(find.byKey(const Key('fake-whatsnew')), findsNothing);
      final p = await SharedPreferences.getInstance();
      expect(p.getString('whats_new_seen_version'), 'no-notes');
    });

    testWidgets(
      'the current version already recorded (already seen this build) — sheet stays closed',
      (tester) async {
        SharedPreferences.setMockInitialValues({
          'whats_new_seen_version': noted,
        });

        await pump(tester);

        expect(find.byKey(const Key('fake-whatsnew')), findsNothing);
      },
    );
  });
}
