// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// The login screen's copy, kept honest and lean.
//
// Two things are locked here:
//   * the "encrypted in transit" line is shown only when the server address
//     is https; on http the screen says where protection actually comes from
//     instead of promising it,
//   * the reference text above the "Server" field stays at two lines or
//     fewer -- the standalone "Server" label was a second name for a field
//     that already carries "Homeserver".
import 'package:barechat/barechat/ui/login.dart';
import 'package:barechat/config/setting_keys.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart' show LoginKeys;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const promise =
      'Encrypted connection by default — your login is protected in transit.';
  const honest = 'Connection is not encrypted — your login is sent in plaintext.';

  Future<void> pumpLogin(WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});
    await AppSettings.init(loadWebConfigFile: false);
    // The tablet landscape the finding was measured at: 1280x800 at 1.5.
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.5;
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

  Future<void> enterServer(WidgetTester tester, String value) async {
    final field = find.byKey(LoginKeys.homeserver);
    await tester.ensureVisible(field);
    await tester.enterText(field, value);
    await tester.pumpAndSettle();
  }

  testWidgets('an http server address never promises encryption', (
    tester,
  ) async {
    await pumpLogin(tester);
    await enterServer(tester, 'http://127.0.0.1:8449');
    expect(
      find.text(promise),
      findsNothing,
      reason: 'an http address must not be called encrypted',
    );
    expect(
      find.text(honest),
      findsOneWidget,
      reason: 'http gets the honest line instead',
    );
  });

  testWidgets('an https server address keeps the encryption line', (
    tester,
  ) async {
    await pumpLogin(tester);
    await enterServer(tester, 'https://matrix.org');
    expect(find.text(promise), findsOneWidget);
    expect(find.text(honest), findsNothing);
  });

  testWidgets('at most two lines of copy sit above the server field', (
    tester,
  ) async {
    await pumpLogin(tester);
    final fieldTop = tester
        .getTopLeft(find.byKey(LoginKeys.homeserver))
        .dy;

    final above = <String>[];
    for (final element in find.byType(Text).evaluate()) {
      final widget = element.widget as Text;
      final data = widget.data;
      if (data == null || data.isEmpty) continue;
      var inAppBar = false;
      element.visitAncestorElements((ancestor) {
        if (ancestor.widget is AppBar) {
          inAppBar = true;
          return false;
        }
        return true;
      });
      if (inAppBar) continue;
      final box = element.renderObject! as RenderBox;
      final bottom = box.localToGlobal(Offset.zero).dy + box.size.height;
      if (bottom <= fieldTop + 0.5) above.add(data);
    }

    expect(
      above.length,
      lessThanOrEqualTo(2),
      reason:
          'the copy above the server field must stay at two lines or '
          'fewer, not restate the field: $above',
    );
  });
}
