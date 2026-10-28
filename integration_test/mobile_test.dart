// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// Integration tests using MockMatrixBackend — no FFI needed.
// Covers: AUTH-002, AUTH-015.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/login.dart';
import 'package:barechat/config/setting_keys.dart';
import 'package:barechat/l10n/l10n.dart';

class MockBackend extends Mock implements MatrixBackend {
  String? lastLoginUser;
  String? lastLoginPassword;

  @override
  Future<void> login(String hs, String user, String password) async {
    lastLoginUser = user;
    lastLoginPassword = password;
  }

  @override
  Future<String> discoverHomeserver(String input) async => Uri.parse(input).host;

  Future<void> startSync() async {}

  @override
  Future<BCSyncResult> sync({String? since}) async => BCSyncResult('batch', rooms: []);

  @override
  Future<List<BCRoom>> getRooms() async => [];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late MockBackend mock;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await AppSettings.init(loadWebConfigFile: false);
    mock = MockBackend();
    BareChatBackend.injectTestBackend(mock);
  });

  tearDown(BareChatBackend.resetBackend);

  // covers: REQ-AUTH-002
  testWidgets('login form renders', (tester) async {
    tester.view.physicalSize = const Size(400, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(const MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      home: BCLogin(),
    ));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNWidgets(3));
    expect(find.byIcon(Icons.login), findsOneWidget);
  });

  // covers: REQ-AUTH-015
  testWidgets('submit calls backend.login', (tester) async {
    tester.view.physicalSize = const Size(400, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(const MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      home: BCLogin(),
    ));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField).at(0), 'http://localhost:8008');
    await tester.enterText(find.byType(TextField).at(1), 'alice');
    await tester.enterText(find.byType(TextField).at(2), 'password');
    await tester.pumpAndSettle();

    // Call onPressed directly (Tooltip blocks tester.tap)
    final btn = tester.widget<FilledButton>(find.byType(FilledButton).first);
    expect(btn.onPressed, isNotNull);
    btn.onPressed!();
    await tester.pump();
    await tester.pumpAndSettle(const Duration(seconds: 5));

    expect(mock.lastLoginUser, 'alice');
    expect(mock.lastLoginPassword, 'password');
  });

  // covers: REQ-AUTH-022
  testWidgets('Sign in button disabled when fields empty, enabled when filled', (tester) async {
    tester.view.physicalSize = const Size(400, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(const MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      home: BCLogin(),
    ));
    await tester.pumpAndSettle();

    // Empty fields → button disabled
    final btnEmpty = tester.widget<FilledButton>(find.byType(FilledButton).first);
    expect(btnEmpty.onPressed, isNull);

    // Fill fields → button enabled
    await tester.enterText(find.byType(TextField).at(0), 'http://localhost:8008');
    await tester.enterText(find.byType(TextField).at(1), 'alice');
    await tester.enterText(find.byType(TextField).at(2), 'pass');
    await tester.pumpAndSettle();

    final btnFilled = tester.widget<FilledButton>(find.byType(FilledButton).first);
    expect(btnFilled.onPressed, isNotNull);
  });
}
