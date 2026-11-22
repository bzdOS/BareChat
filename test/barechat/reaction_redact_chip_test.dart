// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// START_REACTION_REDACT_CHIP_TEST
// purpose: Proof that a redaction event removes the chip of the reaction it
//   revokes, for this user's own reaction and for a peer's reaction that
//   reached an encrypted room as a decrypted m.reaction.
// intent: No stand and no timer: events are fed through
//   [mergeIncomingEvents], the exact call the controller's sync listener makes.
//   The control assertion before each redaction proves the chip is visible, so
//   an empty result after it can only come from the redaction.
// END_REACTION_REDACT_CHIP_TEST
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _roomId = '!r:localhost';
const _msgId = r'$m';
const _peer = '@peer:localhost';
const _me = '@me:localhost';

BCEvent _message() => BCEvent(
  _msgId,
  senderId: _peer,
  body: 'hello',
  messageType: 'm.text',
  eventType: 'm.room.message',
  originServerTs: 1700000000000,
  content: <String, dynamic>{'body': 'hello', 'msgtype': 'm.text'},
);

BCEvent _reaction(
  String id, {
  String type = 'm.reaction',
  bool withRelation = true,
  String sender = _peer,
}) => BCEvent(
  id,
  senderId: sender,
  eventType: type,
  originServerTs: 1700000005000,
  content: withRelation
      ? <String, dynamic>{
          'm.relates_to': <String, dynamic>{
            'rel_type': 'm.annotation',
            'event_id': _msgId,
            'key': '👍',
          },
        }
      : <String, dynamic>{},
);

BCEvent _redaction(String targetId, {required String sender}) => BCEvent(
  r'$redaction',
  senderId: sender,
  eventType: 'm.room.redaction',
  originServerTs: 1700000009000,
  content: <String, dynamic>{'redacts': targetId},
);

class _FakeBackend implements MatrixBackend {
  @override
  String? get userId => _me;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

ChatController _controller() {
  BareChatBackend.injectTestBackend(_FakeBackend());
  final ctrl = ChatController(_roomId, BareChatBackend());
  addTearDown(ctrl.dispose);
  ctrl.events = [_message()];
  return ctrl;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => SharedPreferences.setMockInitialValues({}));
  tearDown(BareChatBackend.resetBackend);

  test('redacting own reaction removes its chip', () {
    final ctrl = _controller();
    ctrl.events = mergeIncomingEvents(ctrl.events, [
      _reaction(r'$own', sender: _me),
    ]);
    expect(ctrl.groupedReactions()[_msgId]?.length, 1);
    ctrl.events = mergeIncomingEvents(ctrl.events, [
      _redaction(r'$own', sender: _me),
    ]);
    expect(ctrl.groupedReactions()[_msgId], isNull);
    expect(ctrl.filteredEvents.map((e) => e.id).toList(), [_msgId]);
  });

  test('redacting a peer reaction decrypted in an encrypted room', () {
    final ctrl = _controller();
    ctrl.events = mergeIncomingEvents(ctrl.events, [
      _reaction(r'$X', type: 'm.room.encrypted', withRelation: false),
    ]);
    ctrl.events = mergeIncomingEvents(ctrl.events, [_reaction(r'$X')]);
    expect(ctrl.groupedReactions()[_msgId]?.length, 1);
    ctrl.events = mergeIncomingEvents(ctrl.events, [
      _redaction(r'$X', sender: _peer),
    ]);
    expect(ctrl.groupedReactions()[_msgId], isNull);
    expect(ctrl.filteredEvents.map((e) => e.id).toList(), [_msgId]);
  });
}
