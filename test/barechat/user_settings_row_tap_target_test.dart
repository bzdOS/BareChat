// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:barechat/barechat/generated/release_notes.g.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:barechat/barechat/app/account_manager.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/config/setting_keys.dart' as cfg;
import 'package:barechat/barechat/ui/user_settings.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../mocks/mock_matrix_backend.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late MockMatrixBackend mock;
  late AccountManager accountManager;

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await cfg.AppSettings.init(loadWebConfigFile: false);
    BareChatBackend.enableTestMode();
    mock = MockMatrixBackend();
    mock.fakeLogin('alice', 'https://example.org');
    when(() => mock.getOwnAvatarUrl()).thenAnswer((_) async => '');
    when(() => mock.getOwnDisplayName()).thenAnswer((_) async => 'Alice');
    when(() => mock.listCustomProfileFields())
        .thenAnswer((_) async => <Map<String, String>>[]);
    BareChatBackend.injectTestBackend(mock);

    accountManager = AccountManager();
    await accountManager.load();
    await accountManager.addAccount(
      userId: 'bob',
      homeserver: 'https://example.org',
    );
    await accountManager.addAccount(
      userId: 'alice',
      homeserver: 'https://example.org',
    );
    await Future.delayed(Duration.zero);
  });

  tearDown(() {
    BareChatBackend.resetBackend();
    BareChatBackend.disableTestMode();
    accountManager.disposeBackgroundSessionsForTest();
  });

  Future<void> drain(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  testWidgets('settings section rows are at least 48 logical px tall',
      (tester) async {
    // the What's New row is there only for a version with release notes
    PackageInfo.setMockInitialValues(
      appName: 'BareChat',
      packageName: 'barechat',
      version: kReleaseNotes.keys.first,
      buildNumber: '1',
      buildSignature: '',
    );
    tester.view.physicalSize = const Size(800, 4000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: const BCUserSettings(),
      ),
    );
    await drain(tester);

    final icons = <IconData>[
      Icons.devices,
      Icons.notifications_outlined,
      Icons.cloud_outlined,
      Icons.desktop_windows,
      Icons.palette,
      Icons.download_outlined,
      Icons.perm_media_outlined,
      Icons.auto_stories_outlined,
      Icons.tune,
      Icons.new_releases,
      Icons.person_add,
      Icons.swap_horiz,
      Icons.file_upload_outlined,
      Icons.logout,
      Icons.delete_forever,
    ];

    for (final icon in icons) {
      final iconFinder = find.byIcon(icon);
      expect(iconFinder, findsOneWidget, reason: 'icon $icon');
      final buttonFinder = find.ancestor(
        of: iconFinder,
        matching: find.byType(OutlinedButton),
      );
      expect(buttonFinder, findsOneWidget, reason: 'button for $icon');
      final size = tester.getSize(buttonFinder);
      expect(size.height, greaterThanOrEqualTo(48.0),
          reason: 'button for $icon height ${size.height} < 48');
    }
  });
}
