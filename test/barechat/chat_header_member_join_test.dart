// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// An open chat's header follows membership: when another user joins while the
// chat is open, the header count goes up without reopening the chat.
//
// A homeserver sends the room summary's joined count only in some syncs (not
// at all for a room with a name), so a sync can carry the join as an
// `m.room.member` event while the room row still holds the old count. The
// member list is the truth then, and the stale row must not undo it on the
// ticks that follow.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _roomId = '!joinhdr:localhost';

BCEvent _memberEvent(String id, String user) => BCEvent(
  id,
  senderId: user,
  eventType: 'm.room.member',
  content: {'membership': 'join'},
  originServerTs: 1700000000500,
);

class _JoinBackend implements MatrixBackend {
  /// One entry per sync tick; the last entry repeats.
  final List<BCRoom> ticks = [];
  List<BCUser> members = [BCUser('@me:localhost', membership: 'join')];
  int polls = 0;

  @override
  String? get userId => '@me:localhost';

  @override
  Future<void> syncStart({String? since}) async {}

  @override
  Future<void> markRead(String roomId, String eventId) async {}

  @override
  Future<Map<String, dynamic>> getReadUpTo(String roomId) async =>
      const {'read_up_to_event_id': null};
  @override
  Future<BCRoom?> getRoom(String roomId) async => null;
  @override
  Future<String?> getStateEvent(String roomId, String eventType) async => null;
  @override
  Future<String?> getRoomImagePack(String roomId) async => null;
  @override
  Future<List<String>> getIgnoredUsers() async => const [];
  @override
  Future<Map<String, dynamic>?> getPresence(String userId) async => null;

  @override
  Future<BCSyncResult?> syncPoll() async {
    final i = polls < ticks.length ? polls : ticks.length - 1;
    polls++;
    return BCSyncResult('b$polls', rooms: [ticks[i]]);
  }

  @override
  Future<List<BCUser>> getMembers(String roomId) async => members;

  @override
  Future<BCMessagesResult> getMessages(
    String roomId, {
    String? from,
    int limit = 30,
  }) async => BCMessagesResult(const [], end: '');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

BCRoom _row({List<BCEvent> events = const []}) => BCRoom(
  _roomId,
  name: 'Named room',
  membership: BCMembership.join,
  memberCount: 1, // the summary never changed: stale
  latestEventTime: 1700000000000,
  newEvents: events,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await initializeDateFormatting();
  });

  testWidgets(
    'a join delivered as a member event raises the header count and later stale rows keep it',
    (tester) async {
      final backend = _JoinBackend()
        ..ticks.addAll([
          _row(),
          _row(events: [_memberEvent(r'$j1', '@bob:localhost')]),
          _row(),
        ]);
      BareChatBackend.injectTestBackend(backend);
      addTearDown(BareChatBackend.resetBackend);
      await tester.pumpWidget(
        const MaterialApp(
          locale: Locale('ru'),
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: BCChatView(roomId: _roomId),
        ),
      );
      await BareChatBackend().startSync();
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 200));
      }
      expect(find.textContaining('· 1 участник'), findsWidgets);

      // Bob joins; only the member list knows (the room row still says 1).
      backend.members = [
        BCUser('@me:localhost', membership: 'join'),
        BCUser('@bob:localhost', membership: 'join'),
      ];
      for (var i = 0; i < 30 && backend.polls < 4; i++) {
        await tester.pump(const Duration(milliseconds: 500));
      }
      expect(backend.polls, greaterThanOrEqualTo(4));
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 200));
      }
      expect(
        find.textContaining('· 2 участника'),
        findsWidgets,
        reason: 'another user joined while the chat was open',
      );
      expect(find.textContaining('· 1 участник'), findsNothing);

      BareChatBackend().stopSync();
      await tester.pump(const Duration(seconds: 2));
    },
  );
}
