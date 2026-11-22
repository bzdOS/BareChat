// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => SharedPreferences.setMockInitialValues({}));

  BCEvent msg() => BCEvent(
    '\$m',
    senderId: BareChatBackend().userId,
    body: 'hi',
    messageType: 'm.text',
    eventType: 'm.room.message',
  );
  BCEvent plain() => BCEvent(
    '\$r1',
    senderId: BareChatBackend().userId,
    eventType: 'm.reaction',
    content: {
      'm.relates_to': {
        'rel_type': 'm.annotation',
        'event_id': '\$m',
        'key': 'x',
      },
    },
  );
  BCEvent enc() => BCEvent(
    '\$r2',
    senderId: BareChatBackend().userId,
    eventType: 'm.room.encrypted',
    content: {
      'ciphertext': 'abc',
      'm.relates_to': {
        'rel_type': 'm.annotation',
        'event_id': '\$m',
        'key': 'x',
      },
    },
  );

  for (final mk in {
    'plain m.reaction': plain,
    'encrypted annotation': enc,
  }.entries) {
    test('${mk.key}: no bubble, no count, not edit target', () async {
      await BareChatBackend().init();
      final c = ChatController('!r:x', BareChatBackend());
      c.events = [mk.value(), msg()];
      expect(c.filteredEvents.map((e) => e.id).toList(), ['\$m']);
      expect(c.messageCount, 1);
      expect(c.myMessages.map((e) => e.id).toList(), ['\$m']);
    });
  }
}
