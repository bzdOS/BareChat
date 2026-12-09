// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Sync rounds that bring nothing new must leave the screen
// idle for accessibility services (uiautomator waits for the semantics event
// stream to go quiet). The real SyncUseCase polls a fake core that answers
// every round with a fresh batch token and the same rooms; after the first
// rounds no semantics update and no frame may follow.
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_list.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/barechat/ui/widgets/chat_list_item.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Backend implements MatrixBackend {
  @override
  Future<void> syncStart({String? since}) async {}
  @override
  Future<BCSyncResult?> syncPoll() async =>
      BCSyncResult('batch-${polls++}', rooms: [
        BCRoom('!r:l', name: mutate ? 'Room $polls' : 'Room', latestEventTime: _recent + 1000,
            latestEvent: reactionTail
                ? BCEvent('\$re', senderId: '@a:l', body: '',
                    messageType: 'm.text', eventType: 'm.reaction',
                    originServerTs: _recent + 1000)
                : null),
        BCRoom('!s:l', name: 'Other', latestEventTime: _recent + 900),
      ]);
  int polls = 0;
  bool reactionTail = false;
  bool mutate = false;
  Duration readDelay = Duration.zero;
  @override
  bool get isLoggedIn => true;
  @override
  String? get userId => '@me:localhost';
  @override
  Future<List<BCRoom>> getRooms() async =>
      [
        BCRoom('!r:l', name: 'Room', latestEventTime: _recent + 1000),
        BCRoom('!s:l', name: 'Other', latestEventTime: _recent + 900),
      ];
  @override
  Future<BCMessagesResult> getMessages(String roomId,
          {String? from, int limit = 30}) async {
    await Future<void>.delayed(readDelay);
    return BCMessagesResult([
          BCEvent('\$e', senderId: '@a:l', body: 'hello preview',
              messageType: 'm.text', eventType: 'm.room.message',
              originServerTs: _recent + 1000),
      ]);
  }
  @override
  Future<BCRoom?> getRoom(String roomId) async =>
      BCRoom(roomId, name: 'Room', latestEventTime: _recent + 1000);
  @override
  Future<List<BCUser>> getMembers(String roomId) async => const [];
  @override
  Future<String?> getStateEvent(String roomId, String type) async => null;
  @override
  Future<String?> getRoomImagePack(String roomId) async => null;
  @override
  Future<List<String>> getIgnoredUsers() async => const [];
  @override
  Future<void> markRead(String roomId, String eventId) async {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Recent base time: rooms idle for over 30 days go to the collapsed
/// Inactive section, which these tests are not about.
final int _recent = DateTime.now().millisecondsSinceEpoch - 3600000;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final reactionTail in [false, true])
  testWidgets('chat list: identical sync rounds cause no semantics updates'
      '${reactionTail ? ' (room tail is a reaction)' : ''}', (tester) async {
    final handle = tester.ensureSemantics();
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
    await AppState().setRoomListFilter(BCChatFilter.all.name);
    final fake = _Backend()
      ..reactionTail = reactionTail
      ..readDelay = const Duration(milliseconds: 40);
    BareChatBackend.injectTestBackend(fake);
    addTearDown(BareChatBackend.resetBackend);
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final router = GoRouter(
      initialLocation: '/',
      routes: [
        GoRoute(path: '/', builder: (_, _) => const BCChatList()),
        GoRoute(path: '/bc/login', builder: (_, _) => const SizedBox()),
        GoRoute(path: '/bc/whatsnew', builder: (_, _) => const SizedBox()),
      ],
    );
    await tester.pumpWidget(MaterialApp.router(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      routerConfig: router,
    ));
    await BareChatBackend().startSync();
    // Warm up: let the seed read, hydration and the first rounds draw.
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump(const Duration(seconds: 1));
    }
    expect(find.byType(BCChatListItem), findsWidgets);
    final pollsBefore = fake.polls;
    var updates = 0;
    void onSem() => updates++;
    final owner = tester.binding.pipelineOwner.semanticsOwner!;
    owner.addListener(onSem);
    final treeBefore = _dump(tester);
    // Frames are drawn every 16 ms, as on a device, so a state that exists
    // only between two emissions of one round would be drawn.
    for (var i = 0; i < 6 * 63; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    owner.removeListener(onSem);
    expect(fake.polls - pollsBefore, greaterThanOrEqualTo(3),
        reason: 'the loop must really have delivered identical rounds');
    expect(_dump(tester), treeBefore);
    expect(updates, 0,
        reason: 'unchanged sync rounds must not emit semantics updates');
    BareChatBackend().stopSync();
    await tester.pump();
    handle.dispose();
  });

  // Control for the instrument: a round that really changes a visible label
  // must be seen by the same counters, otherwise "0 updates" proves nothing.
  testWidgets('control: a changing room name is counted as semantics updates',
      (tester) async {
    final handle = tester.ensureSemantics();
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
    await AppState().setRoomListFilter(BCChatFilter.all.name);
    final fake = _Backend()..mutate = true;
    BareChatBackend.injectTestBackend(fake);
    addTearDown(BareChatBackend.resetBackend);
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final router = GoRouter(
      initialLocation: '/',
      routes: [
        GoRoute(path: '/', builder: (_, _) => const BCChatList()),
        GoRoute(path: '/bc/login', builder: (_, _) => const SizedBox()),
        GoRoute(path: '/bc/whatsnew', builder: (_, _) => const SizedBox()),
      ],
    );
    await tester.pumpWidget(MaterialApp.router(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      routerConfig: router,
    ));
    await BareChatBackend().startSync();
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump(const Duration(seconds: 1));
    }
    var updates = 0;
    void onSem() => updates++;
    final owner = tester.binding.pipelineOwner.semanticsOwner!;
    owner.addListener(onSem);
    for (var i = 0; i < 6 * 63; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    owner.removeListener(onSem);
    expect(updates, greaterThan(0));
    BareChatBackend().stopSync();
    await tester.pump();
    handle.dispose();
  });

  testWidgets('open chat: identical sync rounds cause no semantics updates',
      (tester) async {
    final handle = tester.ensureSemantics();
    SharedPreferences.setMockInitialValues({});
    await initializeDateFormatting();
    final fake = _Backend();
    BareChatBackend.injectTestBackend(fake);
    addTearDown(BareChatBackend.resetBackend);
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(const MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      home: BCChatView(roomId: '!r:l'),
    ));
    await BareChatBackend().startSync();
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump(const Duration(seconds: 1));
    }
    expect(find.textContaining('hello preview'), findsWidgets);
    final pollsBefore = fake.polls;
    var updates = 0;
    void onSem() => updates++;
    final owner = tester.binding.pipelineOwner.semanticsOwner!;
    owner.addListener(onSem);
    final treeBefore = _dump(tester);
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(seconds: 1));
    }
    owner.removeListener(onSem);
    expect(fake.polls - pollsBefore, greaterThanOrEqualTo(3));
    expect(_dump(tester), treeBefore);
    expect(updates, 0,
        reason: 'unchanged sync rounds must not emit semantics updates');
    BareChatBackend().stopSync();
    await tester.pump();
    handle.dispose();
  });
}


String _dump(WidgetTester tester) => tester
    .binding.pipelineOwner.semanticsOwner!.rootSemanticsNode!
    .toStringDeep();
