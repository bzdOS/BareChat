// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// The rows of the app-settings and notification screens come from the
// generated settings table, whose labels are English. Under a Russian
// locale the whole list stayed English. Every row shown on those screens must
// now carry its localized label.
import 'package:barechat/barechat/generated/settings.g.dart';
import 'package:barechat/barechat/ui/app_settings_page.dart';
import 'package:barechat/barechat/ui/notification_settings_page.dart';
import 'package:barechat/barechat/ui/setting_labels.dart';
import 'package:barechat/config/setting_keys.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _shownPages = {'settings', 'notifications', 'media', 'platform'};

bool _shown(BcSettingRow r) => _shownPages.contains(r.page);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    PackageInfo.setMockInitialValues(
      appName: 'BareChat',
      packageName: 'chat.barechat.barechat',
      version: '1.0.0',
      buildNumber: '1',
      buildSignature: '',
    );
    await AppSettings.init(loadWebConfigFile: false);
  });

  Future<void> pumpRu(WidgetTester tester, Widget page) async {
    await tester.runAsync(() => L10n.delegate.load(const Locale('ru')));
    tester.view.physicalSize = const Size(800, 8000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('ru'),
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: page,
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('app settings page shows no English row labels under ru', (
    tester,
  ) async {
    await pumpRu(tester, const BCAppSettings());
    final rows = kSettings.where((r) => r.page == 'settings').toList();
    expect(rows, isNotEmpty);
    for (final r in rows) {
      expect(
        find.text(r.label),
        findsNothing,
        reason: 'row ${r.key} still shows its English label "${r.label}"',
      );
    }
    final ru = L10n.of(tester.element(find.byType(BCAppSettings)));
    for (final r in rows) {
      expect(
        find.text(settingLabel(ru, r)),
        findsOneWidget,
        reason: 'row ${r.key} shows no localized label',
      );
    }
  });

  testWidgets('notification page shows no English row labels under ru', (
    tester,
  ) async {
    await pumpRu(tester, const BCNotificationSettings());
    final rows = kSettings.where((r) => r.page == 'notifications').toList();
    expect(rows, isNotEmpty);
    for (final r in rows) {
      expect(
        find.text(r.label),
        findsNothing,
        reason: 'row ${r.key} still shows its English label "${r.label}"',
      );
    }
  });

  testWidgets('every shown row has a ru label that differs from English, and '
      'English matches the settings table', (tester) async {
    await tester.runAsync(() => L10n.delegate.load(const Locale('ru')));
    await tester.runAsync(() => L10n.delegate.load(const Locale('en')));
    final ru = await tester.runAsync(() => L10n.delegate.load(const Locale('ru')));
    final en = await tester.runAsync(() => L10n.delegate.load(const Locale('en')));
    for (final p in ['media', 'platform']) {
      expect(
        kSettings.where((r) => r.page == p),
        isNotEmpty,
        reason: 'no rows on page $p',
      );
    }
    for (final r in kSettings.where(_shown)) {
      expect(settingLabel(en!, r), r.label, reason: 'en drifted for ${r.key}');
      expect(
        settingLabel(ru!, r),
        isNot(r.label),
        reason: 'ru label missing for ${r.key}',
      );
    }
  });
}
