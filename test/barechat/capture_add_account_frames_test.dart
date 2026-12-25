// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Renders the "add a second account" flow to PNG frames (chat list entry,
// settings entry, account switcher, add-account page, after Close) at phone,
// tablet and desktop width, so the layout can be judged by eye. Frames go to
// $BARECHAT_FRAMES_DIR; the test skips when it is not set.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:barechat/barechat/app/account_manager.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/ui/chat_list.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart';
import 'package:barechat/barechat/ui/login.dart';
import 'package:barechat/barechat/ui/user_settings.dart';
import 'package:barechat/config/routes.dart';
import 'package:barechat/config/setting_keys.dart' as cfg;
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart' show ByteData, FontLoader;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../mocks/mock_matrix_backend.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'support/glyph_finder.dart';

const _sizes = <String, Size>{
  'phone': Size(390, 844),
  'tablet': Size(820, 1180),
  'desktop': Size(1280, 800),
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final outDir = Platform.environment['BARECHAT_FRAMES_DIR'];
  final skip = outDir == null || outDir.isEmpty;
  late MockMatrixBackend mockBackend;

  setUpAll(() async {
    if (skip) return;
    final fonts =
        '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts';
    for (final (family, file) in [
      ('Roboto', 'Roboto-Regular.ttf'),
      ('MaterialIcons', 'MaterialIcons-Regular.otf'),
    ]) {
      final loader = FontLoader(family)
        ..addFont(
          Future.value(
            ByteData.sublistView(File('$fonts/$file').readAsBytesSync()),
          ),
        );
      await loader.load();
    }
  });

  tearDown(() {
    BareChatBackend.resetBackend();
    BareChatBackend.disableTestMode();
    AccountManager().disposeBackgroundSessionsForTest();
  });

  Future<void> setUpAccounts(List<String> users) async {
    SharedPreferences.setMockInitialValues({
      'whats_new_seen_version': 'test-version',
    });
    FlutterSecureStorage.setMockInitialValues(<String, String>{});
    await cfg.AppSettings.init(loadWebConfigFile: false);
    BareChatBackend.enableTestMode();
    mockBackend = MockMatrixBackend();
    mockBackend.fakeLogin('alice', 'https://example.org');
    when(() => mockBackend.getOwnAvatarUrl()).thenAnswer((_) async => '');
    when(
      () => mockBackend.listCustomProfileFields(),
    ).thenAnswer((_) async => <Map<String, String>>[]);
    when(
      () => mockBackend.getOwnDisplayName(),
    ).thenAnswer((_) async => 'Alice');
    BareChatBackend.injectTestBackend(mockBackend);
    final am = AccountManager();
    await am.load();
    for (final u in users) {
      await am.addAccount(userId: u, homeserver: 'https://example.org');
    }
  }

  final boundary = GlobalKey();

  Future<void> pumpApp(
    WidgetTester tester,
    Size size,
    Widget home,
    List<String> users,
  ) async {
    await tester.runAsync(() => setUpAccounts(users));
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final loginRoute = AppRoutes.routes.whereType<GoRoute>().firstWhere(
      (r) => r.path == '/bc/login',
    );
    final router = GoRouter(
      initialLocation: '/',
      routes: [
        GoRoute(path: '/', builder: (c, s) => home),
        loginRoute,
        GoRoute(
          path: '/bc/whatsnew',
          builder: (c, s) => const Scaffold(body: Text('whatsnew')),
        ),
      ],
    );
    await tester.pumpWidget(
      RepaintBoundary(
        key: boundary,
        child: MaterialApp.router(
          debugShowCheckedModeBanner: false,
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          routerConfig: router,
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 500));
  }

  Future<void> shoot(WidgetTester tester, String name) async {
    late List<int> bytes;
    await tester.runAsync(() async {
      final ro =
          boundary.currentContext!.findRenderObject() as RenderRepaintBoundary;
      final image = await ro.toImage();
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      bytes = data!.buffer.asUint8List();
      image.dispose();
    });
    final d = Directory(outDir!)..createSync(recursive: true);
    File('${d.path}/$name.png').writeAsBytesSync(bytes);
  }

  for (final e in _sizes.entries) {
    final label = e.key;
    final size = e.value;

    testWidgets('01-chatlist-entry-$label', skip: skip, (tester) async {
      await pumpApp(
        tester,
        size,
        const BCChatList(rooms: [], isLoggedIn: true),
        ['alice'],
      );
      expect(findGlyph(BCIcons.swapH), findsOneWidget);
      await shoot(tester, '01-chatlist-entry-$label');
    });

    testWidgets('02-settings-entry-$label', skip: skip, (tester) async {
      await pumpApp(tester, size, const Scaffold(body: BCUserSettings()), [
        'alice',
      ]);
      final add = find.widgetWithText(OutlinedButton, 'Add account');
      await tester.scrollUntilVisible(
        add,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pump(const Duration(milliseconds: 500));
      expect(add, findsOneWidget);
      await shoot(tester, '02-settings-entry-$label');
    });

    testWidgets('03-switcher-$label', skip: skip, (tester) async {
      await pumpApp(
        tester,
        size,
        const BCChatList(rooms: [], isLoggedIn: true),
        ['alice', 'bob'],
      );
      await tester.tap(findGlyph(BCIcons.swapH));
      await tester.pumpAndSettle();
      expect(find.text('bob'), findsOneWidget);
      expect(find.widgetWithText(ListTile, 'Add account'), findsOneWidget);
      await shoot(tester, '03-switcher-$label');
    });

    testWidgets('04-add-account and 05-after-close-$label', skip: skip, (
      tester,
    ) async {
      await pumpApp(
        tester,
        size,
        const BCChatList(rooms: [], isLoggedIn: true),
        ['alice'],
      );
      await tester.tap(findGlyph(BCIcons.swapH));
      await tester.pumpAndSettle();
      expect(find.byType(BCLogin), findsOneWidget);
      expect(find.byKey(LoginKeys.addAccountClose), findsOneWidget);
      expect(
        find.text(
          'Your current account stays signed in. Close this screen to go back to it.',
        ),
        findsOneWidget,
      );
      await shoot(tester, '04-add-account-$label');

      await tester.tap(find.byKey(LoginKeys.addAccountClose));
      await tester.pumpAndSettle();
      expect(find.byType(BCLogin), findsNothing);
      expect(find.byType(BCChatList), findsOneWidget);
      expect(BareChatBackend().isLoggedIn, isTrue);
      expect(AccountManager().accounts.map((a) => a.userId), ['alice']);
      await shoot(tester, '05-after-close-$label');
    });
  }
}
