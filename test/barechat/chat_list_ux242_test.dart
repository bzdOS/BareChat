// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Chat list UX pass: settings out of the filter row (1), no search hint (2),
// one lock per row (3), no 800dp column cap (4), localized chip tooltips (5).
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart';
import 'package:barechat/barechat/ui/chat_list.dart';
import 'package:barechat/barechat/ui/widgets/chat_list_item.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'support/glyph_finder.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    PackageInfo.setMockInitialValues(
      appName: 'BareChat',
      packageName: 'chat.barechat.barechat',
      version: 'test-version',
      buildNumber: '1',
      buildSignature: '',
    );
    SharedPreferences.setMockInitialValues({
      'whats_new_seen_version': 'test-version',
    });
    await BareChatBackend().init();
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({
      'whats_new_seen_version': 'test-version',
    });
    await AppState().setRoomListFilter(BCChatFilter.all.name);
    await AppState().setManualOrder(false);
  });

  Future<void> pump(
    WidgetTester tester,
    List<BCRoom> rooms, {
    Size size = const Size(1280, 900),
    Locale? locale,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final router = GoRouter(
      initialLocation: '/',
      routes: [
        GoRoute(
          path: '/',
          builder: (context, state) =>
              BCChatList(rooms: rooms, isLoggedIn: true),
        ),
        GoRoute(
          path: '/bc/login',
          builder: (c, s) => const Scaffold(body: Text('login')),
        ),
        GoRoute(
          path: '/bc/whatsnew',
          builder: (c, s) => const Scaffold(body: Text('whatsnew')),
        ),
      ],
    );
    await tester.pumpWidget(
      MaterialApp.router(
        locale: locale,
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        routerConfig: router,
      ),
    );
    await tester.pumpAndSettle();
  }

  final plain = [
    BCRoom('!a:s.org', name: 'Alpha Room', isEncrypted: true),
    BCRoom('!b:s.org', name: 'Beta Room'),
  ];

  testWidgets('1: Hide empty / Manual order are menu items, not chips', (
    tester,
  ) async {
    await pump(tester, plain);
    expect(find.byType(FilterChip, skipOffstage: false).evaluate().where((e) {
      final w = e.widget as FilterChip;
      final t = w.label;
      return t is Text &&
          (t.data == 'Hide empty' || t.data == 'Manual order');
    }), isEmpty);
    await tester.tap(find.byKey(ChatlistKeys.popupRoomOptions));
    await tester.pumpAndSettle();
    expect(find.byKey(ChatlistKeys.menuHideEmpty),
        findsOneWidget);
    expect(find.byKey(ChatlistKeys.menuManualOrder),
        findsOneWidget);
    await tester.tap(find.byKey(ChatlistKeys.menuManualOrder));
    await tester.pumpAndSettle();
    expect(AppState().manualOrder, isTrue);
  });

  testWidgets('2: the "find and open" search hint is gone', (tester) async {
    await pump(tester, plain);
    expect(find.text('Find and open your chats here.'), findsNothing);
  });

  testWidgets('3: an encrypted row shows exactly one lock', (tester) async {
    await pump(tester, [BCRoom('!a:s.org', name: 'Alpha Room', isEncrypted: true)]);
    final row = find.ancestor(
      of: find.text('Alpha Room'),
      matching: find.byType(BCChatListItem),
    );
    expect(row, findsWidgets);
    expect(
      find.descendant(
        of: row.first,
        matching: findGlyph(BCIcons.lock),
      ),
      findsOneWidget,
    );
  });

  testWidgets('4: the list is not capped to an 800dp column at 1280', (
    tester,
  ) async {
    await pump(tester, plain);
    final scroll = find.byType(CustomScrollView).first;
    expect(tester.getSize(scroll).width, greaterThan(1000));
  });

  // Item 5 (localized chip tooltips) is in chat_list_ux242_ru_test.dart: the
  // deferred ru bundle only loads reliably first in a fresh process.
}
