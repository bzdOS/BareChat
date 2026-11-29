// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-PLAT-055: a Linux debug build once hit the framework assertion
// '_dependents.isEmpty' when the window grew from 1280x720 to 1280x800 while
// a room was open and Escape then returned to the chat list. This drives the
// real BCChatList and BCChatView through that sequence and requires that no
// framework exception is raised.
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_list.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:record_platform_interface/record_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _NoopRecordPlatform extends RecordPlatform {
  @override
  Future<void> create(String recorderId) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const _roomId = '!resize:localhost';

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
    await initializeDateFormatting();
  });

  setUp(() {
    RecordPlatform.instance = _NoopRecordPlatform();
  });

  /// Exceptions that are not the assertion under test (the known AppBar
  /// leading overflow, load errors without a session) are drained; the
  /// result is every exception text seen.
  List<String> drain(WidgetTester tester) {
    final seen = <String>[];
    Object? e;
    while ((e = tester.takeException()) != null) {
      seen.add(e.toString());
    }
    return seen;
  }

  Future<GoRouter> pumpApp(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final rooms = [BCRoom(_roomId, name: 'Resize room')];
    final router = GoRouter(
      initialLocation: '/bc/rooms',
      routes: [
        GoRoute(
          path: '/bc/rooms',
          builder: (c, s) => BCChatList(rooms: rooms, isLoggedIn: true),
        ),
        GoRoute(
          path: '/bc/rooms/:roomid',
          builder: (c, s) => BCChatView(roomId: s.pathParameters['roomid']!),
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
    addTearDown(router.dispose);
    await tester.pumpWidget(
      MaterialApp.router(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        routerConfig: router,
      ),
    );
    await tester.pumpAndSettle();
    return router;
  }

  Future<void> openRoom(WidgetTester tester, GoRouter router) async {
    router.go('/bc/rooms/${Uri.encodeComponent(_roomId)}');
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.byType(BCChatView), findsOneWidget);
  }

  Future<void> escape(WidgetTester tester) async {
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
  }

  Future<void> settleList(WidgetTester tester) async {
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.byType(BCChatView), findsNothing);
    expect(find.byType(BCChatList), findsOneWidget);
  }

  bool isDependents(String s) => s.contains('_dependents.isEmpty');

  final variants = <String, Future<void> Function(WidgetTester, GoRouter)>{
    'resize while room open, then Escape': (t, r) async {
      await openRoom(t, r);
      t.view.physicalSize = const Size(1280, 800);
      await t.pump(const Duration(milliseconds: 100));
      await escape(t);
    },
    'resize right before Escape with no pump between': (t, r) async {
      await openRoom(t, r);
      t.view.physicalSize = const Size(1280, 800);
      await escape(t);
    },
    'resize during the pop transition': (t, r) async {
      await openRoom(t, r);
      await escape(t);
      await t.pump(const Duration(milliseconds: 30));
      t.view.physicalSize = const Size(1280, 800);
    },
    'several resizes around Escape': (t, r) async {
      await openRoom(t, r);
      t.view.physicalSize = const Size(1280, 800);
      await t.pump(const Duration(milliseconds: 20));
      t.view.physicalSize = const Size(1280, 720);
      await t.pump(const Duration(milliseconds: 20));
      await escape(t);
      t.view.physicalSize = const Size(1280, 800);
      await t.pump(const Duration(milliseconds: 20));
      t.view.physicalSize = const Size(1280, 720);
    },
    'resize while the room is still opening': (t, r) async {
      r.go('/bc/rooms/${Uri.encodeComponent(_roomId)}');
      await t.pump(const Duration(milliseconds: 10));
      t.view.physicalSize = const Size(1280, 800);
      for (var i = 0; i < 20; i++) {
        await t.pump(const Duration(milliseconds: 50));
      }
      await escape(t);
    },
  };

  for (final entry in variants.entries) {
    testWidgets('REQ-PLAT-055: ${entry.key}: no _dependents assertion', (
      tester,
    ) async {
      final router = await pumpApp(tester);
      drain(tester);
      await entry.value(tester, router);
      await settleList(tester);
      final seen = drain(tester);
      expect(
        seen.where(isDependents),
        isEmpty,
        reason: 'InheritedElement unmounted with dependents: $seen',
      );
      // Any other framework exception in this sequence is also a failure:
      // an earlier version only looked for the one assertion and let a
      // different one pass unnoticed.
      expect(seen, isEmpty, reason: 'unexpected exceptions: $seen');
    });
  }
}
