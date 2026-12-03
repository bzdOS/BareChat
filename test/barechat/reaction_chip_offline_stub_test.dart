// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// START_REACTION_CHIP_OFFLINE_STUB_TEST
// purpose: Offline-stub proof that a reaction becomes a chip in both
//   directions: an accepted event from the peer and this user's own send
//   before the server echoes it back through sync.
// intent: No stand and no timer: the peer path is fed through
//   [mergeIncomingEvents], the exact call the controller's sync listener
//   makes, and the own path through [ChatController.toggleReaction] against a
//   backend whose sendReaction succeeds but never emits a sync echo.
// END_REACTION_CHIP_OFFLINE_STUB_TEST
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:flutter/foundation.dart';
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

/// A backend that accepts a reaction send but never delivers the sync echo:
/// the offline stub of a send that reached the network with no round-trip.
class _NoEchoBackend implements MatrixBackend {
  int sends = 0;
  bool fail = false;

  @override
  String? get userId => _me;

  @override
  Future<void> sendReaction(
    String roomId,
    String eventId,
    String reaction,
  ) async {
    sends++;
    if (fail) throw Exception('offline');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

ChatController _controller(MatrixBackend backend) {
  BareChatBackend.injectTestBackend(backend);
  final ctrl = ChatController(_roomId, BareChatBackend());
  addTearDown(ctrl.dispose);
  ctrl.events = [_message()];
  return ctrl;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => SharedPreferences.setMockInitialValues({}));
  tearDown(BareChatBackend.resetBackend);

  test('accepted peer reaction is a chip', () {
    final ctrl = _controller(_NoEchoBackend());
    ctrl.events = mergeIncomingEvents(ctrl.events, [_reaction(r'$X')]);
    debugPrint(
      'stub: event_types=${ctrl.events.map((e) => e.eventType).toList()} '
      'grouped_keys=${ctrl.groupedReactions().keys.toList()}',
    );
    expect(ctrl.groupedReactions()[_msgId]?.length, 1);
    expect(ctrl.filteredEvents.map((e) => e.id).toList(), [_msgId]);
  });

  test('reaction arriving undecrypted, then decrypted, is a chip', () {
    final ctrl = _controller(_NoEchoBackend());
    ctrl.events = mergeIncomingEvents(ctrl.events, [
      _reaction(r'$X', type: 'm.room.encrypted', withRelation: false),
    ]);
    ctrl.events = mergeIncomingEvents(ctrl.events, [_reaction(r'$X')]);
    debugPrint(
      'stub: event_types=${ctrl.events.map((e) => e.eventType).toList()} '
      'grouped_keys=${ctrl.groupedReactions().keys.toList()}',
    );
    expect(
      ctrl.groupedReactions()[_msgId]?.length,
      1,
      reason:
          'the event is in the timeline under the same id, so the chip is '
          'missing in the merge below the widget, not in delivery',
    );
    expect(ctrl.filteredEvents.map((e) => e.id).toList(), [_msgId]);
  });

  test('own reaction shows a chip before the server echo', () async {
    final backend = _NoEchoBackend();
    final ctrl = _controller(backend);
    await ctrl.toggleReaction(_msgId, '👍');
    debugPrint(
      'stub: sends=${backend.sends} '
      'event_types=${ctrl.events.map((e) => e.eventType).toList()} '
      'grouped_keys=${ctrl.groupedReactions().keys.toList()}',
    );
    expect(backend.sends, 1);
    expect(
      ctrl.groupedReactions()[_msgId]?.length,
      1,
      reason: 'no server echo was delivered, the chip has to be the local one',
    );
    expect(ctrl.filteredEvents.map((e) => e.id).toList(), [_msgId]);
  });

  test('server echo replaces the local chip, not a second one', () async {
    final ctrl = _controller(_NoEchoBackend());
    await ctrl.toggleReaction(_msgId, '👍');
    ctrl.events = mergeIncomingEvents(ctrl.events, [
      _reaction(r'$server', sender: _me),
    ]);
    final chips = ctrl.groupedReactions()[_msgId]!;
    debugPrint(
      'stub: chips=${chips.map((e) => e.id).toList()} '
      'message_count=${ctrl.messageCount}',
    );
    expect(chips.length, 1);
    expect(chips.single.id, r'$server');
    expect(ctrl.messageCount, 1);
  });

  test('a failed own send leaves no chip', () async {
    final backend = _NoEchoBackend()..fail = true;
    final ctrl = _controller(backend);
    await ctrl.toggleReaction(_msgId, '👍');
    expect(ctrl.groupedReactions()[_msgId], isNull);
  });

  test('a failed own send surfaces the error to the caller', () async {
    final backend = _NoEchoBackend()..fail = true;
    final ctrl = _controller(backend);
    final errors = <Object>[];
    final added = await ctrl.toggleReaction(
      _msgId,
      '👍',
      onError: errors.add,
    );
    expect(added, isFalse);
    expect(errors.length, 1);
    expect(errors.single.toString(), contains('offline'));
  });

  test('a successful own send reports no error', () async {
    final backend = _NoEchoBackend();
    final ctrl = _controller(backend);
    final errors = <Object>[];
    final added = await ctrl.toggleReaction(
      _msgId,
      '👍',
      onError: errors.add,
    );
    expect(added, isTrue);
    expect(errors, isEmpty);
  });
}
