// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import '../mocks/mock_matrix_backend.dart';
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
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'support/glyph_finder.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('login_error_pointed_to_test.dart', () {
    // A server whose .well-known names an address that answers 403 made login
    // show "Something went wrong. Check the address and try again." — the core's
    // error matched no branch. The core now names the address and the reason
    // (POINTED_TO_PREFIX in native/barechat_core/src/lib.rs); these tests pin how
    // loginErrorText turns that, and a plain HTTP 5xx, into a specific sentence.

    final en = L10nEn();
    final ru = L10nRu();
    // Exactly what the core's resolve_homeserver returns, as the job wrapper
    // rethrows it.
    const pointed =
        'Discover homeserver failed: The server pointed to http://hs.example, '
        'which does not answer (HTTP 403)';
    const fiveXx = 'the server returned an error: [502] <non-json bytes>';

    test('pointed-to failure names the address and the status (en, ru)', () {
      final e = CoreError(
        pointed,
        kind: CoreErrorKind.discoveredHomeserverFailed,
      );
      expect(
        loginErrorText(en, e),
        'The server pointed to http://hs.example, which does not answer (HTTP 403)',
      );
      expect(
        loginErrorText(ru, e),
        'Сервер указал адрес http://hs.example, он не отвечает (HTTP 403)',
      );
    });

    test(
      'pointed-to failure is recognised from the text when unclassified',
      () {
        expect(
          loginErrorText(en, Exception(pointed)),
          contains('http://hs.example'),
        );
        expect(
          loginErrorText(en, Exception(pointed)),
          isNot(en.loginErrorUnknown),
        );
      },
    );

    test('HTTP 5xx from the homeserver names the code (en, ru)', () {
      final e = CoreError(fiveXx, kind: CoreErrorKind.serverError);
      expect(loginErrorText(en, e), 'The server answers 502');
      expect(loginErrorText(ru, e), 'Сервер отвечает ошибкой 502');
      expect(loginErrorText(en, Exception(fiveXx)), 'The server answers 502');
      expect(friendlyError(e), 'The server answers 502');
    });

    test('a 4xx is not taken for a server error', () {
      expect(
        serverErrorStatus('the server returned an error: [404] x'),
        isNull,
      );
      expect(
        loginErrorText(en, Exception('the server returned an error: [404] x')),
        en.loginErrorUnknown,
      );
    });
  });

  group('login_confirmed_on_error_test.dart', () {
    // The "Verified: <server>" row must be cleared on any sign-in error
    // (timeout, unreachable, wrong password), so no stale confirmation shows.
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

    Future<void> submitWith(WidgetTester tester, Object loginError) async {
      when(
        () => mock.login(any(), any(), any()),
      ).thenAnswer((_) async => throw loginError);
      tester.view.physicalSize = const Size(400, 1400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        const MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: BCLogin(),
        ),
      );
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(LoginKeys.homeserver),
        'https://example.org',
      );
      await tester.enterText(find.byKey(LoginKeys.username), 'u');
      await tester.enterText(find.byKey(LoginKeys.password), 'p');
      await tester.pump();
      await tester.tap(find.byType(FilledButton).first);
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
    }

    testWidgets('a login timeout after a good server check drops Verified', (
      tester,
    ) async {
      await submitWith(tester, Exception('request timed out'));
      expect(find.textContaining('took too long to answer'), findsOneWidget);
      expect(find.textContaining('Verified:'), findsNothing);
    });

    testWidgets('a network error after a good server check drops Verified', (
      tester,
    ) async {
      await submitWith(
        tester,
        Exception('SocketException: Connection refused'),
      );
      expect(findGlyph(BCIcons.alert), findsWidgets);
      expect(find.textContaining('Verified:'), findsNothing);
    });

    testWidgets('a wrong password also drops Verified', (tester) async {
      await submitWith(tester, Exception('M_FORBIDDEN: wrong password'));
      expect(find.text('Wrong password — please try again'), findsOneWidget);
      expect(find.textContaining('Verified:'), findsNothing);
    });
  });
}
