// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// START_OWN_SEND_TWIN_REDACT_TEST
// purpose: An own send confirmed through sync before sendMessage returns
//   shows once, and a later own redaction leaves no copy of the text.
// intent: The optimistic bubble used to stay next to the confirmed event and
//   then be renamed to the same id, so a redaction hit only one of two.
// END_OWN_SEND_TWIN_REDACT_TEST
import 'dart:async';

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _roomId = '!r:localhost';
const _me = '@me:localhost';
const _realId = r'$real1';

class _GatedSendBackend implements MatrixBackend {
  final gate = Completer<String?>();

  @override
  String? get userId => _me;

  Future<String?> sendTextMessage(String roomId, String text) => gate.future;

  @override
  Future<String?> sendMessage(String roomId, String contentJson, {String? sendToken}) => gate.future;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

BCEvent _confirmed(String body) => BCEvent(
  _realId,
  senderId: _me,
  body: body,
  messageType: 'm.text',
  eventType: 'm.room.message',
  originServerTs: DateTime.now().millisecondsSinceEpoch,
  content: <String, dynamic>{'body': body, 'msgtype': 'm.text'},
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => SharedPreferences.setMockInitialValues({}));
  tearDown(BareChatBackend.resetBackend);

  test('confirmed event via sync before send returns: one event, then a '
      'redaction leaves no text', () async {
    final b = _GatedSendBackend();
    BareChatBackend.injectTestBackend(b);
    final c = ChatController(_roomId, BareChatBackend());
    addTearDown(c.dispose);
    c.events = [];

    final sending = c.sendText('del-me');
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(c.events.single.id, startsWith('temp-'));

    // The sync tick carrying the confirmed event arrives first.
    c.events = mergeIncomingEvents(c.events, [
      _confirmed('del-me'),
    ], myUserId: _me);
    b.gate.complete(_realId);
    await sending;

    expect(c.events.where((e) => e.id == _realId).length, 1);
    expect(c.events.length, 1);

    final redaction = BCEvent(
      r'$red1',
      senderId: _me,
      eventType: 'm.room.redaction',
      originServerTs: DateTime.now().millisecondsSinceEpoch,
      content: <String, dynamic>{'redacts': _realId},
    );
    c.events = mergeIncomingEvents(c.events, [redaction], myUserId: _me);
    expect(c.events.where((e) => e.id == _realId).single.redacted, isTrue);
    expect(c.events.where((e) => (e.body ?? '').contains('del-me')), isEmpty);
  });

  test('applyRedactions stubs every event that carries the target id', () {
    final twin = _confirmed('x');
    final out = applyRedactions(
      [twin, _confirmed('x')],
      [
        BCEvent(
          r'$red2',
          senderId: _me,
          eventType: 'm.room.redaction',
          content: <String, dynamic>{'redacts': _realId},
        ),
      ],
      null,
      eraseLocal: false,
      myUserId: _me,
    );
    expect(out.every((e) => e.redacted && (e.body ?? '').isEmpty), isTrue);
  });
}
