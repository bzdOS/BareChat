// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// The back button in app settings must carry its own label.
import 'package:barechat/config/setting_keys.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/barechat/ui/app_settings_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'support/semantics.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await AppSettings.init(loadWebConfigFile: false);
  });

  testWidgets(
    'app settings back button is named and tappable in the semantics tree',
    (tester) async {
      tester.view.physicalSize = const Size(800, 2000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: const BCAppSettings(),
        ),
      );
      await tester.pumpAndSettle();

      final l10n = L10n.of(tester.element(find.byType(BCAppSettings)));
      final root = rootSemanticsNodeOf(tester);
      SemanticsNode? back;
      void walk(SemanticsNode node) {
        if (node.label == l10n.back &&
            node.getSemanticsData().hasAction(SemanticsAction.tap)) {
          back = node;
          return;
        }
        node.visitChildren((child) {
          if (back == null) walk(child);
          return back == null;
        });
      }

      walk(root);

      expect(
        back,
        isNotNull,
        reason: 'no back button semantics node with label and tap action',
      );
    },
  );
}
