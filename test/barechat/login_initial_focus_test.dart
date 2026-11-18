// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// A fresh login screen starts on the username field, and the prefilled server
// address is neither focused nor selected.
import 'package:barechat/barechat/ui/login.dart';
import 'package:barechat/config/setting_keys.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    // A remembered homeserver prefills the address; the initial-focus rule
    // then puts focus on the login field, not the address. With no remembered
    // server the address starts empty and is focused first instead.
    SharedPreferences.setMockInitialValues({
      'barechat_last_homeserver': 'https://hs.example.org',
    });
    await AppSettings.init(loadWebConfigFile: false);
  });

  testWidgets('first frame focuses username, server address not selected', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: BCLogin(),
      ),
    );
    await tester.pumpAndSettle();

    final user = tester.widget<TextField>(
      find.byKey(const ValueKey('login_username_field')),
    );
    final server = tester.widget<TextField>(
      find.byKey(const ValueKey('login_homeserver_field')),
    );
    expect(user.focusNode!.hasPrimaryFocus, isTrue);
    expect(server.focusNode!.hasFocus, isFalse);
    expect(server.controller!.selection.isCollapsed, isTrue);
  });
}
