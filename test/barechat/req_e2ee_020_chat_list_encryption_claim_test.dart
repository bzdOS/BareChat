// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-E2EE-020 (requirements/map/e2ee_crypto.xml,
// requirements/audit/e2ee_crypto.xml, hub e2ee-claims): "The app never
// claims encryption a room does not have, and never denies encryption a
// room does have."
//
// Two independent failure directions, two tests:
//
// 1. False-positive claim — lib/barechat/ui/chat_list.dart:2069-2101 renders
//    an unconditional `SliverToBoxAdapter` with `Icons.lock_outline` and the
//    literal text "Chats are encrypted end-to-end" underneath the room list,
//    appended in the SAME `CustomScrollView` right after `_roomListSlivers`,
//    with no `if` gating it on any room's `isEncrypted`. It renders
//    identically whether the list holds zero, some, or all encrypted rooms.
//    Exercised here through `BCChatList`'s real DI seam (`rooms:`/
//    `isLoggedIn:` — see chat_list_di_seam_test.dart for the seam's own
//    rationale), so this drives the actual production widget tree, not a
//    stand-in harness.
//
// 2. False-negative staleness — lib/barechat/ui/chat_controller.dart:210
//    (`bool isEncrypted = false;`) is only ever assigned from
//    `loadRoomInfo()` (chat_controller.dart:480,
//    `isEncrypted = room?.isEncrypted ?? false;`), which itself only runs
//    from a handful of explicit call sites (initState, pull-to-refresh,
//    pin-list refresh, etc — chat_view.dart:1296/1364/2746/3054/4244/5227).
//    The controller's own live sync handler (`_syncSub =
//    _backend.onSync.listen(...)`, chat_controller.dart:167-183) reads
//    `room.typingUserIds` and `room.newEvents` off every incoming
//    `BCSyncResult` but never reads `room.isEncrypted` at all — so a room
//    whose encryption state flips from false to true entirely via a live
//    sync tick (the real two-client repro: one client presses "Enable", the
//    other accepts the resulting invite, and the server's own
//    `m.room.encryption` state event lands on both as an ordinary sync
//    update) leaves `ChatController.isEncrypted` on whatever it was at the
//    controller's last explicit `loadRoomInfo()` call — a value cached at
//    first build, exactly what the requirement forbids. This is exercised
//    with a real `ChatController` + `SyncUseCase` driven by a fake
//    `MatrixBackend` (same fake-backend/poll-result pattern as
//    sync_usecase_test.dart's `_FakeBackend`) — no live homeserver needed,
//    since the bug is entirely in how the controller reacts (or doesn't) to
//    an already-delivered sync batch.
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:barechat/barechat/ui/chat_list.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Same fake-`MatrixBackend` shape as sync_usecase_test.dart's `_FakeBackend`
/// — a scripted list of `syncPoll()` results, consumed one per call, plus a
/// fixed `getRoom` answer for `ChatController.loadRoomInfo()`'s initial read.
/// `noSuchMethod` covers every other abstract member `MatrixBackend`
/// declares that this test never touches.
class _FakeBackend implements MatrixBackend {
  final List<BCSyncResult?> pollResults;
  int _pollIndex = 0;
  BCRoom? roomForGetRoom;
  _FakeBackend(this.pollResults);

  @override
  Future<void> syncStart({String? since}) async {}

  @override
  Future<BCSyncResult?> syncPoll() async {
    if (_pollIndex >= pollResults.length) return null;
    return pollResults[_pollIndex++];
  }

  @override
  String? get userId => '@me:localhost';

  @override
  Future<BCRoom?> getRoom(String roomId) async => roomForGetRoom;

  @override
  Future<List<BCRoom>> getRooms() async => const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('REQ-E2EE-020 (1/2): chat list must not claim blanket encryption', () {
    setUpAll(() async {
      // Same ordering precedent as chat_list_di_seam_test.dart: prefs mock
      // registered before backend init, in the same callback, or backend
      // init hangs rather than throwing.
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

    Widget chatListOf(List<BCRoom> rooms) {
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
            builder: (context, state) =>
                const Scaffold(body: Text('fake login screen')),
          ),
          GoRoute(
            path: '/bc/rooms/:roomid',
            builder: (context, state) =>
                const Scaffold(body: Text('fake room screen')),
          ),
          GoRoute(
            path: '/bc/whatsnew',
            builder: (context, state) =>
                const Scaffold(body: Text('fake whatsnew screen')),
          ),
        ],
      );
      return MaterialApp.router(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        routerConfig: router,
      );
    }

    testWidgets(
      'a room list containing only an UNENCRYPTED room shows no '
      '"Chats are encrypted end-to-end" banner anywhere',
      (tester) async {
        tester.view.physicalSize = const Size(400, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final rooms = [
          BCRoom('!plain:s.org', name: 'Plain Room', isEncrypted: false),
        ];
        await tester.pumpWidget(chatListOf(rooms));
        await tester.pumpAndSettle();

        // Sanity: we're actually on the real populated chat list, not the
        // login screen or the empty-state branch.
        expect(find.text('fake login screen'), findsNothing);
        expect(find.text('Plain Room'), findsOneWidget);

        // The defect: this list-wide banner is unconditional in the current
        // code, so it renders even though every room shown is unencrypted.
        expect(
          find.text('Chats are encrypted end-to-end'),
          findsNothing,
          reason:
              'REQ-E2EE-020: the chat list must not claim a blanket '
              'encryption guarantee while an unencrypted room is present in '
              'the very list it is captioning',
        );
      },
      // FIXED (REQ-E2EE-020): chat_list.dart no longer renders this
      // unconditional list-wide banner at all — removed rather than gated
      // (see the comment left in its place in chat_list.dart) since the
      // per-room lock icon (chat_list_item.dart) and per-message indicator
      // (REQ-E2EE-004) already tell the truth about each room individually.
    );
  });

  group('REQ-E2EE-020 (2/2): encryption indicator must follow a live state '
      'change, not a value cached at first build', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    testWidgets(
      'ChatController.isEncrypted does not update when a live sync tick '
      'delivers the room with isEncrypted flipped true, with no '
      'loadRoomInfo() call in between',
      (tester) async {
        const roomId = '!enc:s.org';
        // Tick 1: server confirms the room as NOT yet encrypted (matches
        // what the initial loadRoomInfo() below also reads).
        final tick1 = BCSyncResult(
          'batch1',
          rooms: [BCRoom(roomId, name: 'Team Room', isEncrypted: false)],
        );
        // Tick 2: the exact real-world event this requirement's audit
        // describes — the homeserver's own m.room.encryption state event
        // has landed, and matrix-sdk (via barechat_get_rooms /
        // barechat_sync_poll) now reports this room isEncrypted, in an
        // ordinary sync batch — no app restart, no explicit refresh action.
        final tick2 = BCSyncResult(
          'batch2',
          rooms: [BCRoom(roomId, name: 'Team Room', isEncrypted: true)],
        );

        final backend = _FakeBackend([tick1, tick2])
          ..roomForGetRoom = BCRoom(
            roomId,
            name: 'Team Room',
            isEncrypted: false,
          );

        BareChatBackend.injectTestBackend(backend);
        addTearDown(BareChatBackend.resetBackend);

        final ctrl = ChatController(roomId, BareChatBackend());

        // Establish the baseline the same way the real chat screen does:
        // an explicit loadRoomInfo() call (chat_view.dart's initState).
        await ctrl.loadRoomInfo();
        expect(
          ctrl.isEncrypted,
          isFalse,
          reason: 'precondition: room starts unencrypted',
        );

        // Drive two real sync ticks purely through the live `onSync`
        // stream — no further loadRoomInfo() call at all, exactly the
        // real-world "server confirms it, UI never re-reads it" scenario.
        await BareChatBackend().startSync();
        addTearDown(() => BareChatBackend().stopSync());
        await tester.pump(const Duration(milliseconds: 1300));
        await tester.pump(const Duration(milliseconds: 1300));

        expect(
          ctrl.isEncrypted,
          isTrue,
          reason:
              'REQ-E2EE-020: once a live sync tick delivers this room '
              'with isEncrypted:true, the open chat screen\'s own indicator '
              'must follow that change instead of keeping the value read at '
              'the last explicit loadRoomInfo() call',
        );
        BareChatBackend().stopSync();
        ctrl.dispose();
      },
      // FIXED (REQ-E2EE-020): ChatController's onSync handler now applies
      // every delivered room's isEncrypted via _applyEncryptionState (the
      // same single write path loadRoomInfo() uses), so this no longer
      // stays stuck at whatever the last explicit loadRoomInfo() call read.
    );
  });
}
