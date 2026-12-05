// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// With accessibility on, PipelineOwner.flushSemantics must never hit
// "RenderBox was not laid out: _RenderDeferredLayoutBox" (an OverlayPortal
// child, e.g. a Tooltip, collected before layout). This pumps the screens a
// Linux user sees first, with hover and long-press opening tooltips, and
// requires no exception after every pump.
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_list.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/barechat/ui/login.dart';
import 'package:barechat/barechat/ui/app_settings_page.dart';
import 'package:barechat/barechat/ui/platform_settings_page.dart';
import 'package:barechat/barechat/ui/theme_settings.dart';
import 'package:barechat/barechat/ui/user_settings.dart';
import 'package:barechat/config/setting_keys.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/widgets/theme_builder.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'b3_chat_view_harness.dart';

class _VideoNoteBackend extends B3ChatBackend {
  @override
  Future<BCMessagesResult> getMessages(
    String roomId, {
    String? from,
    int limit = 30,
  }) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    return BCMessagesResult([
      BCEvent(
        r'$vn',
        senderId: '@bob:localhost',
        senderName: 'Bob',
        body: 'video-note.mp4',
        messageType: 'm.video',
        eventType: 'm.room.message',
        content: {
          'msgtype': 'm.video',
          'url': 'mxc://localhost/v',
          'org.barechat.video_note': true,
          'info': {'w': 480, 'h': 480, 'duration': 4000},
        },
        originServerTs: now,
      ),
      BCEvent(
        r'$t',
        senderId: '@bob:localhost',
        senderName: 'Bob',
        body: 'hello',
        messageType: 'm.text',
        eventType: 'm.room.message',
        originServerTs: now,
      ),
    ], end: '');
  }
}

void main() {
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
    await AppSettings.init(loadWebConfigFile: false);
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({
      'whats_new_seen_version': 'test-version',
    });
    await AppState().setRoomListFilter(BCChatFilter.all.name);
    await AppState().setManualOrder(false);
  });

  Widget app(List<BCRoom> rooms, {required String start}) {
    final router = GoRouter(
      initialLocation: start,
      routes: [
        GoRoute(
          path: '/',
          builder: (context, state) =>
              BCChatList(rooms: rooms, isLoggedIn: true),
        ),
        GoRoute(
          path: '/bc/rooms/:roomid',
          builder: (context, state) =>
              BCChatView(roomId: state.pathParameters['roomid']!),
        ),
        GoRoute(
          path: '/bc/login',
          builder: (context, state) => const Scaffold(body: Text('login')),
        ),
        GoRoute(
          path: '/bc/whatsnew',
          builder: (context, state) => const Scaffold(body: Text('whatsnew')),
        ),
      ],
    );
    return MaterialApp.router(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      routerConfig: router,
    );
  }

  Future<void> settle(WidgetTester tester, [int n = 15]) async {
    for (var i = 0; i < n; i++) {
      await tester.pump(const Duration(milliseconds: 120));
      expect(tester.takeException(), isNull);
    }
  }

  /// Hovers and long-presses every Tooltip in the tree, one at a time.
  Future<void> openEveryTooltip(WidgetTester tester) async {
    final size = tester.view.physicalSize;
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    final tips = find.byType(Tooltip).evaluate().toList();
    for (final e in tips) {
      final box = e.renderObject;
      if (box is! RenderBox || !box.attached || !box.hasSize) continue;
      final c = box.localToGlobal(box.size.center(Offset.zero));
      if (c.dx < 0 || c.dy < 0 || c.dx > size.width || c.dy > size.height) continue;
      await mouse.moveTo(c);
      await tester.pump(const Duration(milliseconds: 700));
      expect(tester.takeException(), isNull, reason: 'hover at $c');
      await tester.pump(const Duration(milliseconds: 200));
      await mouse.moveTo(const Offset(1, 1));
      await tester.pump(const Duration(seconds: 2));
      expect(tester.takeException(), isNull);
    }
  }

  void phone(WidgetTester tester, {Size size = const Size(390, 844)}) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  for (final size in const [Size(390, 844), Size(1280, 800)]) {
  testWidgets('sign-in page: semantics and tooltips $size', (tester) async {
    phone(tester, size: size);
    BareChatBackend.injectTestBackend(B3ChatBackend());
    addTearDown(BareChatBackend.resetBackend);
    final handle = tester.ensureSemantics();
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: const BCLogin(),
      ),
    );
    await settle(tester);
    await openEveryTooltip(tester);
    handle.dispose();
  });

  testWidgets('chat list: semantics and tooltips $size', (tester) async {
    phone(tester, size: size);
    BareChatBackend.injectTestBackend(B3ChatBackend());
    addTearDown(BareChatBackend.resetBackend);
    final handle = tester.ensureSemantics();
    final rooms = <BCRoom>[
      for (var i = 0; i < 4; i++)
        BCRoom(
          '!r$i:localhost',
          name: 'Room $i',
          memberCount: 2,
          unreadCount: i,
        ),
    ];
    await tester.pumpWidget(app(rooms, start: '/'));
    await settle(tester);
    await openEveryTooltip(tester);
    handle.dispose();
  });

  testWidgets('open chat with a video note: semantics, hover, long press $size', (
    tester,
  ) async {
    phone(tester, size: size);
    BareChatBackend.injectTestBackend(_VideoNoteBackend());
    addTearDown(BareChatBackend.resetBackend);
    final handle = tester.ensureSemantics();
    await tester.pumpWidget(
      app([BCRoom('!r:localhost', name: 'Room', memberCount: 2)],
          start: '/bc/rooms/!r:localhost'),
    );
    await settle(tester);
    expect(find.byType(BCChatView), findsOneWidget);
    await openEveryTooltip(tester);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(tester.getCenter(find.text('hello')));
    await settle(tester, 5);
    await tester.longPress(find.text('hello'));
    await settle(tester, 8);
    handle.dispose();
  });
  }

  testWidgets('tooltip open on the chat list while a route is pushed over it',
      (tester) async {
    phone(tester);
    BareChatBackend.injectTestBackend(_VideoNoteBackend());
    addTearDown(BareChatBackend.resetBackend);
    final handle = tester.ensureSemantics();
    final rooms = [
      for (var i = 0; i < 3; i++)
        BCRoom('!r$i:localhost', name: 'Room $i', memberCount: 2),
    ];
    await tester.pumpWidget(app(rooms, start: '/'));
    await settle(tester);
    final ctx = tester.element(find.byType(BCChatList));
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    final tips = find.byType(Tooltip).evaluate().toList();
    for (final t in tips) {
      final box = t.renderObject! as RenderBox;
      await mouse.moveTo(box.localToGlobal(box.size.center(Offset.zero)));
      await tester.pump(const Duration(milliseconds: 600));
      expect(tester.takeException(), isNull);
      GoRouter.of(ctx).push('/bc/rooms/!r0:localhost');
      await settle(tester, 12);
      GoRouter.of(ctx).pop();
      await settle(tester, 12);
    }
    handle.dispose();
  });

  testWidgets('tooltip open on a list item that is scrolled away',
      (tester) async {
    phone(tester);
    BareChatBackend.injectTestBackend(_VideoNoteBackend());
    addTearDown(BareChatBackend.resetBackend);
    final handle = tester.ensureSemantics();
    final rooms = [
      for (var i = 0; i < 60; i++)
        BCRoom('!r$i:localhost', name: 'Room $i', memberCount: 2, unreadCount: i % 3),
    ];
    await tester.pumpWidget(app(rooms, start: '/'));
    await settle(tester);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    for (var round = 0; round < 6; round++) {
      final tips = find.byType(Tooltip).evaluate().toList();
      for (final t in tips) {
        final box = t.renderObject;
        if (!t.mounted || box is! RenderBox || !box.attached || !box.hasSize) {
          continue;
        }
        final c = box.localToGlobal(box.size.center(Offset.zero));
        if (c.dy < 0 || c.dy > 844 || c.dx < 0 || c.dx > 390) continue;
        await mouse.moveTo(c);
        await tester.pump(const Duration(milliseconds: 600));
        expect(tester.takeException(), isNull);
        await tester.drag(find.byType(Scrollable).first, const Offset(0, -900));
        await settle(tester, 6);
        await tester.drag(find.byType(Scrollable).first, const Offset(0, 900));
        await settle(tester, 6);
      }
      await tester.drag(find.byType(Scrollable).first, const Offset(0, -700));
      await settle(tester, 4);
    }
    handle.dispose();
  });

  for (final entry in <String, Widget Function()>{
    'app settings': () => const BCAppSettings(),
    'user settings': () => const BCUserSettings(),
    'theme settings': () => const BCThemeSettings(),
    'platform settings': () => const BCPlatformSettings(),
  }.entries) {
    testWidgets('${entry.key}: semantics and tooltips', (tester) async {
      phone(tester, size: const Size(1280, 800));
      BareChatBackend.injectTestBackend(B3ChatBackend());
      addTearDown(BareChatBackend.resetBackend);
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(
        ThemeBuilder(
          builder: (context, mode, color) => MaterialApp(
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            home: entry.value(),
          ),
        ),
      );
      await settle(tester);
      await openEveryTooltip(tester);
      handle.dispose();
    });
  }
}
