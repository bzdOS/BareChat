// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// After sign-in the chat list must show the rooms of the first sync batch
// that carries rooms, without a second batch and without the centered
// spinner. The sign-in path starts the sync once (fromLogin); mounting the
// chat list on an empty store must not stop and restart that sync, because
// the restart aborts the first (slow, whole-account) request in the core
// and starts it over.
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
  int syncStarts = 0;
  int polls = 0;
  final List<BCRoom> firstBatch;
  _Backend(this.firstBatch);
  @override
  Future<void> syncStart({String? since}) async => syncStarts++;
  @override
  Future<BCSyncResult?> syncPoll() async {
    polls++;
    // Only the very first poll carries rooms; there is never a second batch.
    return polls == 1 ? BCSyncResult('b1', rooms: firstBatch) : null;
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('first login batch fills the list; sync is started once',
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
    final backend = _Backend([
      for (var i = 0; i < 40; i++) BCRoom('!r$i:l', name: 'Room $i'),
    ]);
    BareChatBackend.injectTestBackend(backend);
    addTearDown(BareChatBackend.resetBackend);
    // init() wires sync results to the backend's listeners; the test seam
    // replaces the use case without that wiring, so do it here.
    final sub = BareChatBackend().onSync.listen(
      // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
      (_) => BareChatBackend().notifyListeners(),
    );
    addTearDown(sub.cancel);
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
    // What the login form does right after navigating to the list.
    await BareChatBackend().startSync(fromLogin: true);
    // Prod (lib/barechat/domain/sync_usecase.dart:524-548): start drains one
    // poll immediately, then re-arms on a 2s safety timer when no wake source
    // is present (this fake has none). The first poll returns the batch.
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(seconds: 2));
    await tester.pump(const Duration(milliseconds: 100));
    expect(backend.polls, greaterThanOrEqualTo(1));
    expect(BareChatBackend().rooms.length, 40);
    expect(find.textContaining('(40)'), findsWidgets);
    expect(find.byType(BCChatListItem), findsWidgets);
    expect(
      find.byWidgetPredicate((w) =>
          w is Center && w.child is CircularProgressIndicator),
      findsNothing,
      reason: 'the centered spinner must be gone once rooms are in',
    );
    expect(backend.syncStarts, 1,
        reason: 'mounting the list must not restart a sync the sign-in '
            'already started');
    BareChatBackend().stopSync();
    await tester.pump();
  });
}
