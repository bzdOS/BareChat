// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/features/deep_links.dart';
import 'package:barechat/barechat/features/sso_attempt.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/login.dart';
import 'package:barechat/config/setting_keys.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/l10n/l10n_en.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../mocks/mock_matrix_backend.dart';
import 'support/glyph_finder.dart';

Uri answer(String redirect) => Uri.parse(redirect).replace(
  queryParameters: {...Uri.parse(redirect).queryParameters, 'loginToken': 't'},
);

final foreign = Uri.parse(
  'im.barechat://login-callback?state=other&loginToken=t',
);

/// The process ends and starts again: the storage is what is left.
void restart() => SsoAttempt.debugForgetMemory();

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    SsoAttempt.debugForgetMemory();
  });
  tearDown(() {
    SsoAttempt.now = DateTime.now;
    DeepLinkHandler.instance.takeUnheardSsoCallback();
    DeepLinkHandler.instance.resumeSignIn = null;
    BareChatBackend.resetBackend();
  });

  test('an answer is taken once, by the attempt that asked', () async {
    final first = await SsoAttempt.begin('https://one.example');
    final second = await SsoAttempt.begin('https://two.example');
    expect(first, isNot(second));
    expect(await SsoAttempt.take(answer(first)), isNull);
    expect(await SsoAttempt.take(foreign), isNull);
    expect(await SsoAttempt.take(answer(second)), 'https://two.example');
    expect(SsoAttempt.isRepeat(answer(second)), isTrue);
    expect(await SsoAttempt.take(answer(second)), isNull);
  });

  test('the attempt is still there after a restart, once', () async {
    final redirect = await SsoAttempt.begin('https://one.example');
    restart();
    expect(await SsoAttempt.take(answer(redirect)), 'https://one.example');
    restart();
    expect(await SsoAttempt.take(answer(redirect)), isNull);
  });

  test('an attempt older than ten minutes is not answered', () async {
    final start = DateTime(2026);
    SsoAttempt.now = () => start;
    var redirect = await SsoAttempt.begin('https://one.example');
    SsoAttempt.now = () => start.add(const Duration(minutes: 10));
    expect(await SsoAttempt.take(answer(redirect)), 'https://one.example');
    SsoAttempt.now = () => start;
    redirect = await SsoAttempt.begin('https://one.example');
    SsoAttempt.now = () => start.add(const Duration(minutes: 11));
    expect(await SsoAttempt.take(answer(redirect)), isNull);
    expect(await SsoAttempt.pending(), isFalse);
  });

  test('an attempt dated in the future is not answered', () async {
    final start = DateTime(2026);
    SsoAttempt.now = () => start;
    final redirect = await SsoAttempt.begin('https://one.example');
    SsoAttempt.now = () => start.subtract(const Duration(minutes: 1));
    expect(await SsoAttempt.take(answer(redirect)), isNull);
  });

  Future<void> pumpLogin(WidgetTester tester) async {
    await AppSettings.init(loadWebConfigFile: false);
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: const BCLogin(),
      ),
    );
    for (var i = 0; i < 3; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
  }

  Finder startAgain() => find.byWidgetPredicate(
    (w) => w is Text && w.data == L10nEn().loginSsoStartAgain,
  );

  testWidgets('an answer that started the app signs in', (tester) async {
    final redirect = await SsoAttempt.begin('https://nowhere.invalid');
    restart();
    DeepLinkHandler.instance.debugDeliverSsoCallback(answer(redirect));
    await tester.pump();
    await pumpLogin(tester);
    // It was acted on: the sign-in ran (and failed, there being no server).
    expect(startAgain(), findsNothing);
    expect(findGlyph(BCIcons.alert), findsWidgets);
    expect(await SsoAttempt.pending(), isFalse);
  });

  testWidgets('a foreign or a late answer says to start again', (tester) async {
    final start = DateTime(2026);
    SsoAttempt.now = () => start;
    final redirect = await SsoAttempt.begin('https://nowhere.invalid');
    await pumpLogin(tester);
    expect(startAgain(), findsNothing);
    DeepLinkHandler.instance.debugDeliverSsoCallback(foreign);
    await tester.pump();
    await tester.pump();
    expect(startAgain(), findsOneWidget);
    expect(await SsoAttempt.pending(), isTrue);
    SsoAttempt.now = () => start.add(const Duration(minutes: 11));
    DeepLinkHandler.instance.debugDeliverSsoCallback(answer(redirect));
    await tester.pump();
    await tester.pump();
    expect(startAgain(), findsOneWidget);
    expect(await SsoAttempt.pending(), isFalse);
  });

  test('over a signed-in app a pending attempt opens a screen', () async {
    BareChatBackend.injectTestBackend(
      MockMatrixBackend()..fakeLogin('a', 'https://one.example'),
    );
    var opened = 0;
    DeepLinkHandler.instance.resumeSignIn = () => opened++;
    DeepLinkHandler.instance.debugDeliverSsoCallback(foreign);
    await pumpEventQueue();
    expect(opened, 0);
    final redirect = await SsoAttempt.begin('https://one.example');
    DeepLinkHandler.instance.debugDeliverSsoCallback(answer(redirect));
    await pumpEventQueue();
    expect(opened, 1);
    expect(DeepLinkHandler.instance.takeUnheardSsoCallback(), answer(redirect));
  });
}
