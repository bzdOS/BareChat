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

const _roomId = '!race:localhost';

BCEvent _msg(String id, String body, int ts) => BCEvent(id,
    senderId: '@b:localhost', body: body, messageType: 'm.text',
    eventType: 'm.room.message', originServerTs: ts,
    content: {'body': body, 'msgtype': 'm.text'});

BCEvent _hello() => _msg(r'$hello', 'hello-from-b', 2000);

class _Backend implements MatrixBackend {
  final pages = <Completer<BCMessagesResult>>[];
  List<BCSyncResult?> polls = const [];
  int _i = 0;
  @override
  String? get userId => '@a:localhost';
  @override
  Future<void> syncStart({String? since}) async {}
  @override
  Future<BCSyncResult?> syncPoll() async => _i >= polls.length ? null : polls[_i++];
  @override
  Future<void> markRead(String roomId, String eventId) async {}
  @override
  Future<BCMessagesResult> getMessages(String roomId, {String? from, int limit = 30}) {
    final c = Completer<BCMessagesResult>();
    pages.add(c);
    return c.future;
  }
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

BCSyncResult _tick(List<Map<String, dynamic>> evs) => BCSyncResult('b', rooms: [
      BCRoom.fromJson({'id': _roomId, 'new_events': evs, 'limited': false}),
    ]);

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  tearDown(BareChatBackend.resetBackend);

  // What the first page holds depends on when the server answered it.
  final variants = <String, List<BCEvent> Function()>{
    'page asked before the message was sent': () => [_hello()],
    'page with the original message': () => [_msg(r'$delr', 'delr-1', 3000), _hello()],
    'page with the redacted copy': () => [
          BCEvent(r'$delr', senderId: '@b:localhost', eventType: 'm.room.message',
              redacted: true, originServerTs: 3000, content: {}),
          _hello(),
        ],
  };
  for (final v in variants.entries)
  testWidgets('a message that arrived live and was erased stays a stub: ${v.key}', (tester) async {
    await AppState().setBool(SettingKeys.allowErase, true);
    final b = _Backend();
    b.polls = [
      _tick([
        {'id': r'$delr', 'sender_id': '@b:localhost', 'event_type': 'm.room.message',
         'content': {'body': 'delr-1', 'msgtype': 'm.text'}, 'origin_server_ts': 3000},
      ]),
      _tick([
        {'id': r'$R', 'sender_id': '@b:localhost', 'event_type': 'm.room.redaction',
         'content': {'redacts': r'$delr', 'reason': 'del'}, 'origin_server_ts': 4000},
      ]),
    ];
    BareChatBackend.injectTestBackend(b);
    final ctrl = ChatController(_roomId, BareChatBackend());
    final load = ctrl.loadMessages();
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await BareChatBackend().startSync();
    await tester.pump(const Duration(seconds: 3));
    BareChatBackend().stopSync();
    expect(ctrl.events.map((e) => e.id), contains(r'$delr'), reason: 'live message present before the page lands');
    b.pages.first.complete(BCMessagesResult(v.value(), end: ''));
    await tester.runAsync(() => load);
    final shown = ctrl.filteredEvents;
    expect(shown.map((e) => e.id), [r'$delr', r'$hello']);
    expect(shown.first.redacted, isTrue);
    ctrl.dispose();
    await AppState().setBool(SettingKeys.allowErase, false);
  });
}
