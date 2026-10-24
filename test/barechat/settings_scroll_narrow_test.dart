// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Regression: the settings screens must scroll on a short viewport
// (1280x672). A prior audit found the app settings screen unreachable
// past the fold — the theme toggle could not be scrolled to. Each test
// pumps the real page at that exact viewport and drives a programmatic
// scroll to a control that sits below the fold, proving the list is
// scrollable and the control is reachable.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/ui/app_settings_page.dart';
import 'package:barechat/barechat/ui/theme_settings.dart';
import 'package:barechat/barechat/ui/user_settings.dart';
import 'package:barechat/config/setting_keys.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/widgets/theme_builder.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../mocks/mock_matrix_backend.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late MockMatrixBackend mock;

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    mock = MockMatrixBackend();
    mock.fakeLogin('alice', 'https://example.org');
    when(() => mock.getOwnDisplayName()).thenAnswer((_) async => 'Alice');
    when(() => mock.getOwnAvatarUrl()).thenAnswer((_) async => '');
    when(
      () => mock.listCustomProfileFields(),
    ).thenAnswer((_) async => <Map<String, String>>[]);
    BareChatBackend.injectTestBackend(mock);
  });

  tearDown(BareChatBackend.resetBackend);

  Future<void> pumpAt1280x672(WidgetTester tester, Widget home) async {
    tester.view.physicalSize = const Size(1280, 672);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: home,
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('settings-scroll-narrow: BCAppSettings scrolls to the bottom '
      'at 1280x672', (tester) async {
    await AppSettings.init(loadWebConfigFile: false);
    PackageInfo.setMockInitialValues(
      appName: 'BareChat',
      packageName: 'chat.barechat.barechat',
      version: '9.9.9',
      buildNumber: '42',
      buildSignature: '',
    );
    await pumpAt1280x672(tester, const BCAppSettings());

    final scrollable = find.byType(Scrollable).first;
    final pos = tester.state<ScrollableState>(scrollable).position;
    expect(pos.maxScrollExtent, greaterThan(0), reason: 'content must exceed '
        'the 672px viewport so there is something to scroll');

    // Target a control below the fold — the "Source code" row at the bottom
    // of BCAppSettings, not the AppBar title which is always visible.
    final target = find.text('Source code');

    // ListView only builds widgets within its cache extent, so scroll down
    // to materialize the off-screen widget, then verify its original center
    // was below the 672px fold — before calling scrollUntilVisible.
    while (target.evaluate().isEmpty && pos.pixels < pos.maxScrollExtent) {
      pos.jumpTo((pos.pixels + 200.0).clamp(0.0, pos.maxScrollExtent));
      await tester.pumpAndSettle();
    }
    expect(target, findsOneWidget,
        reason: '"Source code" should be built after scrolling toward the bottom');

    final box = tester.renderObject<RenderBox>(target);
    final visibleCenterY =
        box.localToGlobal(Offset.zero).dy + box.size.height / 2;
    final originalCenterY = visibleCenterY + pos.pixels;
    expect(
      originalCenterY,
      greaterThan(672),
      reason: 'the target center ($originalCenterY) must sit below the 672px '
          'fold — otherwise the scroll is trivial',
    );

    // Reset to the top, then reach the target via scrollUntilVisible.
    pos.jumpTo(0);
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(
      target,
      300,
      scrollable: scrollable,
    );
    expect(target, findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('settings-scroll-narrow: BCUserSettings scrolls to the Theme '
      'button at 1280x672', (tester) async {
    await pumpAt1280x672(tester, const BCUserSettings());

    final scrollable = find.byType(Scrollable).first;
    final pos = tester.state<ScrollableState>(scrollable).position;
    expect(pos.maxScrollExtent, greaterThan(0), reason: 'content must exceed '
        'the 672px viewport so there is something to scroll');

    await tester.scrollUntilVisible(
      find.widgetWithText(OutlinedButton, 'Theme'),
      300,
      scrollable: scrollable,
    );
    expect(find.widgetWithText(OutlinedButton, 'Theme'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('settings-scroll-narrow: BCThemeSettings scrolls to the '
      'dark-mode tile at 1280x672', (tester) async {
    await pumpAt1280x672(
      tester,
      ThemeBuilder(
        builder: (context, themeMode, primaryColor) => const BCThemeSettings(),
      ),
    );

    final scrollable = find.byType(Scrollable).first;
    final pos = tester.state<ScrollableState>(scrollable).position;
    expect(pos.maxScrollExtent, greaterThan(0), reason: 'content must exceed '
        'the 672px viewport so there is something to scroll');

    await tester.scrollUntilVisible(
      find.text('Dark'),
      300,
      scrollable: scrollable,
    );
    expect(find.text('Dark'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
