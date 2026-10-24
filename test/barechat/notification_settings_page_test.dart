// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Widget tests for BCNotificationSettings (notification_settings_page.dart)
// — previously had zero dedicated widget-test coverage of its own.
//
// REQ-PLAT-033 (tablet layout follow-up sweep): this screen's rows (bool
// switches, sliders, the notification-sound dropdown, and — on Android —
// the UnifiedPush provider row) had never been checked at tablet-class
// widths for clipping/overlap.
import 'package:barechat/barechat/ui/notification_settings_page.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('BCNotificationSettings', () {
    testWidgets('renders every settings row without throwing', (tester) async {
      // The bool/slider rows from kSettings sit above "Notification sound"
      // and push it below the fold at the default 800x600 test surface — a
      // tall viewport reaches it without needing a real scroll gesture,
      // same approach app_settings_page_test.dart already uses for its own
      // below-the-fold row.
      tester.view.physicalSize = const Size(800, 3000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        const MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: BCNotificationSettings(),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Notifications'), findsOneWidget);
      expect(find.text('Notification sound'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    // covers: REQ-PLAT-033
    group('REQ-PLAT-033: tablet-width layout', () {
      for (final size in const [Size(768, 1024), Size(1024, 600)]) {
        testWidgets(
          'renders with no overflow at ${size.width.toInt()}x${size.height.toInt()}',
          (tester) async {
            tester.view.physicalSize = size;
            tester.view.devicePixelRatio = 1.0;
            addTearDown(tester.view.resetPhysicalSize);
            addTearDown(tester.view.resetDevicePixelRatio);

            await tester.pumpWidget(
              const MaterialApp(
                localizationsDelegates: L10n.localizationsDelegates,
                supportedLocales: L10n.supportedLocales,
                home: BCNotificationSettings(),
              ),
            );
            await tester.pumpAndSettle();

            expect(find.byType(BCNotificationSettings), findsOneWidget);
            expect(tester.takeException(), isNull);
          },
        );
      }
    });
  });
}
