// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:barechat/config/setting_keys.dart';
import 'package:barechat/barechat/features/deep_links.dart';
import 'package:barechat/barechat/features/sso_attempt.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart' show LoginKeys;
import 'package:barechat/barechat/ui/login.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/glyph_finder.dart';

Uri answer(String redirect) => Uri.parse(redirect).replace(
  queryParameters: {...Uri.parse(redirect).queryParameters, 'loginToken': 't'},
);

void main() {
  tearDown(SsoAttempt.forget);

  test('an answer is taken once, by the attempt that asked', () {
    final first = SsoAttempt.begin('https://one.example');
    final second = SsoAttempt.begin('https://two.example');
    expect(first, isNot(second));
    expect(SsoAttempt.take(answer(first)), isNull);
    expect(
      SsoAttempt.take(Uri.parse('im.barechat://login-callback?loginToken=t')),
      isNull,
    );
    expect(SsoAttempt.take(answer(second)), 'https://two.example');
    expect(SsoAttempt.take(answer(second)), isNull);
  });

  testWidgets('a callback nobody asked for starts no sign-in', (tester) async {
    SharedPreferences.setMockInitialValues({});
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
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(LoginKeys.homeserver),
      'https://nowhere.invalid',
    );
    Future<void> deliver(Uri uri) async {
      DeepLinkHandler.instance.debugDeliverSsoCallback(uri);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
    }

    await deliver(Uri.parse('im.barechat://login-callback?loginToken=t'));
    expect(findGlyph(BCIcons.alert), findsNothing);
    // The answer to an attempt of this run is acted on (and fails here,
    // there being no such server).
    await deliver(answer(SsoAttempt.begin('https://nowhere.invalid')));
    expect(findGlyph(BCIcons.alert), findsWidgets);
  });
}
