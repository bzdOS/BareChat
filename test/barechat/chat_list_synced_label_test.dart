// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// The chat list footer says "Synced <time>" only for the last poll the server
// actually answered. Starting the sync loop is not an answer: while every
// poll fails (for example HTTP 401) the footer must show the failure state.
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_list.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Backend implements MatrixBackend {
  _Backend({required this.failing});
  bool failing;
  int polls = 0;
  @override
  Future<void> syncStart({String? since}) async {}
  @override
  Future<BCSyncResult?> syncPoll() async {
    polls++;
    if (failing) throw Exception('HTTP 401 M_UNKNOWN_TOKEN');
    return BCSyncResult('b$polls', rooms: [BCRoom('!r:l', name: 'Room')]);
  }

  @override
  Future<void> enableEncryption(String roomId) async {}
  @override
  bool get isLoggedIn => true;
  @override
  String? get userId => '@me:localhost';
  @override
  Future<List<BCRoom>> getRooms() async => const [];
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<L10n> _mount(WidgetTester tester, _Backend backend,
    {bool cached = true}) async {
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
  BareChatBackend.injectTestBackend(backend);
  addTearDown(BareChatBackend.resetBackend);
  // Rooms already on screen (cached from an earlier session), so the list
  // and its footer are shown whatever the polls do.
  if (cached) {
    BareChatBackend().syncStoreForTest.merge([BCRoom('!r:l', name: 'Room')]);
  }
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
  // The list subscribes to the sync stream on its first build; the loop's
  // first poll is immediate now, so let the list exist before starting it.
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 100));
  // The sign-in path has started the sync loop by the time the list shows.
  await BareChatBackend().startSync();
  await tester.pump(const Duration(milliseconds: 100));
  // Pull to refresh: the screen restarts the loop itself and used to stamp
  // "Synced just now" as soon as that call returned.
  if (find.byType(Scrollable).evaluate().isNotEmpty) {
    await tester.fling(find.byType(Scrollable).first, const Offset(0, 300), 1000);
  }
  await tester.pump(const Duration(milliseconds: 100));
  await tester.pump(const Duration(seconds: 1));
  return L10n.of(tester.element(find.byType(BCChatList)));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('every poll failing: no Synced freshness, failure shown',
      (tester) async {
    final backend = _Backend(failing: true);
    final l10n = await _mount(tester, backend);
    await tester.pump(const Duration(seconds: 2));
    await tester.pump(const Duration(milliseconds: 100));
    expect(backend.polls, greaterThanOrEqualTo(1));
    expect(find.textContaining('Synced'), findsNothing);
    expect(find.textContaining('just now'), findsNothing);
    expect(find.text(l10n.chatListSyncFailedTapRetryLabel), findsOneWidget);
    BareChatBackend().stopSync();
    await tester.pump();
  });

  testWidgets('a successful poll shows Synced with its time', (tester) async {
    final backend = _Backend(failing: false);
    await _mount(tester, backend);
    await tester.pump(const Duration(seconds: 2));
    await tester.pump(const Duration(milliseconds: 100));
    expect(backend.polls, greaterThanOrEqualTo(1));
    expect(find.textContaining('Synced'), findsOneWidget);
    expect(find.textContaining('just now'), findsOneWidget);
    BareChatBackend().stopSync();
    await tester.pump();
  });

  testWidgets('failing sync, no cached rooms: no "No rooms yet" claim',
      (tester) async {
    final backend = _Backend(failing: true);
    final l10n = await _mount(tester, backend, cached: false);
    await tester.pump(const Duration(seconds: 2));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text(l10n.chatListNoRoomsYet), findsNothing);
    expect(find.text(l10n.chatListSyncFailedTitle), findsOneWidget);
    expect(find.textContaining('Synced'), findsNothing);
    BareChatBackend().stopSync();
    await tester.pump();
  });

  testWidgets('local re-emission does not clear a failed sync',
      (tester) async {
    final backend = _Backend(failing: true);
    final l10n = await _mount(tester, backend);
    await tester.pump(const Duration(seconds: 2));
    // A local room-list re-emission (no server batch token), as preview
    // hydration or a join mark does.
    BareChatBackend().syncStoreForTest.merge([BCRoom('!q:l', name: 'Other')]);
    await BareChatBackend().enableEncryption('!r:l');
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.textContaining('Synced'), findsNothing);
    expect(find.text(l10n.chatListSyncFailedTapRetryLabel), findsOneWidget);
    BareChatBackend().stopSync();
    await tester.pump();
  });
}
