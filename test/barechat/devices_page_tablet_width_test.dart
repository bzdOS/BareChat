// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-PLAT-048 (tablet listing/coverage follow-up to REQ-PLAT-033/048):
// BCDevicesPage had never been checked at tablet-class widths for
// clipping/overlap, and could not be pumped at all before this —
// `_BCDevicesPageState._load()` reads `_targetUserId` (which falls through to
// `BareChatBackend().userId`) as its very first statement, OUTSIDE any
// try/catch, so an uninitialized BareChatBackend() throws a
// LateInitializationError from the fire-and-forget `_load()` call
// `initState()` makes, before this page could ever be pumped — matching this
// requirement's own audit-entry citation of "devices_page.dart ... hard-
// require[s] a live backend call with no DI seam" exactly.
//
// The DI seam used is the one this codebase already established for this
// exact problem, not a new one: `BareChatBackend.injectTestBackend(mock)`
// (barechat_backend.dart's `@visibleForTesting` seam) with a
// `MockMatrixBackend` (test/mocks/mock_matrix_backend.dart, mocktail) — the
// same seam this file's own pre-existing "BCSasVerificationDialog" group and
// test/barechat/backup_page_test.dart's REQ-E2EE-011 group already use to
// mount a real, otherwise backend-dependent screen.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/devices_page.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../mocks/mock_matrix_backend.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('BCDevicesPage', () {
    late MockMatrixBackend mock;

    setUp(() async {
      // Ordering matters: SharedPreferences must be mocked before anything
      // that touches it — _load() awaits SharedPreferences.getInstance() —
      // see this suite's own established ordering rule (spaces_sidebar_test.dart).
      SharedPreferences.setMockInitialValues({});
      mock = MockMatrixBackend();
      mock.fakeLogin('tester', 'https://s.org');
      // A few devices with varying name lengths (one deliberately long) so
      // the tablet-width assertions below exercise the real per-row layout
      // (verified icon + name + "current session" badge), not an empty list.
      when(() => mock.getDevices(any())).thenAnswer(
        (_) async => [
          BCDevice(
            deviceId: 'DEVICEA',
            displayName: "Bob's Phone",
            isVerified: true,
          ),
          BCDevice(
            deviceId: 'DEVICEB',
            displayName:
                'A Genuinely Extremely Long Device Name From Some Third-Party Matrix Client',
            isVerified: false,
          ),
          BCDevice(
            deviceId: 'DEVICEC',
            displayName: 'Work Laptop',
            isVerified: true,
          ),
        ],
      );
      when(
        () => mock.crossSigningStatus(),
      ).thenAnswer((_) async => {'has_master': true});
      when(
        () => mock.backupState(),
      ).thenAnswer((_) async => '{"enabled": true}');
      when(() => mock.verificationIncoming()).thenAnswer((_) async => []);
      BareChatBackend.injectTestBackend(mock);
    });

    tearDown(() => BareChatBackend.resetBackend());

    // The device list is a plain `ListView(children: [...])` — REQ-PLAT-048's
    // own "sliver builds only what fits the viewport" pitfall still applies
    // (a fixed-children ListView is still backed by a SliverList, so its
    // RenderSliverList only lays out children within the viewport + cache
    // extent, regardless of the delegate being list- vs builder-based): the
    // help copy above the device rows is long enough that a device tile can
    // sit outside that extent at these sizes. `scrollUntilVisible` is this
    // suite's own established remedy (composer_narrow_width_overflow_test.dart
    // uses the same call for its own off-screen composer icon).
    Finder deviceListScrollable(WidgetTester tester) =>
        find.byType(Scrollable).first;

    testWidgets('mounts via the injected mock backend without crashing', (
      tester,
    ) async {
      await tester.pumpWidget(
        const MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: BCDevicesPage(),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(BCDevicesPage), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text("Bob's Phone"),
        300,
        scrollable: deviceListScrollable(tester),
      );
      expect(find.text("Bob's Phone"), findsOneWidget);
      expect(tester.takeException(), isNull);

      // ux-finding-class pitfall: _incomingPoll is a State-level
      // Timer.periodic never stopped by addTearDown alone (flutter_test's
      // pending-timer check runs before addTearDown fires) — replace the
      // tree so BCDevicesPage.dispose() cancels it before this test ends.
      await tester.pumpWidget(const SizedBox());
    });

    // covers: REQ-PLAT-048
    group('REQ-PLAT-048: tablet-width layout', () {
      for (final size in const [Size(768, 1024), Size(1024, 600)]) {
        testWidgets(
          'renders its device list with no overflow at ${size.width.toInt()}x${size.height.toInt()}',
          (tester) async {
            tester.view.physicalSize = size;
            tester.view.devicePixelRatio = 1.0;
            addTearDown(tester.view.resetPhysicalSize);
            addTearDown(tester.view.resetDevicePixelRatio);

            await tester.pumpWidget(
              const MaterialApp(
                localizationsDelegates: L10n.localizationsDelegates,
                supportedLocales: L10n.supportedLocales,
                home: BCDevicesPage(),
              ),
            );
            await tester.pumpAndSettle();

            expect(find.byType(BCDevicesPage), findsOneWidget);
            final longName = find.text(
              'A Genuinely Extremely Long Device Name From Some Third-Party Matrix Client',
            );
            await tester.scrollUntilVisible(
              longName,
              300,
              scrollable: deviceListScrollable(tester),
            );
            expect(longName, findsOneWidget);
            expect(tester.takeException(), isNull);

            // Same pending-timer pitfall as above.
            await tester.pumpWidget(const SizedBox());
          },
        );
      }
    });
  });
}
