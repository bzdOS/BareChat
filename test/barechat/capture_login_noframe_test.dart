// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Classification probe: the login capture test with the frame-recording step
// removed. Same pumping and acceptance asserts as capture_login_frame_test.dart;
// the toImage/toByteData/writeAsBytes block is cut out so the hang can be
// attributed to harness vs application code.
import 'dart:io';

import 'package:barechat/barechat/ui/login.dart';
import 'package:barechat/config/setting_keys.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final repaintKey = GlobalKey();

  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await AppSettings.init(loadWebConfigFile: false);
  });

  testWidgets('login probe without frame step', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: RepaintBoundary(
          key: repaintKey,
          child: const BCLogin(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(TextField), findsWidgets);
    expect(find.text('Sign in'), findsWidgets);

    // ignore: avoid_print
    print('NOFRAME_PROBE: pump+asserts done, no frame step');
  });
}
