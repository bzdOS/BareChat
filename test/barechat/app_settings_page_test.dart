// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Widget tests for the "About" version row in BCAppSettings (REQ-PLAT-036/
// REQ-SMALL-005): it used to hardcode a literal 'BareChat v1.0.1' string,
// disconnected from pubspec.yaml/PackageInfo, and tapping it did nothing —
// the app's real dynamic-version About dialog (PlatformInfos.showDialog)
// existed but had no caller anywhere. This locks down that the row now
// shows whatever PackageInfo actually reports (so it can never silently
// drift from what shipped) and that tapping it opens that real dialog.
import 'package:barechat/barechat/generated/settings.g.dart';
import 'package:barechat/barechat/ui/app_settings_page.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart' show AppSettingsKeys;
import 'package:barechat/barechat/ui/setting_labels.dart';
import 'package:barechat/utils/platform_infos.dart';
import 'package:barechat/config/setting_keys.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    // BCAppSettings reads AppState().boolOf/stringOf/doubleOf per settings
    // row; each falls back to its declared default when AppState hasn't
    // been `init()`-ed (which needs a live native backend this test doesn't
    // need), so a bare mock SharedPreferences is enough to render the page.
    SharedPreferences.setMockInitialValues({});
    // PlatformInfos.showDialog reads AppSettings.applicationName.value —
    // AppSettings.init() is normally called once at real app startup
    // (lib/main.dart) and never was exercised by any widget test before,
    // since nothing called showDialog at all until this fix.
    await AppSettings.init(loadWebConfigFile: false);
  });

  Future<void> pump(WidgetTester tester, ) async {
    // BCAppSettings renders every row in kSettings before the "About"
    // section this version row lives in — a tall viewport reaches it
    // without needing a real scroll gesture (same approach as
    // custom_profile_fields_test.dart's BCUserSettings tests).
    tester.view.physicalSize = const Size(800, 4000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        // PlatformInfos.showDialog calls L10n.of(context) — needs the app's
        // own generated localizations delegate registered, unlike most other
        // pages in this settings hub.
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: const BCAppSettings(),
      ),
    );
    await tester.pumpAndSettle();
  }

  group('no hub entry in settings', () {
    testWidgets('settings show no hub tile, hub icon or My hub text', (tester) async {
      PackageInfo.setMockInitialValues(appName: 'BareChat', packageName: 'p', version: '1.0.1', buildNumber: '1', buildSignature: '');
      await pump(tester);
      expect(find.byIcon(Icons.hub_outlined), findsNothing);
      expect(find.text('My hub'), findsNothing);
      expect(find.byKey(AppSettingsKeys.agentSettingsTile), findsOneWidget);
    });
  });

  // covers: REQ-PLAT-036
  // covers: REQ-SMALL-005
  // covers: REQ-PLAT-036
  // covers: REQ-SMALL-005
  group(
    'REQ-PLAT-036/REQ-SMALL-005: version row tracks the real installed version',
    () {
      testWidgets(
        'shows the PackageInfo-reported version, not a hardcoded literal',
        (tester) async {
          PackageInfo.setMockInitialValues(
            appName: 'BareChat',
            packageName: 'chat.barechat.barechat',
            version: '9.9.9', // deliberately not '1.0.1' — proves it's live
            buildNumber: '42',
            buildSignature: '',
          );

          await pump(tester);

          expect(find.text('BareChat v9.9.9'), findsOneWidget);
          expect(find.text('BareChat v1.0.1'), findsNothing);
        },
      );

      testWidgets('tracks a different mocked version too (proves it is not '
          'just a different hardcoded literal)', (tester) async {
        PackageInfo.setMockInitialValues(
          appName: 'BareChat',
          packageName: 'chat.barechat.barechat',
          version: '2.3.4',
          buildNumber: '7',
          buildSignature: '',
        );

        await pump(tester);

        expect(find.text('BareChat v2.3.4'), findsOneWidget);
        expect(find.text('BareChat v9.9.9'), findsNothing);
        expect(find.text('BareChat v1.0.1'), findsNothing);
      });

      testWidgets('tapping the version row opens the real About dialog '
          '(PlatformInfos.showDialog, previously dead code)', (tester) async {
        PackageInfo.setMockInitialValues(
          appName: 'BareChat',
          packageName: 'chat.barechat.barechat',
          version: '1.2.3',
          buildNumber: '1',
          buildSignature: '',
        );

        await pump(tester);

        await tester.tap(find.text('BareChat v1.2.3'));
        await tester.pumpAndSettle();

        expect(find.byType(AboutDialog), findsOneWidget);
        expect(find.text('Version: 1.2.3'), findsOneWidget);
        // "Source code" also appears in this settings page's own row below
        // the version tile — scope to inside the dialog to confirm it's
        // really the About dialog's own action, not a coincidental match.
        expect(
          find.descendant(
            of: find.byType(AboutDialog),
            matching: find.text('Source code'),
          ),
          findsOneWidget,
        );
      });
    },
  );

  // REQ-PLAT-033 (tablet layout follow-up sweep): the full settings list
  // (every row in kSettings for this page, plus the version row) had no
  // dedicated check at tablet-class widths, including a short-and-wide
  // landscape shape a real tablet in landscape often uses.
  // covers: REQ-PLAT-033
  group('REQ-PLAT-033: tablet-width layout', () {
    for (final size in const [Size(768, 1024), Size(1024, 600)]) {
      testWidgets(
        'renders with no overflow at ${size.width.toInt()}x${size.height.toInt()}',
        (tester) async {
          PackageInfo.setMockInitialValues(
            appName: 'BareChat',
            packageName: 'chat.barechat.barechat',
            version: '9.9.9',
            buildNumber: '42',
            buildSignature: '',
          );
          tester.view.physicalSize = size;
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

          expect(find.byType(BCAppSettings), findsOneWidget);
          expect(tester.takeException(), isNull);
        },
      );
    }
  });

  group('agent and MCP tiles come before every settings row', () {
    testWidgets('order: agent, (MCP on desktop), then kSettings rows', (
      tester,
    ) async {
      await pump(tester);
      await tester.pumpAndSettle();
      final l10n = L10n.of(tester.element(find.byType(BCAppSettings)));
      final firstRow = kSettings.firstWhere((r) => r.page == 'settings');
      final rowTop = tester.getTopLeft(find.text(settingLabel(l10n, firstRow))).dy;
      final agent = tester.getTopLeft(
        find.byKey(AppSettingsKeys.agentSettingsTile),
      ).dy;
      final mcp = find.byKey(AppSettingsKeys.agentMcpTile);
      if (PlatformInfos.isDesktop) {
        expect(mcp, findsOneWidget);
        final mcpTop = tester.getTopLeft(mcp).dy;
        expect(agent, lessThan(mcpTop));
        expect(mcpTop, lessThan(rowTop));
      } else {
        expect(mcp, findsNothing);
      }
      // The agent tile is the first thing in the list.
      expect(agent, lessThan(rowTop));
      expect(find.text(l10n.agentSettingsTitle), findsOneWidget);
    });
  });
}
