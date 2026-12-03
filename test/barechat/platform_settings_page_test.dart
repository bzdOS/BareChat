// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-PLAT-036 (FC #2493/#2509 "app reports as previous version"):
// BCPlatformSettings's "About" row used to hardcode a literal
// `BareChat v1.0.1` string with no automated sync to pubspec.yaml. It now
// reads the real, dynamically-derived version via
// PlatformInfos.getVersion() — see test/barechat/app_settings_page_test.dart
// for the identical pattern applied to the sibling settings page.
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/generated/settings.g.dart';
import 'package:barechat/barechat/ui/platform_settings_page.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    PackageInfo.setMockInitialValues(
      appName: 'BareChat',
      packageName: 'chat.barechat.barechat',
      version: '9.9.9',
      buildNumber: '42',
      buildSignature: '',
    );
  });

  testWidgets(
    'REQ-PLAT-036: shows the real PackageInfo version, not a hardcoded '
    'literal',
    (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: BCPlatformSettings(),
        ),
      );
      await tester.pumpAndSettle();

      // REQ-PLAT-005 (#3319 remainder) added another row ("Auto-hide title
      // bar") above this one, pushing the version row below the fold at the
      // default test viewport size — scroll it into view (a real user would
      // just scroll too) rather than changing the viewport size to dodge it.
      await tester.dragUntilVisible(
        find.text('BareChat v9.9.9'),
        find.byType(ListView),
        const Offset(0, -200),
      );

      expect(find.text('BareChat v9.9.9'), findsOneWidget);
      expect(find.text('BareChat v1.0.1'), findsNothing);
    },
  );

  // covers: REQ-PLAT-005
  group('REQ-PLAT-005: "Window theme" dropdown (#3319)', () {
    const channel = MethodChannel('im.barechat/window_theme');

    tearDown(() {
      debugDefaultTargetPlatformOverride = null;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    testWidgets(
      'selecting "Dark" persists the choice and applies it natively',
      (tester) async {
        // `testWidgets` asserts foundation debug vars are back to null the
        // moment the test body itself returns (TestWidgetsFlutterBinding
        // ._runTestBody's own invariant check runs before package:test's
        // tearDown/addTearDown queue gets a turn), so the reset has to happen
        // at the end of this function, not merely be scheduled — hence the
        // try/finally instead of the tearDown/addTearDown pattern
        // ScreenSecurity's plain (non-widget) `test()` cases use.
        debugDefaultTargetPlatformOverride = TargetPlatform.linux;
        try {
          final calls = <MethodCall>[];
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(channel, (call) async {
                calls.add(call);
                return null;
              });

          await tester.pumpWidget(
            const MaterialApp(
              localizationsDelegates: L10n.localizationsDelegates,
              supportedLocales: L10n.supportedLocales,
              home: BCPlatformSettings(),
            ),
          );
          await tester.pumpAndSettle();

          // Default is "System" until changed.
          expect(AppState().stringOf(SettingKeys.windowTheme), 'system');

          await tester.tap(find.byType(DropdownButton<String>));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Dark').last);
          await tester.pumpAndSettle();

          expect(AppState().stringOf(SettingKeys.windowTheme), 'dark');
          expect(calls, hasLength(1));
          expect(calls.single.method, 'setPreferDark');
          expect(calls.single.arguments, true);

          // Rebuilding the page reflects the persisted selection, not the old
          // hardcoded `value: 'system'`.
          expect(find.text('Dark'), findsOneWidget);
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      },
    );
  });

  // covers: REQ-PLAT-005
  group('REQ-PLAT-005: "Auto-hide title bar" switch (convergent mode)', () {
    const channel = MethodChannel('im.barechat/auto_hide_titlebar');

    tearDown(() {
      debugDefaultTargetPlatformOverride = null;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    testWidgets('toggling it on persists the choice and applies it natively', (
      tester,
    ) async {
      // See the "Window theme" test above for why this reset lives in a
      // try/finally rather than tearDown/addTearDown.
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      try {
        final calls = <MethodCall>[];
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (call) async {
              calls.add(call);
              return null;
            });

        await tester.pumpWidget(
          const MaterialApp(
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            home: BCPlatformSettings(),
          ),
        );
        await tester.pumpAndSettle();

        // Default is off until changed.
        expect(AppState().boolOf(SettingKeys.autoHideTitlebar), false);

        await tester.tap(
          find.widgetWithText(SwitchListTile, 'Auto-hide title bar'),
        );
        await tester.pumpAndSettle();

        expect(AppState().boolOf(SettingKeys.autoHideTitlebar), true);
        expect(calls, hasLength(1));
        expect(calls.single.method, 'setEnabled');
        expect(calls.single.arguments, true);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });
  });

  // REQ-PLAT-033 (tablet layout follow-up sweep): the full settings list
  // (window theme dropdown, auto-hide-titlebar switch, version row) had no
  // dedicated check at tablet-class widths, including a short-and-wide
  // landscape shape a real tablet in landscape often uses.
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
              home: BCPlatformSettings(),
            ),
          );
          await tester.pumpAndSettle();

          expect(find.byType(BCPlatformSettings), findsOneWidget);
          expect(tester.takeException(), isNull);
        },
      );
    }
  });
}
