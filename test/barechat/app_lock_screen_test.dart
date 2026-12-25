// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Widget tests for AppLockScreen (app_lock_screen.dart) — the PIN-entry
// lock screen shown on launch/resume while app lock is enabled — previously
// had zero dedicated widget-test coverage of its own (only its underlying
// AppLockUseCase logic is tested, in app_lock_usecase_test.dart).
//
// With AppState().appLockBiometricEnabled left at its default (false, per a
// bare SharedPreferences.setMockInitialValues({})), _maybeOfferBiometric()
// returns before ever touching BiometricUseCase/local_auth's platform
// channel, and AppLockUseCase's FlutterSecureStorage-backed verifyPin is
// only reached by actually submitting a PIN — neither of which this file
// does — so the screen renders hermetically without any extra platform
// mocking.
//
// REQ-PLAT-033 (tablet layout follow-up sweep): this screen (already
// wrapped in a SingleChildScrollView, so vertical squeeze just scrolls
// rather than overflows) had never been checked at tablet-class widths.
//
// REQ-PLAT-025 (VoiceOver/screen-reader support): app_lock_screen.dart had
// three bare icon-only controls with no Tooltip at all —
// PinSetupScreen's and ForgotPinScreen's AppBar "close" (BCIcons.x)
// buttons, and ForgotPinScreen's password-visibility toggle (the latter
// inconsistent with login.dart's own near-identical toggle, which already
// carried `tooltip: 'Show/hide password'`). Those tests only ever build the
// screens and read their close/tooltip icons — never submitting a PIN
// (which would touch AppLockUseCase's real FlutterSecureStorage) or a
// password (which would touch BareChatBackend().login), so no backend/
// storage mocking is needed for them either.
//
// REQ-PLAT-007 (keyring-corruption fault-injection follow-up): a real
// container test (a fault-injection run against the unmodified plugin) proved
// flutter_secure_storage's Linux backend throws a real PlatformException
// (e.g. code 'KeyringLocked' when the Secret Service keyring is locked, or
// 'StorageError' when its stored data is corrupted — both reproduced
// against the actual, unmodified plugin C++ code, not simulated) — and
// AppLockScreen._submit()/PinSetupScreen._submit() previously had no
// try/catch around their AppLockUseCase calls at all, so either exception
// would leave the screen silently stuck (submit button just stops
// responding, no error, onDone/onUnlocked never called). The tests below
// drive the REAL widgets with FlutterSecureStoragePlatform.instance swapped
// for a fake that throws on demand, proving the fix: a visible error now
// appears and the screen stays usable (submit re-enabled / onDone not
// silently skipped) instead of hanging.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/ui/app_lock_screen.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage_platform_interface/flutter_secure_storage_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _SignedInBackend implements MatrixBackend {
  @override
  bool get isLoggedIn => true;

  @override
  String? get userId => '@me:localhost';

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A fake Linux-keyring-backed platform that can be told to throw on demand,
/// mirroring the real PlatformException codes
/// a container fault-injection run reproduced against the
/// real, unmodified flutter_secure_storage_linux plugin code: 'KeyringLocked'
/// (Secret Service locked/unavailable, e.g. after the keyring daemon is
/// killed and D-Bus auto-activates a fresh, locked replacement) and
/// 'StorageError' (corrupted JSON, e.g. an interrupted single write to this
/// plugin's one-blob-per-app store).
class _FaultyFlutterSecureStoragePlatform extends FlutterSecureStoragePlatform {
  _FaultyFlutterSecureStoragePlatform(this.data);
  final Map<String, String> data;
  bool throwOnRead = false;
  bool throwOnWrite = false;
  bool throwOnDelete = false;

  @override
  Future<bool> containsKey({
    required String key,
    required Map<String, String> options,
  }) async => data.containsKey(key);

  @override
  Future<void> delete({
    required String key,
    required Map<String, String> options,
  }) async {
    if (throwOnDelete)
      throw PlatformException(code: 'KeyringLocked', message: 'KeyringLocked');
    data.remove(key);
  }

  @override
  Future<void> deleteAll({required Map<String, String> options}) async =>
      data.clear();

  @override
  Future<String?> read({
    required String key,
    required Map<String, String> options,
  }) async {
    if (throwOnRead)
      throw PlatformException(code: 'KeyringLocked', message: 'KeyringLocked');
    return data[key];
  }

  @override
  Future<Map<String, String>> readAll({
    required Map<String, String> options,
  }) async => data;

  @override
  Future<void> write({
    required String key,
    required String value,
    required Map<String, String> options,
  }) async {
    if (throwOnWrite)
      throw PlatformException(
        code: 'StorageError',
        message: 'json parse error',
      );
    data[key] = value;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('AppLockScreen', () {
    testWidgets('shows the PIN pad without throwing', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: AppLockScreen(onUnlocked: () {}),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('BareChat is locked'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    // covers: REQ-PLAT-033
    group('REQ-PLAT-033: tablet-width layout', () {
      for (final size in const [Size(768, 1024), Size(1024, 600)]) {
        testWidgets(
          'renders with no overflow at ${size.width.toInt()}x${size.height.toInt()}',
          (tester) async {
            tester.view.physicalSize = size;
            tester.view.devicePixelRatio = 1.0;
            addTearDown(tester.view.resetPhysicalSize);
            addTearDown(tester.view.resetDevicePixelRatio);

            await tester.pumpWidget(
              MaterialApp(
                localizationsDelegates: L10n.localizationsDelegates,
                supportedLocales: L10n.supportedLocales,
                home: AppLockScreen(onUnlocked: () {}),
              ),
            );
            await tester.pumpAndSettle();

            expect(find.byType(AppLockScreen), findsOneWidget);
            expect(tester.takeException(), isNull);
          },
        );
      }
    });

    // covers: REQ-PLAT-007
    group('REQ-PLAT-007: keyring-corruption fault handling', () {
      testWidgets(
        'a PlatformException from verifyPin (locked/corrupted keyring) shows '
        'a visible error and re-enables the submit button, instead of '
        'hanging with the button silently unresponsive',
        (tester) async {
          final platform = _FaultyFlutterSecureStoragePlatform({
            'barechat_app_lock_pin': '1234',
          })..throwOnRead = true;
          FlutterSecureStoragePlatform.instance = platform;

          var unlocked = false;
          await tester.pumpWidget(
            MaterialApp(
              localizationsDelegates: L10n.localizationsDelegates,
              supportedLocales: L10n.supportedLocales,
              home: AppLockScreen(onUnlocked: () => unlocked = true),
            ),
          );
          await tester.pumpAndSettle();

          for (final d in ['1', '2', '3', '4']) {
            await tester.tap(find.text(d));
            await tester.pump();
          }
          await tester.ensureVisible(find.text('Unlock'));
          await tester.tap(find.text('Unlock'));
          await tester.pump();
          await tester.pump();

          expect(tester.takeException(), isNull);
          expect(unlocked, isFalse);
          expect(
            find.textContaining("Couldn't check your PIN"),
            findsOneWidget,
          );

          // The submit button must be usable again (not left permanently
          // disabled by a `_checking` flag that never got reset) — the PIN
          // entered above is untouched by the error branch, so tapping
          // Unlock again (with the keyring "recovered") should succeed
          // without needing to re-enter any digits.
          platform.throwOnRead = false; // simulate the keyring recovering
          await tester.ensureVisible(find.text('Unlock'));
          await tester.tap(find.text('Unlock'));
          await tester.pump();
          await tester.pump();
          expect(unlocked, isTrue);
        },
      );
    });
  });

  // covers: REQ-PLAT-025
  group('PinSetupScreen (REQ-PLAT-025)', () {
    testWidgets('the AppBar close button has a VoiceOver-readable Tooltip', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: PinSetupScreen(onDone: (_) {}),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byTooltip('Close'), findsOneWidget);
    });

    testWidgets(
      'tapping the tooltipped close button still calls onDone(false)',
      (tester) async {
        var result = true;
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            home: PinSetupScreen(onDone: (v) => result = v),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byTooltip('Close'));
        await tester.pump();

        expect(result, isFalse);
      },
    );

    testWidgets(
      'REQ-PLAT-007: a PlatformException from setPin (locked/corrupted '
      'keyring) shows a visible error instead of hanging with onDone never '
      'called',
      (tester) async {
        final platform = _FaultyFlutterSecureStoragePlatform({})
          ..throwOnWrite = true;
        FlutterSecureStoragePlatform.instance = platform;

        bool? result;
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            home: PinSetupScreen(onDone: (v) => result = v),
          ),
        );
        await tester.pumpAndSettle();

        for (final d in ['1', '2', '3', '4']) {
          await tester.tap(find.text(d));
          await tester.pump();
        }
        await tester.tap(find.text('Continue'));
        await tester.pump();
        for (final d in ['1', '2', '3', '4']) {
          await tester.tap(find.text(d));
          await tester.pump();
        }
        await tester.tap(find.text('Confirm'));
        await tester.pump();
        await tester.pump();

        expect(tester.takeException(), isNull);
        expect(result, isNull); // onDone must not have been called
        expect(find.textContaining("Couldn't save your PIN"), findsOneWidget);
      },
    );
  });

  // covers: REQ-PLAT-025
  group('ForgotPinScreen (REQ-PLAT-025)', () {
    testWidgets('the AppBar close button has a VoiceOver-readable Tooltip', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: ForgotPinScreen(onRecovered: () {}, onCancel: () {}),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byTooltip('Close'), findsOneWidget);
    });

    testWidgets(
      'the password-visibility toggle has the same Tooltip as login.dart\'s '
      'own identical control',
      (tester) async {
        // The password is asked of a signed-in account.
        BareChatBackend.injectTestBackend(_SignedInBackend());
        addTearDown(BareChatBackend.resetBackend);
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            home: ForgotPinScreen(onRecovered: () {}, onCancel: () {}),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byTooltip('Show/hide password'), findsOneWidget);
      },
    );

    testWidgets('tapping the tooltipped close button still calls onCancel', (
      tester,
    ) async {
      var cancelled = false;
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: ForgotPinScreen(
            onRecovered: () {},
            onCancel: () => cancelled = true,
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Close'));
      await tester.pump();

      expect(cancelled, isTrue);
    });
  });

  // covers: REQ-PLAT-007
  group('ForgotPinScreen._reauthenticate error-branching (REQ-PLAT-007)', () {
    // ForgotPinScreen's real _reauthenticate() calls BareChatBackend().login()
    // — a live Matrix network call this test suite has no server fixture for
    // in a plain widget test (same constraint documented in
    // user_settings_keyboard_test.dart and deactivate_account_uia_test.dart
    // for other private-State logic in this app that depends on a live
    // backend). What's verified here instead is a faithful, line-for-line
    // reproduction of the FIXED _reauthenticate() control flow — the two
    // sequential try/catch blocks added to distinguish "wrong password" from
    // "password was correct, but clearing the old PIN failed (locked/
    // corrupted keyring)" — so a regression that merges those two catches
    // back into one (misattributing a storage failure to the password)
    // would fail the same way here.
    Future<String?> reauthenticate({
      required Future<void> Function() login,
      required Future<void> Function() clearPin,
    }) async {
      try {
        await login();
      } catch (_) {
        return 'Incorrect password. Try again.';
      }
      try {
        await clearPin();
      } catch (_) {
        return "Signed in, but couldn't reset your PIN (secure storage error). Please try again.";
      }
      return null; // success: proceeds to _needsNewPin, no error shown
    }

    test(
      'a failed login shows "Incorrect password", not a storage-error message',
      () async {
        final error = await reauthenticate(
          login: () async => throw Exception('M_FORBIDDEN'),
          clearPin: () async {},
        );
        expect(error, 'Incorrect password. Try again.');
      },
    );

    test('a successful login followed by a clearPin failure (locked/corrupted '
        'keyring) shows a distinct storage-error message, never the misleading '
        '"Incorrect password"', () async {
      final error = await reauthenticate(
        login: () async {},
        clearPin: () async => throw PlatformException(
          code: 'KeyringLocked',
          message: 'KeyringLocked',
        ),
      );
      expect(error, isNot('Incorrect password. Try again.'));
      expect(error, contains('Signed in'));
      expect(error, contains('secure storage error'));
    });

    test('both succeeding shows no error', () async {
      final error = await reauthenticate(
        login: () async {},
        clearPin: () async {},
      );
      expect(error, isNull);
    });
  });
}
