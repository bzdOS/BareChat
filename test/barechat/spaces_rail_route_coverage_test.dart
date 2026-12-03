// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-ROOM-043: lib/config/routes.dart now wraps `BCSpacesRailShell` around
// 13 previously-bare routes — `/bc/settings` and its 10 sub-routes,
// `/bc/directory`, and a room's `/media` (media library) route — that
// requirement's own <verify> text names by name ("Navigate to /bc/settings
// (and its sub-routes), /bc/directory, and a room's /media (media library)
// screen; verify the rail is still visible alongside each rather than
// disappearing"). Route-level wiring can't be unit-tested directly (it's a
// pageBuilder closure), so these tests reproduce the exact composition each
// pageBuilder now performs — `BCSpacesRailShell(child: <the real screen>)` —
// for a representative few of the 13, mirroring
// spaces_sidebar_test.dart's own `BCSpacesRailShell` group (same
// enabled/width/rail-DI-seam conventions) but with the actual production
// screens this requirement wraps, not a placeholder Container: the rail
// shows alongside each screen when the wide+enabled condition holds, stays
// absent when it doesn't, and the screen itself renders with no overflow at
// the worst-case leftover width (rail dragged to `maxRailWidth`, window at
// exactly `wideBreakpoint`) — the same width-safety proof
// `BCSpacesRailShell`'s own doc comment gives for `AdaptiveChatShell`.
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/generated/settings.g.dart';
import 'package:barechat/barechat/ui/media_library.dart';
import 'package:barechat/barechat/ui/media_settings.dart';
import 'package:barechat/barechat/ui/room_directory.dart';
import 'package:barechat/barechat/ui/user_settings.dart';
import 'package:barechat/barechat/ui/widgets/spaces_sidebar.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../mocks/mock_matrix_backend.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    // SharedPreferences mock values MUST be set before anything touches
    // BareChatBackend()/AppState() — see test/barechat/spaces_sidebar_test.dart.
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  // NOTE: BareChatBackend.resetBackend() is only safe to call once a test
  // backend has actually been injected (it reads a late field the real,
  // never-initialized-in-a-test-process backend singleton throws on) — it
  // is scoped to the BCUserSettings group below, which is the only group
  // that calls injectTestBackend, rather than applied to every test here.

  // Mirrors spaces_sidebar_test.dart's own `BCSpacesRailShell` group's
  // `pump` helper exactly, generalized to take an arbitrary `child` (the
  // real routed screen under test) and an explicit rail width so a test can
  // force the worst-case leftover-space scenario rather than only the
  // default.
  Future<void> pumpRouted(
    WidgetTester tester, {
    required Widget child,
    required bool enabled,
    required Size size,
    double railWidth = BCSpacesRailShell.defaultRailWidth,
    Widget? rail,
  }) async {
    await AppState().setBool(SettingKeys.spacesSidebar, enabled);
    await AppState().setDouble(SettingKeys.spacesSidebarWidth, railWidth);
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: BCSpacesRailShell(rail: rail, child: child),
      ),
    );
    await tester.pumpAndSettle();
  }

  group('REQ-ROOM-043: /bc/directory carries the rail (BCRoomDirectory)', () {
    testWidgets(
      'rail shows alongside the real directory screen on a wide screen with the setting on',
      (tester) async {
        await pumpRouted(
          tester,
          child: const BCRoomDirectory(),
          enabled: true,
          size: const Size(1600, 900),
          rail: Container(key: const Key('rail-content')),
        );

        expect(find.byKey(const Key('rail-content')), findsOneWidget);
        expect(find.byType(BCRoomDirectory), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'rail is absent on a narrow screen; the directory screen is unaffected',
      (tester) async {
        await pumpRouted(
          tester,
          child: const BCRoomDirectory(),
          enabled: true,
          size: const Size(900, 900),
          rail: Container(key: const Key('rail-content')),
        );

        expect(find.byKey(const Key('rail-content')), findsNothing);
        expect(find.byType(BCRoomDirectory), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'rail is absent when the setting is off, even on a wide screen',
      (tester) async {
        await pumpRouted(
          tester,
          child: const BCRoomDirectory(),
          enabled: false,
          size: const Size(1600, 900),
          rail: Container(key: const Key('rail-content')),
        );

        expect(find.byKey(const Key('rail-content')), findsNothing);
        expect(find.byType(BCRoomDirectory), findsOneWidget);
      },
    );

    testWidgets(
      'the REAL rail (BCSpacesSidebar, no backend needed via its own rooms: seam) composes cleanly alongside the directory screen',
      (tester) async {
        await AppState().setBool(SettingKeys.spacesSidebar, true);
        await AppState().setDouble(
          SettingKeys.spacesSidebarWidth,
          BCSpacesRailShell.defaultRailWidth,
        );
        tester.view.physicalSize = const Size(1600, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          const MaterialApp(
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            home: BCSpacesRailShell(
              // Real production BCSpacesSidebar, given an explicit empty room
              // list via its own DI seam so it needs no live backend — proves
              // the actual rail widget class (not a placeholder) mounts fine
              // next to this screen, not just that the shell's own gate logic
              // is sound.
              rail: BCSpacesSidebar(rooms: []),
              child: BCRoomDirectory(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(BCSpacesSidebar), findsOneWidget);
        expect(find.text('No spaces yet'), findsOneWidget);
        expect(find.byType(BCRoomDirectory), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'no overflow at the worst-case leftover width (rail dragged to maxRailWidth, window at exactly wideBreakpoint)',
      (tester) async {
        await pumpRouted(
          tester,
          child: const BCRoomDirectory(),
          enabled: true,
          size: Size(BCSpacesRailShell.wideBreakpoint, 900),
          railWidth: BCSpacesRailShell.maxRailWidth,
          rail: Container(key: const Key('rail-content')),
        );

        expect(find.byKey(const Key('rail-content')), findsOneWidget);
        expect(
          tester.getSize(find.byKey(const Key('rail-content'))).width,
          BCSpacesRailShell.maxRailWidth,
        );
        expect(find.byType(BCRoomDirectory), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  });

  group("REQ-ROOM-043: a room's /media route carries the rail (BCMediaLibrary)", () {
    testWidgets(
      'rail shows alongside the real media-library screen on a wide screen with the setting on',
      (tester) async {
        await pumpRouted(
          tester,
          child: const BCMediaLibrary(roomId: '!doesnotexist:localhost'),
          enabled: true,
          size: const Size(1600, 900),
          rail: Container(key: const Key('rail-content')),
        );

        expect(find.byKey(const Key('rail-content')), findsOneWidget);
        expect(find.byType(BCMediaLibrary), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'rail is absent on a narrow screen; the media-library screen is unaffected',
      (tester) async {
        await pumpRouted(
          tester,
          child: const BCMediaLibrary(roomId: '!doesnotexist:localhost'),
          enabled: true,
          size: const Size(900, 900),
          rail: Container(key: const Key('rail-content')),
        );

        expect(find.byKey(const Key('rail-content')), findsNothing);
        expect(find.byType(BCMediaLibrary), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'no overflow at the worst-case leftover width (rail dragged to maxRailWidth, window at exactly wideBreakpoint)',
      (tester) async {
        await pumpRouted(
          tester,
          child: const BCMediaLibrary(roomId: '!doesnotexist:localhost'),
          enabled: true,
          size: Size(BCSpacesRailShell.wideBreakpoint, 900),
          railWidth: BCSpacesRailShell.maxRailWidth,
          rail: Container(key: const Key('rail-content')),
        );

        expect(find.byKey(const Key('rail-content')), findsOneWidget);
        expect(find.byType(BCMediaLibrary), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  });

  group(
    'REQ-ROOM-043: /bc/settings carries the rail (BCUserSettings, representative of the settings sub-tree)',
    () {
      late MockMatrixBackend mock;

      tearDown(BareChatBackend.resetBackend);

      setUp(() {
        mock = MockMatrixBackend();
        mock.fakeLogin('alice', 'https://example.org');
        when(() => mock.getOwnDisplayName()).thenAnswer((_) async => 'Alice');
        when(() => mock.getOwnAvatarUrl()).thenAnswer((_) async => '');
        when(
          () => mock.listCustomProfileFields(),
        ).thenAnswer((_) async => <Map<String, String>>[]);
        BareChatBackend.injectTestBackend(mock);
      });

      testWidgets(
        'rail shows alongside the real settings screen on a wide screen with the setting on',
        (tester) async {
          await pumpRouted(
            tester,
            child: const BCUserSettings(),
            enabled: true,
            size: const Size(1600, 900),
            rail: Container(key: const Key('rail-content')),
          );

          expect(find.byKey(const Key('rail-content')), findsOneWidget);
          expect(find.byType(BCUserSettings), findsOneWidget);
          expect(tester.takeException(), isNull);
        },
      );

      testWidgets(
        'rail is absent on a narrow screen; the settings screen is unaffected',
        (tester) async {
          await pumpRouted(
            tester,
            child: const BCUserSettings(),
            enabled: true,
            size: const Size(900, 900),
            rail: Container(key: const Key('rail-content')),
          );

          expect(find.byKey(const Key('rail-content')), findsNothing);
          expect(find.byType(BCUserSettings), findsOneWidget);
          expect(tester.takeException(), isNull);
        },
      );

      testWidgets(
        'rail is absent when the setting is off, even on a wide screen',
        (tester) async {
          await pumpRouted(
            tester,
            child: const BCUserSettings(),
            enabled: false,
            size: const Size(1600, 900),
            rail: Container(key: const Key('rail-content')),
          );

          expect(find.byKey(const Key('rail-content')), findsNothing);
          expect(find.byType(BCUserSettings), findsOneWidget);
        },
      );

      testWidgets(
        'no overflow at the worst-case leftover width (rail dragged to maxRailWidth, window at exactly wideBreakpoint)',
        (tester) async {
          await pumpRouted(
            tester,
            child: const BCUserSettings(),
            enabled: true,
            size: Size(BCSpacesRailShell.wideBreakpoint, 900),
            railWidth: BCSpacesRailShell.maxRailWidth,
            rail: Container(key: const Key('rail-content')),
          );

          expect(find.byKey(const Key('rail-content')), findsOneWidget);
          expect(find.byType(BCUserSettings), findsOneWidget);
          expect(tester.takeException(), isNull);
        },
      );
    },
  );

  // BCMediaSettings (/bc/settings/media) had NO widget-test coverage at all
  // before this pass — pumping it bare throws (its `_refreshCacheSize()`
  // calls `_app.backend.mediaCacheSize()`, which null-checks an uninitialized
  // native backend field, the same class of pre-existing gap
  // devices_page_tablet_width_test.dart's own doc comment describes for
  // BCDevicesPage), so this requirement's own per-screen verification pass
  // is what surfaced it. Fixed here the same way that file fixed it: real
  // `BareChatBackend.injectTestBackend` + `MockMatrixBackend` DI, not a new
  // pattern.
  group('REQ-ROOM-043: /bc/settings/media carries the rail (BCMediaSettings)', () {
    late MockMatrixBackend mock;

    tearDown(BareChatBackend.resetBackend);

    setUp(() {
      mock = MockMatrixBackend();
      mock.fakeLogin('alice', 'https://example.org');
      when(() => mock.mediaCacheSize()).thenAnswer((_) async => 12345);
      BareChatBackend.injectTestBackend(mock);
    });

    testWidgets(
      'rail shows alongside the real media-settings screen on a wide screen with the setting on',
      (tester) async {
        await pumpRouted(
          tester,
          child: const BCMediaSettings(),
          enabled: true,
          size: const Size(1600, 900),
          rail: Container(key: const Key('rail-content')),
        );

        expect(find.byKey(const Key('rail-content')), findsOneWidget);
        expect(find.byType(BCMediaSettings), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'rail is absent on a narrow screen; the media-settings screen is unaffected',
      (tester) async {
        await pumpRouted(
          tester,
          child: const BCMediaSettings(),
          enabled: true,
          size: const Size(900, 900),
          rail: Container(key: const Key('rail-content')),
        );

        expect(find.byKey(const Key('rail-content')), findsNothing);
        expect(find.byType(BCMediaSettings), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'no overflow at the worst-case leftover width (rail dragged to maxRailWidth, window at exactly wideBreakpoint)',
      (tester) async {
        await pumpRouted(
          tester,
          child: const BCMediaSettings(),
          enabled: true,
          size: Size(BCSpacesRailShell.wideBreakpoint, 900),
          railWidth: BCSpacesRailShell.maxRailWidth,
          rail: Container(key: const Key('rail-content')),
        );

        expect(find.byKey(const Key('rail-content')), findsOneWidget);
        expect(find.byType(BCMediaSettings), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  });
}
