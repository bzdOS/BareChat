// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// An idle screen must not change its semantics tree. On Android every
// semantics update becomes TYPE_WINDOW_CONTENT_CHANGED; while they keep
// coming, `uiautomator dump` answers "could not get idle state" and the
// scenario cannot read the screen. This test pumps the chat list and an open
// chat for several seconds of fake time and requires zero further updates.
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_list.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/config/setting_keys.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/widgets/fluffy_chat_app.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'b3_chat_view_harness.dart';
import 'support/semantics_update_spy.dart';

/// A backend whose sync answers every poll with the same room list, as the
/// core does while invites stay pending (`join=2 inv=2` on every round).
class _PollingBackend implements MatrixBackend {
  int polls = 0;
  @override
  Future<void> syncStart({String? since}) async {}
  @override
  Future<BCSyncResult?> syncPoll() async {
    polls++;
    return BCSyncResult(
      'b$polls',
      rooms: [
        for (var i = 0; i < 4; i++)
          BCRoom('!r$i:localhost', name: 'Room $i', memberCount: 2),
      ],
    );
  }

  @override
  bool get isLoggedIn => true;
  @override
  String? get userId => '@me:localhost';
  @override
  Future<List<BCRoom>> getRooms() async => const [];
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The scripted chat backend, but its sync answers every poll.
class _PollingChatBackend extends B3ChatBackend {
  int polls = 0;
  @override
  Future<BCSyncResult?> syncPoll() async {
    polls++;
    return BCSyncResult('b$polls', rooms: const []);
  }

  @override
  bool get isLoggedIn => true;
}

void main() {
  final spy = SpyTestBinding.ensureInitialized();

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

  /// Lets the screen settle, then returns what changed in the next 3 s.
  Future<List<String>> quietCheck(WidgetTester tester) async {
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    final from = spy.recorded.length;
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    return [
      for (var u = from; u < spy.recorded.length; u++)
        for (final n in spy.recorded[u])
          'update #$u node ${n.id} label="${n.label}" id="${n.identifier}"',
    ];
  }

  testWidgets('idle chat list sends no semantics updates', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    BareChatBackend.injectTestBackend(B3ChatBackend());
    addTearDown(BareChatBackend.resetBackend);
    final handle = tester.ensureSemantics();
    final rooms = List.generate(
      4,
      (i) => BCRoom('!r$i:localhost', name: 'Room $i', memberCount: 2),
    );
    await tester.pumpWidget(app(rooms, start: '/'));
    await tester.pumpAndSettle();
    final changes = await quietCheck(tester);
    expect(changes, isEmpty, reason: changes.take(20).join('\n'));
    handle.dispose();
  });

  testWidgets('idle open chat sends no semantics updates', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    BareChatBackend.injectTestBackend(B3ChatBackend());
    addTearDown(BareChatBackend.resetBackend);
    final handle = tester.ensureSemantics();
    final rooms = [BCRoom('!r:localhost', name: 'Room', memberCount: 2)];
    await tester.pumpWidget(app(rooms, start: '/bc/rooms/!r:localhost'));
    for (var i = 0; i < 15; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }
    expect(find.byType(BCChatView), findsOneWidget);
    final changes = await quietCheck(tester);
    expect(changes, isEmpty, reason: changes.take(20).join('\n'));
    handle.dispose();
  });

  testWidgets('chat list with a live 1 s sync loop sends no updates when '
      'every poll brings the same rooms', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final backend = _PollingBackend();
    BareChatBackend.injectTestBackend(backend);
    addTearDown(BareChatBackend.resetBackend);
    final sub = BareChatBackend().onSync.listen(
      // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
      (_) => BareChatBackend().notifyListeners(),
    );
    addTearDown(sub.cancel);
    final handle = tester.ensureSemantics();
    final router = GoRouter(
      initialLocation: '/',
      routes: [
        GoRoute(path: '/', builder: (_, _) => const BCChatList()),
        GoRoute(path: '/bc/login', builder: (_, _) => const SizedBox()),
        GoRoute(path: '/bc/whatsnew', builder: (_, _) => const SizedBox()),
      ],
    );
    await tester.pumpWidget(
      MaterialApp.router(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        routerConfig: router,
      ),
    );
    await BareChatBackend().startSync();
    final changes = await quietCheck(tester);
    // ignore: avoid_print
    print('polls=${backend.polls} changes=${changes.length}');
    // Prod fallback when no wake source is present is a 2 s safety timer
    // (lib/barechat/domain/sync_usecase.dart:542-548: "_safetyTimer = Timer(
    // const Duration(seconds: 2), ...)"), so 4 polls over the quiet window
    // proves the live loop ran; the guarded property is zero semantics updates.
    expect(backend.polls, greaterThan(3));
    expect(changes, isEmpty, reason: changes.take(20).join('\n'));
    BareChatBackend().stopSync();
    await tester.pump();
    handle.dispose();
  });

  testWidgets('the real App root with 1 s sync ticks sends no '
      'updates on an idle chat list', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final backend = _PollingBackend();
    BareChatBackend.injectTestBackend(backend);
    addTearDown(BareChatBackend.resetBackend);
    final sub = BareChatBackend().onSync.listen(
      // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
      (_) => BareChatBackend().notifyListeners(),
    );
    addTearDown(sub.cancel);
    final handle = tester.ensureSemantics();
    await tester.pumpWidget(const App());
    App.router.go('/bc/rooms');
    await tester.pumpAndSettle();
    await BareChatBackend().startSync();
    final changes = await quietCheck(tester);
    // ignore: avoid_print
    print('APP chat list=${find.byType(BCChatList).evaluate().length} polls=${backend.polls} changes=${changes.length}');
    expect(find.byType(BCChatList), findsOneWidget);
    // Prod fallback when no wake source is present is a 2 s safety timer
    // (lib/barechat/domain/sync_usecase.dart:542-548: "_safetyTimer = Timer(
    // const Duration(seconds: 2), ...)"), so 4 polls over the quiet window
    // proves the live loop ran; the guarded property is zero semantics updates.
    expect(backend.polls, greaterThan(3));
    expect(changes, isEmpty, reason: changes.take(20).join('\n'));
    BareChatBackend().stopSync();
    await tester.pump();
    handle.dispose();
  });

  testWidgets('the real App root with 1 s sync ticks sends no updates on an '
      'idle open chat', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final backend = _PollingChatBackend();
    BareChatBackend.injectTestBackend(backend);
    addTearDown(BareChatBackend.resetBackend);
    final sub = BareChatBackend().onSync.listen(
      // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
      (_) => BareChatBackend().notifyListeners(),
    );
    addTearDown(sub.cancel);
    final handle = tester.ensureSemantics();
    await tester.pumpWidget(const App());
    App.router.go('/bc/rooms/!r:localhost');
    await tester.pumpAndSettle();
    await BareChatBackend().startSync();
    final changes = await quietCheck(tester);
    // ignore: avoid_print
    print('APPCHAT chat view=${find.byType(BCChatView).evaluate().length} polls=${backend.polls} changes=${changes.length}');
    expect(find.byType(BCChatView), findsOneWidget);
    // Prod fallback when no wake source is present is a 2 s safety timer
    // (lib/barechat/domain/sync_usecase.dart:542-548: "_safetyTimer = Timer(
    // const Duration(seconds: 2), ...)"), so 4 polls over the quiet window
    // proves the live loop ran; the guarded property is zero semantics updates.
    expect(backend.polls, greaterThan(3));
    expect(changes, isEmpty, reason: changes.take(20).join('\n'));
    BareChatBackend().stopSync();
    await tester.pump();
    handle.dispose();
  });
}
