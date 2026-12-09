// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// After a restart the rows come from the local store and their previews are
// hydrated later; each hydration is a local re-emission on onSync with an
// empty nextBatch. The list must rebuild for it (the preview shows) without
// stamping "Synced". Here the backend's own onSync -> notifyListeners wiring
// is absent (as before init finishes), so the list's own subscription is the
// only thing that can rebuild.
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_list.dart';
import 'package:barechat/barechat/ui/widgets/chat_list_item.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Backend implements MatrixBackend {
  @override
  Future<void> syncStart({String? since}) async {}
  @override
  Future<BCSyncResult?> syncPoll() async => null;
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
          {String? from, int limit = 30}) async =>
      BCMessagesResult([
          BCEvent('\$e', senderId: '@a:l', body: 'hello preview',
              messageType: 'm.text', eventType: 'm.room.message',
              originServerTs: 1000),
      ]);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Recent base time: rooms idle for over 30 days go to the collapsed
/// Inactive section, which these tests are not about.
final int _recent = DateTime.now().millisecondsSinceEpoch - 3600000;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('local hydration re-emission rebuilds rows with the preview',
      (tester) async {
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
    BareChatBackend.injectTestBackend(_Backend());
    addTearDown(BareChatBackend.resetBackend);
    // Rows already restored from the store, no preview yet.
    BareChatBackend()
        .syncStoreForTest
        .merge([BCRoom('!r:l', name: 'Room', latestEventTime: _recent + 1000)]);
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
    // Settle the mount-time async work (hidden-id load) and draw the rows.
    for (var i = 0; i < 3; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.byType(BCChatListItem), findsOneWidget);
    expect(find.textContaining('hello preview'), findsNothing);
    // Restart: the seed read puts the row in, the hydration adds the preview.
    await BareChatBackend().startSync();
    // Let the seed read and the hydration run to the end WITHOUT drawing a
    // frame: a frame drawn meanwhile would show the preview whatever the
    // list does with the re-emissions.
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pump();
    expect(find.byType(BCChatListItem), findsWidgets);
    expect(find.textContaining('hello preview'), findsWidgets);
    expect(find.textContaining('Synced'), findsNothing);
    BareChatBackend().stopSync();
    await tester.pump();
  });
}
