// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-AUTH-003: the login screen never pre-fills a public server. A fresh
// install shows an empty address field (with its hint); only a previously
// used address is restored.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/ui/login.dart';
import 'package:barechat/config/setting_keys.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../mocks/mock_matrix_backend.dart';

Future<void> _open(WidgetTester tester, Map<String, Object> prefs) async {
  SharedPreferences.setMockInitialValues(prefs);
  await AppSettings.init(loadWebConfigFile: false);
  BareChatBackend.injectTestBackend(MockMatrixBackend());
  addTearDown(BareChatBackend.resetBackend);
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
}

String _text(WidgetTester tester) => tester
    .widget<TextField>(find.byKey(const ValueKey('login_homeserver_field')))
    .controller!
    .text;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('fresh install: address field is empty, no public server',
      (tester) async {
    await _open(tester, {});
    expect(_text(tester), isEmpty);
    expect(find.textContaining('matrix-client.matrix.org'), findsNothing);
  });

  testWidgets('a remembered address is still restored', (tester) async {
    await _open(tester, {'barechat_last_homeserver': 'https://hs.example.org'});
    expect(_text(tester), 'https://hs.example.org');
  });
}
