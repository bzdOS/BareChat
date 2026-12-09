// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
import 'dart:async';

import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/generated/settings.g.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _roomId = '!erase:localhost';

BCEvent _msg(String id, String body, int ts) => BCEvent(
  id,
  senderId: '@b:localhost',
  body: body,
  messageType: 'm.text',
  eventType: 'm.room.message',
  originServerTs: ts,
  content: {'body': body, 'msgtype': 'm.text'},
);

class _Backend implements MatrixBackend {
  List<BCEvent> initial = const [];
  Completer<BCMessagesResult> older = Completer();
  List<BCSyncResult?> polls = const [];
  int _i = 0;
  @override
  String? get userId => '@a:localhost';
  @override
  Future<void> syncStart({String? since}) async {}
  @override
  Future<BCSyncResult?> syncPoll() async =>
      _i >= polls.length ? null : polls[_i++];
  @override
  Future<void> markRead(String roomId, String eventId) async {}
  @override
  Future<BCMessagesResult> getMessages(String roomId,
      {String? from, int limit = 30}) {
    if (from == null) return Future.value(BCMessagesResult(initial, end: 'p1'));
    return older.future;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  tearDown(BareChatBackend.resetBackend);

  for (final variant in ['empty', 'overlap-original', 'overlap-redaction','older-x']) {
    testWidgets('erased message stays a stub: older page $variant', (tester) async {
      await AppState().setBool(SettingKeys.allowErase, true);
      final b = _Backend();
      final delr = _msg(r'$delr', 'delr-1', 3000);
      final hello = _msg(r'$hello', 'hello-from-b', 2000);
      final old = BCEvent(r'$old', senderId: '@b:localhost', eventType: 'm.room.encrypted',
          redacted: true, originServerTs: 1000, content: {});
      final x = BCEvent(r'$x', senderId: '@a:localhost', eventType: 'm.room.encrypted',
          redacted: true, originServerTs: 900, content: {});
      final ru = BCEvent(r'$ru', senderId: '@a:localhost', eventType: 'm.room.redaction',
          originServerTs: 950, content: {'redacts': r'$x', 'reason': 'unreact'});
      final redaction = {
        'id': r'$R',
        'sender_id': '@b:localhost',
        'event_type': 'm.room.redaction',
        'content': {'redacts': r'$delr', 'reason': 'del'},
        'origin_server_ts': 4000,
      };
      b.initial = [delr, hello, old, ru, x];
      b.polls = [
        BCSyncResult('b1', rooms: [
          BCRoom.fromJson({'id': _roomId, 'new_events': [redaction], 'limited': false}),
        ]),
      ];
      BareChatBackend.injectTestBackend(b);
      final ctrl = ChatController(_roomId, BareChatBackend());
      await tester.runAsync(ctrl.loadMessages);
      final f = ctrl.loadMore();
      expect(ctrl.loadingMore, isTrue);
      await BareChatBackend().startSync();
      await tester.pump(const Duration(seconds: 3));
      BareChatBackend().stopSync();
      expect(ctrl.filteredEvents.firstWhere((e) => e.id == r'$delr').redacted, isTrue,
          reason: 'before page lands');
      final page = switch (variant) {
        'overlap-original' => [delr, hello],
        'older-x' => [ru, x],
        'overlap-redaction' => [BCEvent.fromJson(redaction), delr, hello],
        _ => <BCEvent>[],
      };
      b.older.complete(BCMessagesResult(page, end: ''));
      await tester.runAsync(() => f);
      final shown = ctrl.filteredEvents;
      expect(shown.map((e) => e.id), contains(r'$delr'));
      expect(shown.firstWhere((e) => e.id == r'$delr').redacted, isTrue);
      expect(shown.map((e) => e.id), [r'$delr', r'$hello', r'$old']);
      ctrl.dispose();
      await AppState().setBool(SettingKeys.allowErase, false);
    });
  }
}
