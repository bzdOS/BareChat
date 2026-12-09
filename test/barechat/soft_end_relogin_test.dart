// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// A soft session end (the core keeps the account, the token is dead) goes to
// the sign-in screen for THAT account: the user id and homeserver are filled
// in, nothing is wiped, and the prefill applies once.
import 'dart:async';

import 'package:barechat/barechat/app/account_manager.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/sync_core_state.dart';
import 'package:barechat/barechat/features/session_end_router.dart';
import 'package:barechat/barechat/ui/login.dart';
import 'package:barechat/config/setting_keys.dart' as cfg;
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../mocks/mock_matrix_backend.dart';

Widget _app() => const MaterialApp(
  localizationsDelegates: L10n.localizationsDelegates,
  supportedLocales: L10n.supportedLocales,
  home: BCLogin(),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'barechat_last_homeserver': 'https://other.example',
    });
    FlutterSecureStorage.setMockInitialValues(<String, String>{});
    await cfg.AppSettings.init(loadWebConfigFile: false);
    AccountManager.resetForTest();
    BareChatBackend.enableTestMode();
    final b = MockMatrixBackend();
    b.fakeLogin('alice', 'https://example.org');
    BareChatBackend.injectTestBackend(b);
    await AccountManager().load();
    await AccountManager().addAccount(
      userId: '@alice:example.org',
      homeserver: 'https://example.org',
    );
  });

  tearDown(() {
    AccountManager.resetForTest();
    BareChatBackend.resetBackend();
    BareChatBackend.disableTestMode();
  });

  test('soft end: keep-account route runs with the prefill, no wipe', () async {
    final c = StreamController<BCSessionEnd>.broadcast();
    var wiped = 0;
    var keep = 0;
    final sub = routeOnSessionEnd(
      signal: c.stream,
      endSession: () async => wiped++,
      goToSignIn: () {},
      goToSignInKeepAccount: (_) {
        keep++;
        // the same call lib/main.dart makes
        AccountManager().beginReauth(BareChatBackend().userId);
      },
    );
    c.add(const BCSessionEnd(keepAccount: true, reason: 'unknown_token'));
    await Future<void>.delayed(Duration.zero);
    expect((wiped, keep), (0, 1));
    expect(AccountManager().pendingReauth?.userId, '@alice:example.org');
    expect(AccountManager().pendingReauth?.homeserver, 'https://example.org');
    expect(AccountManager().accounts, hasLength(1));
    await sub.cancel();
    await c.close();
  });

  testWidgets('sign-in screen shows the account id and server, once', (
    tester,
  ) async {
    expect(AccountManager().beginReauth('@alice:example.org'), isTrue);
    await tester.pumpWidget(_app());
    await tester.pumpAndSettle();
    final fields = tester
        .widgetList<EditableText>(find.byType(EditableText))
        .map((e) => e.controller.text)
        .toList();
    expect(fields, contains('@alice:example.org'));
    expect(fields, contains('https://example.org'));
    expect(
      fields,
      isNot(contains('https://other.example')),
      reason: 'the account\'s own server wins over the remembered one',
    );
    expect(AccountManager().pendingReauth, isNull, reason: 'applies once');
  });

  test('beginReauth for an unknown account sets nothing', () {
    expect(AccountManager().beginReauth('@nobody:example.org'), isFalse);
    expect(AccountManager().pendingReauth, isNull);
  });
}
