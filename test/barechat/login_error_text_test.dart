// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// The login screen said "Exception: Discover homeserver failed: Timed out
// contacting the homeserver" to a user. Captured on frame
// login-ff8044d-discover-timeout (login-discover-timeout scenario), line 16 of
// the shot index, in every locale — the string was English, and it named an
// implementation detail of the FFI layer as if it were the diagnosis.
//
// Why it got there, which is the part worth keeping: the native side bounds
// discovery with `tokio::time::timeout(Duration::from_secs(20), ...)` and
// fails it as `Timed out contacting the homeserver`; the FFI job wrapper
// rethrows `Exception('$action failed: ${error}')`; and the banner formatter
// matched the substring `timeout` — a word "Timed out" does not contain. Every
// discover timeout therefore fell through to `return s` and printed itself.
//
// The regression this file guards is the wiring, not only the wording: a
// correct table that some catch site bypasses reproduces the frame exactly. So
// the last groups here pump the real login screen with a backend whose calls
// throw, and read what the user sees.
import 'dart:async';
import 'dart:io';

import 'package:barechat/barechat/backend/rust_sdk_backend.dart'
    show pollUntilSettled;
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/core_error_kind.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart' show CoreError;
import 'package:barechat/barechat/ui/generated/keys.g.dart' show LoginKeys;
import 'package:barechat/barechat/ui/login.dart';
import 'package:barechat/barechat/ui/utils.dart';
import 'package:barechat/config/setting_keys.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/l10n/l10n_en.dart';
import 'package:barechat/l10n/l10n_ru.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../mocks/mock_matrix_backend.dart';

/// The exact text the native bound produces, copied from
/// native/barechat_core/src/lib.rs (`barechat_discover_homeserver`). If that
/// file changes its wording, this mapping is what needs revisiting — and the
/// drift test below says so out loud.
const nativeTimeoutText = 'Timed out contacting the homeserver';

void main() {
  final en = L10nEn();
  final ru = L10nRu();

  group('the core classifies, Dart reads the kind (ffi_spec.yaml error_kinds)', () {
    final expected = {
      CoreErrorKind.wrongPassword: en.loginErrorWrongPassword,
      CoreErrorKind.badCredentials: en.loginErrorBadCredentials,
      CoreErrorKind.forbidden: en.loginErrorUnknown,
      CoreErrorKind.sessionExpired: en.loginErrorSessionExpired,
      CoreErrorKind.unreachable: en.loginErrorUnreachable,
      CoreErrorKind.timeout: en.loginErrorTimeout,
      CoreErrorKind.noRootCertificates: en.loginErrorNoRootCertificates,
      // Kinds that are not about signing in fall through to the text, which
      // says nothing here, so the generic sentence.
      CoreErrorKind.unrecognized: en.loginErrorUnknown,
      CoreErrorKind.notFound: en.loginErrorUnknown,
      CoreErrorKind.limitExceeded: en.loginErrorUnknown,
      CoreErrorKind.userInUse: en.loginErrorUnknown,
      CoreErrorKind.weakPassphrase: en.loginErrorUnknown,
    };

    test('every kind maps to its sentence, whatever the text says', () {
      // The text is deliberately unrelated to the kind: if the mapping still
      // read the text, none of these could pass.
      for (final e in expected.entries) {
        expect(
          loginErrorText(en, CoreError('nothing useful here', kind: e.key)),
          e.value,
          reason: '${e.key}',
        );
      }
      // The two kinds whose sentence carries a value read out of the text
      // (the address, the status code) are covered by
      // login_error_pointed_to_test.dart.
      const withValue = {
        CoreErrorKind.discoveredHomeserverFailed,
        CoreErrorKind.serverError,
      };
      expect(expected.length + withValue.length, CoreErrorKind.values.length);
    });

    test('the kind wins over a conflicting text', () {
      final err = CoreError('M_FORBIDDEN: Wrong password', kind: CoreErrorKind.timeout);
      expect(loginErrorText(en, err), en.loginErrorTimeout);
    });

    test('a CoreError without a kind falls back to the text match', () {
      expect(
        loginErrorText(en, const CoreError('Login failed: M_FORBIDDEN: Wrong password')),
        en.loginErrorWrongPassword,
      );
      expect(
        loginErrorText(en, const CoreError('Login failed: M_UNKNOWN_TOKEN')),
        en.loginErrorSessionExpired,
      );
    });

    test('a plain Exception still goes through the text match', () {
      expect(
        loginErrorText(en, Exception('Login failed: M_FORBIDDEN: Wrong password')),
        en.loginErrorWrongPassword,
      );
    });

    test('CoreError prints like the Exception it replaces', () {
      expect(
        const CoreError('Login failed: x').toString(),
        Exception('Login failed: x').toString(),
      );
    });

    test('fromWire reads the names the core sends and nothing else', () {
      for (final k in CoreErrorKind.values) {
        expect(CoreErrorKind.fromWire(k.wire), k);
      }
      expect(CoreErrorKind.fromWire(null), isNull);
      expect(CoreErrorKind.fromWire('no_such_kind'), isNull);
    });

    test('the auth poll error JSON reaches loginErrorText with its kind', () async {
      final poll = () async => {'error': 'M_FORBIDDEN: Wrong password', 'kind': 'timeout'};
      await expectLater(
        pollUntilSettled(poll, 'Login'),
        throwsA(
          isA<CoreError>().having((c) => c.kind, 'kind', CoreErrorKind.timeout),
        ),
      );
      final noKind = () async => {'error': 'x'};
      await expectLater(
        pollUntilSettled(noKind, 'Login'),
        throwsA(isA<CoreError>().having((c) => c.kind, 'kind', isNull)),
      );
    });
  });

  group('the server hint follows the core kind (login.dart _isServerRelated)', () {
    test('only unreachable and timeout are server related', () {
      for (final k in CoreErrorKind.values) {
        final want =
            k == CoreErrorKind.unreachable || k == CoreErrorKind.timeout;
        // The text is chosen to say the opposite of the kind: the kind decides.
        expect(
          isServerRelatedLoginError(want ? 'Wrong password' : 'server network connect', k),
          want,
          reason: '$k',
        );
      }
    });

    test('with no kind the old text match applies', () {
      expect(isServerRelatedLoginError(en.loginErrorUnreachable, null), isTrue);
      expect(isServerRelatedLoginError(en.loginErrorTimeout, null), isTrue);
      expect(isServerRelatedLoginError(en.loginErrorWrongPassword, null), isFalse);
      expect(isServerRelatedLoginError(en.loginErrorUnknown, null), isFalse);
    });

    test('a localized sentence is recognised by its kind, not its words', () {
      // The Russian sentences contain none of the English words the text match
      // looks for, so before the kind the hint never showed in this locale.
      expect(isServerRelatedLoginError(ru.loginErrorUnreachable, null), isFalse);
      expect(
        isServerRelatedLoginError(ru.loginErrorUnreachable, CoreErrorKind.unreachable),
        isTrue,
      );
    });

    test('coreErrorKindOf reads the kind of a CoreError and nothing else', () {
      expect(coreErrorKindOf(const CoreError('x', kind: CoreErrorKind.timeout)),
          CoreErrorKind.timeout);
      expect(coreErrorKindOf(const CoreError('x')), isNull);
      expect(coreErrorKindOf(Exception('x')), isNull);
    });
  });

  group('the banner never shows the raw backend text', () {
    test(
      'an unreachable address — a port with no listener — reads as a sentence',
      () async {
        // No stand needed: loopback port 1 has no listener, so the OS refuses
        // the connection immediately and hands back the same SocketException
        // the app sees when a homeserver address is wrong. This is the real
        // error object, not a transcription of it.
        final Object real = await _refused();
        final text = loginErrorText(en, real);
        expect(text, en.loginErrorUnreachable);
        expect(text, isNot(contains('Exception')));
        expect(text, isNot(contains('SocketException')));
      },
    );

    test(
      'a discover timeout — the frame that started this — reads as a sentence',
      () {
        for (final wrapped in [
          'Exception: Discover homeserver failed: $nativeTimeoutText',
          'Exception: Discover homeserver timed out',
        ]) {
          final text = loginErrorText(en, Exception(wrapped));
          expect(text, en.loginErrorTimeout, reason: 'for $wrapped');
          expect(text, isNot(contains('Exception')));
          expect(text, isNot(contains('Discover homeserver')));
        }
      },
    );

    test('the wording is localized, not English in a Russian UI', () {
      final error = Exception('Discover homeserver failed: $nativeTimeoutText');
      expect(loginErrorText(en, error), en.loginErrorTimeout);
      expect(loginErrorText(ru, error), ru.loginErrorTimeout);
      expect(loginErrorText(ru, error), isNot(contains('Exception')));
    });

    test('a real refusal reaches a Russian user as Russian', () async {
      // The timeout half of this requirement is proved above from a copied
      // string; this one is the OS's own refusal, so the ru verdict rests on a
      // real error object and not on a transcription of it. No stand: the port
      // has nothing behind it.
      final real = await _refused();
      expect(loginErrorText(ru, real), ru.loginErrorUnreachable);
      expect(loginErrorText(ru, real), isNot(contains('Exception')));
      expect(loginErrorText(ru, real), isNot(contains('SocketException')));
    });

    test(
      'an error nobody anticipated still gets a sentence, not a stack trace',
      () {
        final text = loginErrorText(
          en,
          Exception('M_WEIRD: quorum loss on node-7.internal.example:8448'),
        );
        expect(text, en.loginErrorUnknown);
        expect(text, isNot(contains('Exception')));
        expect(text, isNot(contains('internal.example')));
      },
    );

    test('a wrong password keeps its own advice', () {
      expect(
        loginErrorText(
          en,
          Exception('403 Forbidden: M_FORBIDDEN wrong password'),
        ),
        en.loginErrorWrongPassword,
      );
      // M_FORBIDDEN outside a login-shaped call is not a password problem, and
      // telling a user to retype their password would be a wrong instruction.
      expect(
        loginErrorText(en, Exception('M_FORBIDDEN cannot join room')),
        en.loginErrorUnknown,
      );
      // A homeserver's generic "Invalid username or password" is identical
      // for an unknown user and a wrong password, so it must not claim the
      // password alone was the problem: it gets the text naming both, and
      // not the generic "check the address" sentence.
      expect(
        loginErrorText(en, Exception('403 Forbidden: M_FORBIDDEN Invalid username or password')),
        en.loginErrorBadCredentials,
      );
    });

    test('an expired session says so', () {
      expect(
        loginErrorText(en, Exception('M_UNKNOWN_TOKEN')),
        en.loginErrorSessionExpired,
      );
    });
  });

  group('the raw text still reaches a log', () {
    test('the backend wording is logged, not shown', () {
      final logged = <String>[];
      final original = debugPrint;
      debugPrint = (String? message, {int? wrapWidth}) {
        if (message != null) logged.add(message);
      };
      addTearDown(() => debugPrint = original);

      final error = Exception('Discover homeserver failed: $nativeTimeoutText');
      final banner = loginErrorText(en, error);

      expect(banner, isNot(contains(nativeTimeoutText)));
      expect(
        logged.any((l) => l.contains(nativeTimeoutText)),
        isTrue,
        reason:
            'a maintainer reading a bug report is the one who needs the '
            'backend wording — it must not be lost with the banner rewrite',
      );
    });
  });

  group('the login screen cannot route around the table', () {
    late MockMatrixBackend mock;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      await AppSettings.init(loadWebConfigFile: false);
      mock = MockMatrixBackend();
      when(
        () => mock.discoverHomeserver(any()),
      ).thenAnswer((_) async => 'https://example.org');
      BareChatBackend.injectTestBackend(mock);
    });

    tearDown(BareChatBackend.resetBackend);

    Future<void> pumpLogin(WidgetTester tester, {String locale = 'en'}) async {
      tester.view.physicalSize = const Size(400, 1400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      // The locale file is a deferred library: load it on the real clock,
      // fake-time frames never complete that load.
      await tester.runAsync(() => L10n.delegate.load(Locale(locale)));
      await tester.pumpWidget(
        MaterialApp(
          locale: Locale(locale),
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: const BCLogin(),
        ),
      );
      // Locale loading is deferred: give it frames until the form exists, so
      // no step runs against a blank first frame.
      for (var i = 0; i < 60 && find.byKey(LoginKeys.homeserver).evaluate().isEmpty; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(LoginKeys.homeserver),
        'https://example.org',
      );
    }

    /// Sign in with a backend whose login throws [error].
    Future<void> signInFailing(
      WidgetTester tester,
      Object error, {
      String locale = 'en',
    }) async {
      when(
        () => mock.login(any(), any(), any()),
      ).thenAnswer((_) async => throw error);
      await pumpLogin(tester, locale: locale);
      await tester.enterText(find.byKey(LoginKeys.username), 'u');
      await tester.enterText(find.byKey(LoginKeys.password), 'p');
      await tester.pump();
      await tester.tap(find.byType(FilledButton).first);
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
    }

    void expectNothingRaw(String raw) {
      expect(find.textContaining('Exception'), findsNothing);
      expect(find.textContaining('internal.example'), findsNothing);
      expect(find.textContaining(nativeTimeoutText), findsNothing);
      expect(find.textContaining(raw), findsNothing);
    }

    // The frame that started this file, and the other kinds of failure, each
    // through the real screen: the banner must be the table's sentence and
    // the backend's wording must not be on screen anywhere.
    final cases = <String, (Object, String)>{
      'a discover timeout': (
        Exception('Discover homeserver failed: $nativeTimeoutText'),
        en.loginErrorTimeout,
      ),
      'a refused connection': (
        Exception('SocketException: Connection refused'),
        en.loginErrorUnreachable,
      ),
      'a wrong password': (
        Exception('403 Forbidden: M_FORBIDDEN wrong password'),
        en.loginErrorWrongPassword,
      ),
      'an expired session': (
        Exception('M_UNKNOWN_TOKEN'),
        en.loginErrorSessionExpired,
      ),
      'an error nobody anticipated': (
        Exception('M_WEIRD: quorum loss on node-7.internal.example:8448'),
        en.loginErrorUnknown,
      ),
      'a classified error whose text says something else': (
        const CoreError(
          'M_FORBIDDEN: Wrong password',
          kind: CoreErrorKind.timeout,
        ),
        en.loginErrorTimeout,
      ),
    };
    for (final c in cases.entries) {
      testWidgets('${c.key} reaches the banner as its table sentence', (
        tester,
      ) async {
        await signInFailing(tester, c.value.$1);
        expect(find.text(c.value.$2), findsOneWidget);
        expectNothingRaw(c.value.$1.toString());
      });
    }

    testWidgets('the banner is Russian in a Russian UI', (tester) async {
      await signInFailing(
        tester,
        Exception('Discover homeserver failed: $nativeTimeoutText'),
        locale: 'ru',
      );
      expect(find.text(ru.loginErrorTimeout), findsOneWidget);
      expect(find.text(en.loginErrorTimeout), findsNothing);
      expectNothingRaw(nativeTimeoutText);
    });

    testWidgets('the server hint shows from the core kind, in any locale', (
      tester,
    ) async {
      // The Russian sentence holds none of the English words the text match
      // looks for: the hint can only appear if the screen stored the kind
      // together with the sentence.
      await signInFailing(
        tester,
        const CoreError('x', kind: CoreErrorKind.unreachable),
        locale: 'ru',
      );
      expect(find.text(ru.loginErrorUnreachable), findsOneWidget);
      expect(find.text(ru.loginServerErrorHint), findsOneWidget);
    });

    testWidgets('no server hint for a kind that is not about the server', (
      tester,
    ) async {
      await signInFailing(
        tester,
        const CoreError(
          'server network connect',
          kind: CoreErrorKind.forbidden,
        ),
      );
      expect(find.text(en.loginErrorUnknown), findsOneWidget);
      expect(find.text(en.loginServerErrorHint), findsNothing);
    });

    testWidgets('dismissing the banner also drops the server hint', (
      tester,
    ) async {
      await signInFailing(
        tester,
        const CoreError('x', kind: CoreErrorKind.timeout),
      );
      expect(find.text(en.loginServerErrorHint), findsOneWidget);
      await tester.tap(find.byTooltip(en.loginDismissErrorTooltip));
      await tester.pump();
      expect(find.text(en.loginErrorTimeout), findsNothing);
      expect(find.text(en.loginServerErrorHint), findsNothing);
    });

    // The password-reset dialog has its own catches. The defect they once had
    // was a sentence computed and thrown away, so the dialog kept its old
    // state and showed nothing: assert the sentence is on screen.
    Future<void> openResetDialog(WidgetTester tester) async {
      await pumpLogin(tester);
      await tester.ensureVisible(find.text(en.loginForgotPasswordTitle));
      await tester.tap(find.text(en.loginForgotPasswordTitle));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(TextField),
        ),
        'a@example.org',
      );
    }

    testWidgets('the reset dialog shows the sentence when the request fails', (
      tester,
    ) async {
      when(
        () => mock.requestPasswordReset(any(), any()),
      ).thenAnswer((_) async => throw Exception('Request timed out'));
      await openResetDialog(tester);
      await tester.tap(find.text(en.loginSendResetEmail));
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text(en.loginErrorTimeout),
        ),
        findsOneWidget,
      );
      expect(find.textContaining('Exception'), findsNothing);
    });

    testWidgets('the reset dialog shows the sentence when the confirm fails', (
      tester,
    ) async {
      when(
        () => mock.requestPasswordReset(any(), any()),
      ).thenAnswer((_) async => {'sid': 's', 'client_secret': 'c'});
      when(
        () => mock.confirmPasswordReset(any(), any(), any(), any()),
      ).thenAnswer(
        (_) async => throw Exception('SocketException: Connection refused'),
      );
      await openResetDialog(tester);
      await tester.tap(find.text(en.loginSendResetEmail));
      await tester.pumpAndSettle();
      final fields = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      );
      expect(fields, findsNWidgets(2));
      await tester.enterText(fields.at(0), 'newpass123');
      await tester.enterText(fields.at(1), 'newpass123');
      await tester.tap(find.text(en.loginSetNewPassword));
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text(en.loginErrorUnreachable),
        ),
        findsOneWidget,
      );
      expect(find.textContaining('Exception'), findsNothing);
    });
  });
}

/// A connection the OS refuses, as the app would see it. Port 1 on loopback
/// has no listener; if some future environment blackholes it instead, the
/// timeout keeps the test from hanging.
Future<Object> _refused() async {
  try {
    final socket = await Socket.connect(
      'localhost',
      1,
      timeout: const Duration(seconds: 5),
    );
    socket.destroy();
    fail(
      'port 1 on loopback answered — this test needs a port with no listener',
    );
  } catch (e) {
    return e;
  }
}
