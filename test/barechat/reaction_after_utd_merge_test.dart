// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:flutter_test/flutter_test.dart';

// START_REACTION_AFTER_UTD_MERGE_TEST
// purpose: A reaction that first reaches the client as an undecrypted
//   m.room.encrypted event and later, under the same event id, as the
//   decrypted m.reaction must still produce a reaction chip.
// intent: Events are fed by hand through mergeIncomingEvents, the same call the
//   controller's sync listener makes, so no timer or real time is involved.
//   The direct case proves the test can see a chip at all.
// END_REACTION_AFTER_UTD_MERGE_TEST
const _roomId = '!r:localhost';
const _msgId = r'$m';
const _reactionId = r'$X';

BCEvent _message() => BCEvent(
  _msgId,
  senderId: '@a:localhost',
  body: 'hello',
  messageType: 'm.text',
  eventType: 'm.room.message',
  originServerTs: 1700000000000,
  content: <String, dynamic>{'body': 'hello', 'msgtype': 'm.text'},
);

BCEvent _tick(String type, {required bool withRelation}) => BCEvent(
  _reactionId,
  senderId: '@a:localhost',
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

class _FakeBackend implements MatrixBackend {
  @override
  String? get userId => '@b:localhost';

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
  tearDown(BareChatBackend.resetBackend);

  test('reaction_direct: m.reaction from sync gives a chip', () {
    final ctrl = _controller();
    ctrl.events = mergeIncomingEvents(ctrl.events, [
      _tick('m.reaction', withRelation: true),
    ]);
    expect(ctrl.groupedReactions()[_msgId], isNotEmpty);
  });

  test('utd_then_reaction: same id, encrypted then m.reaction', () {
    final ctrl = _controller();
    ctrl.events = mergeIncomingEvents(ctrl.events, [
      _tick('m.room.encrypted', withRelation: false),
    ]);
    ctrl.events = mergeIncomingEvents(ctrl.events, [
      _tick('m.reaction', withRelation: true),
    ]);
    expect(
      ctrl.groupedReactions()[_msgId],
      isNotEmpty,
      reason:
          'no reaction after the undecrypted copy was replaced: the decrypted '
          'm.reaction reuses the id of the undecrypted event already in the '
          'timeline and was dropped by the merge',
    );
  });
}
