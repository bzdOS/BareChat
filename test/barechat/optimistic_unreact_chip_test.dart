// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// START_UNREACT_CHIP_OPTIMISTIC_TEST
// purpose: An un-reacted reaction chip leaves the screen before the redact
//   round-trip settles.
// intent: deleteMessage used to drop a reaction only after the redact
//   confirmation; under load that lag kept the chip on screen past the
//   whole acceptance window. The chip now leaves at once, the mirror of
//   the local echo sendReaction inserts, and comes back only when the
//   redact fails and no sync tick has carried the server's copy back.
// END_UNREACT_CHIP_OPTIMISTIC_TEST
import 'dart:async';

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _roomId = '!r:localhost';
const _me = '@me:localhost';

class _UnreactBackend implements MatrixBackend {
  bool fail = false;

  /// When set, redact() parks until the completer fires: lets a test hold
  /// the redact round-trip open while asserting what is already on screen.
  Completer<void>? hang;

  /// Runs inside redact() before the outcome: simulates a sync tick
  /// arriving while the round-trip is in flight.
  void Function()? duringRedact;
  final redacted = <String>[];

  @override
  String? get userId => _me;

  @override
  Future<void> redact(String roomId, String eventId, {String? reason}) async {
    duringRedact?.call();
    if (fail) throw Exception('rejected');
    if (hang != null) await hang!.future;
    redacted.add(eventId);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

BCEvent _msg(String id, String body) => BCEvent(
  id,
  senderId: _me,
  body: body,
  messageType: 'm.text',
  eventType: 'm.room.message',
  originServerTs: 1700000000000,
  content: <String, dynamic>{'body': body, 'msgtype': 'm.text'},
);

BCEvent _reaction(String id, String target, String key) => BCEvent(
  id,
  senderId: _me,
  eventType: 'm.reaction',
  originServerTs: 1700000001000,
  content: <String, dynamic>{
    'm.relates_to': <String, dynamic>{
      'rel_type': 'm.annotation',
      'event_id': target,
      'key': key,
    },
  },
);

ChatController _controller(_UnreactBackend b, {bool autoDispose = true}) {
  BareChatBackend.injectTestBackend(b);
  final c = ChatController(_roomId, BareChatBackend());
  if (autoDispose) addTearDown(c.dispose);
  c.events = [_reaction(r'$r1', r'$a', '👍'), _msg(r'$a', 'first')];
  return c;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => SharedPreferences.setMockInitialValues({}));
  tearDown(BareChatBackend.resetBackend);

  test('chip is off screen before the redact round-trip settles', () async {
    final b = _UnreactBackend()..hang = Completer<void>();
    final c = _controller(b);
    final chip = c.events[0];
    final unreacting = c.deleteMessage(chip);
    await Future<void>.delayed(Duration.zero);
    expect(c.events.where((e) => identical(e, chip)), isEmpty);
    expect(c.events.map((e) => e.id), [r'$a']);
    b.hang!.complete();
    expect(await unreacting, isTrue);
    expect(b.redacted, [r'$r1']);
    expect(c.events.where((e) => e.id == r'$r1'), isEmpty);
  });

  test(
    'failed un-react restores the chip while sync has not echoed back',
    () async {
      final b = _UnreactBackend()..fail = true;
      final c = _controller(b);
      final chip = c.events[0];
      expect(await c.deleteMessage(chip), isFalse);
      expect(c.events.map((e) => e.id), [r'$r1', r'$a']);
      expect(c.events[0], same(chip));
    },
  );

  test(
    'failed un-react keeps the server copy a sync tick echoed back',
    () async {
      final b = _UnreactBackend()..fail = true;
      final c = _controller(b);
      final chip = c.events[0];
      final echo = _reaction(r'$r1', r'$a', '👍');
      b.duringRedact = () {
        c.events = mergeIncomingEvents(c.events, [echo]);
      };
      expect(await c.deleteMessage(chip), isFalse);
      final got = c.events.where((e) => e.id == r'$r1').toList();
      expect(got.length, 1);
      expect(got.single, same(echo));
    },
  );

  test(
    'toggleReaction un-react drops the chip before the round-trip too',
    () async {
      final b = _UnreactBackend()..hang = Completer<void>();
      final c = _controller(b);
      final toggled = c.toggleReaction(r'$a', '👍');
      await Future<void>.delayed(Duration.zero);
      expect(c.events.where((e) => e.eventType == 'm.reaction'), isEmpty);
      b.hang!.complete();
      expect(await toggled, isFalse);
    },
  );
}
