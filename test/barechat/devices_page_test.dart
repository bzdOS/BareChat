// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-MISC-012 gap: renaming a device never checked for a name collision
// against any other device, and deleting a device never cleared its
// SharedPreferences rename-override key. Both fixes are exercised here via
// the top-level functions devices_page.dart extracts specifically for this
// (deviceNameCollides/clearDeviceNameOverride) — BCDevicesPage's own
// _load() hard-requires a live, logged-in BareChatBackend().userId, which
// no widget test here has, so the underlying logic is tested directly
// instead of through the full widget.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/devices_page.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/l10n/l10n_en.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../mocks/mock_matrix_backend.dart';

BCDevice device(String id, {String? displayName, bool verified = false}) =>
    BCDevice(deviceId: id, displayName: displayName, isVerified: verified);

void main() {
  // covers: REQ-MISC-012
  group('deviceNameCollides', () {
    test('true when another device already has the exact same name', () {
      final devices = [
        device('A', displayName: "Bob's Phone"),
        device('B', displayName: 'Work laptop'),
      ];
      expect(
        deviceNameCollides(
          devices: devices,
          overrides: const {},
          excludingDeviceId: 'B',
          candidateName: "Bob's Phone",
        ),
        isTrue,
      );
    });

    test('is case-insensitive', () {
      final devices = [
        device('A', displayName: "Bob's Phone"),
        device('B', displayName: 'Work laptop'),
      ];
      expect(
        deviceNameCollides(
          devices: devices,
          overrides: const {},
          excludingDeviceId: 'B',
          candidateName: "bob's phone",
        ),
        isTrue,
      );
    });

    test(
      'ignores its own current name (renaming to the same name is not a collision)',
      () {
        final devices = [device('A', displayName: "Bob's Phone")];
        expect(
          deviceNameCollides(
            devices: devices,
            overrides: const {},
            excludingDeviceId: 'A',
            candidateName: "Bob's Phone",
          ),
          isFalse,
        );
      },
    );

    test(
      'checks a SharedPreferences override name, not just the raw displayName',
      () {
        final devices = [
          device('A', displayName: 'original-name-A'),
          device('B', displayName: 'original-name-B'),
        ];
        // Device A was renamed (via the override map) to "Renamed" — a
        // second device trying to rename to "Renamed" should collide with
        // that override, even though A's raw displayName never changed.
        expect(
          deviceNameCollides(
            devices: devices,
            overrides: const {'A': 'Renamed'},
            excludingDeviceId: 'B',
            candidateName: 'Renamed',
          ),
          isTrue,
        );
      },
    );

    test('false when the name is not used by any other device', () {
      final devices = [
        device('A', displayName: "Bob's Phone"),
        device('B', displayName: 'Work laptop'),
      ];
      expect(
        deviceNameCollides(
          devices: devices,
          overrides: const {},
          excludingDeviceId: 'B',
          candidateName: 'Something else entirely',
        ),
        isFalse,
      );
    });

    test(
      'falls back to the device id when neither override nor displayName exist',
      () {
        final devices = [device('device-id-xyz', displayName: null)];
        expect(
          deviceNameCollides(
            devices: devices,
            overrides: const {},
            excludingDeviceId: 'other',
            candidateName: 'device-id-xyz',
          ),
          isTrue,
        );
      },
    );
  });

  // covers: REQ-MISC-012
  group('clearDeviceNameOverride', () {
    test(
      'removes the device_name_<id> key so a deleted device leaves no stale override behind',
      () async {
        SharedPreferences.setMockInitialValues({
          'device_name_to-delete': 'My old phone',
          'device_name_keep-me': 'Untouched',
        });

        await clearDeviceNameOverride('to-delete');

        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getString('device_name_to-delete'), isNull);
        expect(prefs.getString('device_name_keep-me'), 'Untouched');
      },
    );

    test(
      'is a no-op (does not throw) when there was no override to begin with',
      () async {
        SharedPreferences.setMockInitialValues({});
        await clearDeviceNameOverride('never-renamed');
        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getString('device_name_never-renamed'), isNull);
      },
    );
  });

  // REQ-PLAT-025: the device row's leading verified-state icon
  // (Icons.verified_user / Icons.devices) had no Tooltip at all, while its
  // siblings in the same tile (the "verified"/"report" icons in the title
  // Row, and the "current session" dot) all do. Same testability
  // constraint as deviceNameCollides above — driving this through the real
  // widget isn't practical, so the pure label function is tested directly.
  // covers: REQ-PLAT-025
  group('deviceVerifiedTooltip (REQ-PLAT-025)', () {
    // Uses the plain English L10nEn instance directly (no BuildContext
    // required — see l10n_en.dart) since this pure function is tested
    // outside the widget tree for the same reason deviceNameCollides is
    // (see the file-header comment above): the underlying logic is
    // exercised directly rather than through BCDevicesPage's own _load(),
    // which hard-requires a live, logged-in BareChatBackend().userId.
    final l10n = L10nEn();

    test('labels a verified device', () {
      expect(deviceVerifiedTooltip(l10n, true), 'Verified device');
    });

    test('labels an unverified device', () {
      expect(deviceVerifiedTooltip(l10n, false), 'Unverified device');
    });
  });

  // REQ-E2EE-001: verificationConfirm() asserts a security-relevant fact
  // ("these emoji matched") to the other device. Before this fix, a failed
  // call was swallowed by `catch (_) {}` with nothing shown to the user —
  // they tapped "They match" and the dialog just quietly stopped acting,
  // while the device was never actually confirmed as verified. This proves
  // the failure is now surfaced, not silently eaten.
  group(
    'BCSasVerificationDialog: a failed confirm/mismatch is surfaced, not swallowed',
    () {
      late MockMatrixBackend mock;

      setUp(() {
        mock = MockMatrixBackend();
        when(() => mock.verificationStatus()).thenAnswer(
          (_) async => {
            'phase': 'emoji',
            'emojis': ['🐶 Dog', '🎉 Party'],
          },
        );
        BareChatBackend.injectTestBackend(mock);
      });

      tearDown(() => BareChatBackend.resetBackend());

      Future<void> pumpDialog(WidgetTester tester) async {
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            home: Scaffold(
              body: BCSasVerificationDialog(backend: BareChatBackend()),
            ),
          ),
        );
        await tester.pump();
        await tester.pump();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 600));
        await tester.pump();
      }

      testWidgets(
        'verificationConfirm() failure shows an error instead of silently doing nothing',
        (tester) async {
          when(
            () => mock.verificationConfirm(),
          ).thenThrow(Exception('connection reset'));

          await pumpDialog(tester);
          expect(find.text('They Match'), findsOneWidget);

          await tester.tap(find.text('They Match'));
          await tester.pump();
          await tester.pump();

          expect(
            find.textContaining("Couldn't complete verification"),
            findsOneWidget,
          );
          expect(find.textContaining('connection reset'), findsOneWidget);
          verify(() => mock.verificationConfirm()).called(1);
        },
      );

      testWidgets(
        'verificationMismatch() failure shows an error instead of silently doing nothing',
        (tester) async {
          when(
            () => mock.verificationMismatch(),
          ).thenThrow(Exception('server rejected'));

          await pumpDialog(tester);
          expect(find.text("They Don't Match"), findsOneWidget);

          await tester.tap(find.text("They Don't Match"));
          await tester.pump();
          await tester.pump();

          expect(
            find.textContaining("Couldn't complete verification"),
            findsOneWidget,
          );
          expect(find.textContaining('server rejected'), findsOneWidget);
          verify(() => mock.verificationMismatch()).called(1);
        },
      );
    },
  );

  testWidgets('the device this session runs as is the one marked', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(1200, 6000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final backend = MockMatrixBackend();
    when(() => backend.getDevices(any())).thenAnswer(
      (_) async => [
        BCDevice.fromJson({'device_id': 'OTHER'}),
        BCDevice.fromJson({'device_id': 'HERE', 'is_current': true}),
      ],
    );
    when(() => backend.verificationIncoming()).thenAnswer((_) async => []);
    BareChatBackend.injectTestBackend(backend);
    addTearDown(BareChatBackend.resetBackend);
    await tester.pumpWidget(
      const MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: BCDevicesPage(),
      ),
    );
    await tester.pumpAndSettle();
    final marked = tester
        .widgetList<Tooltip>(find.byType(Tooltip))
        .where((t) => t.message == L10nEn().devicesThisDeviceNowTooltip);
    expect(marked.length, 1);
  });
}
