// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_CHAT_VIEW_ROOM_OPEN_NONBLOCKING_TEST
/// purpose: Opening a room must not wait for the server. The backend's member
///   list and ignored-user list take 5 s here (a slow network); the chat view
///   still has to render, take a tap and show the names and avatars the local
///   store already has within 1 s, and the controller's independent reads must
///   not queue behind the slow one.
// END_CHAT_VIEW_ROOM_OPEN_NONBLOCKING_TEST
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _slow = Duration(seconds: 5);

/// A backend on a slow network: the full member list and the ignored-user list
/// answer after [_slow]; the local member read and the local-state reads answer
/// at once.
class _SlowNetworkBackend implements MatrixBackend, LocalMembersSource {
  int fullMembersCalls = 0;
  int ignoredCalls = 0;

  /// The room's image pack; left null where the test binding's failing image
  /// fetch would add noise.
  String? emojiPack;

  @override
  String? get userId => '@me:localhost';
  @override
  Future<void> syncStart({String? since}) async {}
  @override
  Future<void> markRead(String roomId, String eventId) async {}
  @override
  Future<BCSyncResult?> syncPoll() async => null;
  @override
  Future<BCMessagesResult> getMessages(
    String roomId, {
    String? from,
    int limit = 30,
  }) async => BCMessagesResult([
    BCEvent(
      '\$m0',
      senderId: '@bob:localhost',
      senderName: 'bob',
      body: 'hello from bob',
      messageType: 'm.text',
      eventType: 'm.room.message',
      originServerTs: DateTime.now().millisecondsSinceEpoch,
    ),
  ], end: '');
  @override
  Future<BCRoom?> getRoom(String roomId) async =>
      BCRoom(roomId, name: 'Room', memberCount: 3, isEncrypted: false);
  @override
  Future<List<BCRoom>> getRooms() async => [
    BCRoom('!r:localhost', name: 'Room', memberCount: 3, isEncrypted: false),
  ];
  @override
  Future<String?> getStateEvent(String roomId, String eventType) async => null;
  @override
  Future<List<String>> getIgnoredUsers() async {
    ignoredCalls++;
    await Future<void>.delayed(_slow);
    return const [];
  }

  @override
  Future<String?> getRoomImagePack(String roomId) async => emojiPack;
  @override
  Future<String?> getUserImagePack() async => null;
  @override
  Future<List<BCUser>> getMembers(String roomId) async {
    fullMembersCalls++;
    await Future<void>.delayed(_slow);
    return [
      BCUser(
        '@bob:localhost',
        displayName: 'Bobby Full',
        disambiguatedName: 'Bobby Full',
        membership: 'join',
      ),
    ];
  }

  @override
  Future<List<BCUser>> getMembersLocal(String roomId) async => [
    BCUser(
      '@bob:localhost',
      displayName: 'Bobby Local',
      disambiguatedName: 'Bobby Local',
      membership: 'join',
    ),
  ];
  @override
  String? getAccessTokenSync() => null;
  @override
  Future<String?> decryptMedia(String jobId, String fileJson) async => null;
  @override
  Future<void> setTyping(String roomId, bool typing) async {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A backend with no local read: only the full list.
class _FullOnlyBackend implements MatrixBackend {
  @override
  Future<List<BCUser>> getMembers(String roomId) async => [BCUser('@a:x')];
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _SlowNetworkBackend backend;
  setUpAll(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await initializeDateFormatting();
    await BareChatBackend().init();
  });
  setUp(() {
    backend = _SlowNetworkBackend();
    BareChatBackend.injectTestBackend(backend);
  });
  tearDown(BareChatBackend.resetBackend);

  testWidgets(
    'chat view renders, takes a tap and shows local member names within 1 s '
    'while the member and ignored-user requests are 5 s away',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: const BCChatView(roomId: '!r:localhost'),
        ),
      );
      // One second of the fake clock, in frames.
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }

      // The slow calls were really started and have not answered.
      expect(backend.fullMembersCalls, 1);
      expect(backend.ignoredCalls, 1);

      // Rendered: the timeline message is on screen.
      expect(find.text('hello from bob'), findsOneWidget);

      // Names from the local store are already applied (avatars take the same path;
      // an avatar URL is left out here because the test binding fails every image fetch), the full list is not.
      expect(find.text('Bobby Local'), findsWidgets);
      expect(find.text('Bobby Full'), findsNothing);

      // A tap is processed: focus the composer and type into it.
      final field = find.byType(TextField).last;
      await tester.tap(field);
      await tester.pump();
      await tester.enterText(field, 'typed during the load');
      await tester.pump();
      expect(find.text('typed during the load'), findsOneWidget);

      // The full list replaces the local one when it arrives.
      await tester.pump(const Duration(seconds: 5));
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('Bobby Full'), findsWidgets);

      // Drain periodic timers started by the view.
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 6));
    },
  );

  testWidgets(
    'loadRoomInfo: power levels and custom emoji do not queue behind the '
    'slow ignored-user fetch',
    (tester) async {
      backend.emojiPack = '{"wave":{"url":"mxc://example.org/wave"}}';
      final ctrl = ChatController('!r:localhost', BareChatBackend());
      final done = ctrl.loadRoomInfo();
      await tester.pump(const Duration(seconds: 1));

      expect(ctrl.powerLevelsLoaded, isTrue);
      expect(
        ctrl.customEmoji,
        isNotEmpty,
        reason: 'custom emoji must load while the ignored-user fetch waits',
      );

      await tester.pump(const Duration(seconds: 5));
      await done;
      // flutter_test checks for pending timers before tear-downs run.
      ctrl.dispose();
    },
  );

  test('roomMembersLocal falls back to the full read without a local source',
      () async {
    final members = await roomMembersLocal(_FullOnlyBackend(), '!r:x');
    expect(members.map((m) => m.userId), ['@a:x']);
  });
}
