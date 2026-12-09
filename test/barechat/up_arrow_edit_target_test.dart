// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-CHAT-030: Up Arrow edits the newest own message only, and only once it
// is sent; never an older one.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../mocks/mock_matrix_backend.dart';

BCEvent _msg(String id, String sender, int ts,
        {BCEventStatus status = BCEventStatus.sent,
        String type = 'm.room.message'}) =>
    BCEvent(id,
        senderId: sender,
        body: id,
        messageType: 'm.text',
        eventType: type,
        originServerTs: ts,
        status: status);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late ChatController c;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    final mock = MockMatrixBackend();
    mock.fakeLogin('me', 'https://example.org');
    BareChatBackend.injectTestBackend(mock);
    c = ChatController('!r:x', BareChatBackend());
  });
  tearDown(() {
    c.dispose();
    BareChatBackend.resetBackend();
  });

  // events are newest-first
  test('newest own sent message is the target', () {
    c.events = [
      _msg(r'$3', '@other:x', 3),
      _msg(r'$2', '@me:example.org', 2),
      _msg(r'$1', '@me:example.org', 1),
    ];
    expect(c.upArrowEditTarget()?.id, r'$2');
  });

  test('newest own still sending: null, never the older sent one', () {
    c.events = [
      _msg(r'$2', '@me:example.org', 2, status: BCEventStatus.sending),
      _msg(r'$1', '@me:example.org', 1),
    ];
    expect(c.upArrowEditTarget(), isNull);
  });

  test('newest own failed: null', () {
    c.events = [
      _msg(r'$2', '@me:example.org', 2, status: BCEventStatus.error),
      _msg(r'$1', '@me:example.org', 1),
    ];
    expect(c.upArrowEditTarget(), isNull);
  });

  test('a redaction event is not a message: the newest real message counts',
      () {
    c.events = [
      _msg(r'$r', '@me:example.org', 3, type: 'm.room.redaction'),
      _msg(r'$1', '@me:example.org', 1),
    ];
    expect(c.upArrowEditTarget()?.id, r'$1');
  });

  test('no own messages: null', () {
    c.events = [_msg(r'$1', '@other:x', 1)];
    expect(c.upArrowEditTarget(), isNull);
  });
}
