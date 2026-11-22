// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
import 'dart:async';

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A redacted event keeps its type but loses all content, including
/// m.relates_to, so a redacted encrypted reaction looks like
/// {type: m.room.encrypted, content: {}, redacted: true}.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => SharedPreferences.setMockInitialValues({}));

  BCEvent msg() => BCEvent(
    '\$m',
    senderId: 'u',
    body: 'hi',
    messageType: 'm.text',
    eventType: 'm.room.message',
  );
  BCEvent liveReaction() => BCEvent(
    '\$r',
    senderId: 'u',
    eventType: 'm.reaction',
    content: {
      'm.relates_to': {
        'rel_type': 'm.annotation',
        'event_id': '\$m',
        'key': 'x',
      },
    },
  );
  BCEvent redactedEnc(String id) => BCEvent.fromJson({
    'id': id,
    'sender_id': 'u',
    'event_type': 'm.room.encrypted',
    'redacted': true,
    'content': <String, dynamic>{},
  });

  test('redacted encrypted reaction: no bubble, no count', () async {
    await BareChatBackend().init();
    final c = ChatController('!r:x', BareChatBackend());
    c.events = [liveReaction(), msg()];
    expect(c.messageCount, 1);
    c.events = [redactedEnc('\$r'), msg()];
    expect(c.filteredEvents.map((e) => e.id).toList(), ['\$m']);
    expect(c.messageCount, 1);
    expect(c.myMessages.every((e) => e.id != '\$r'), isTrue);
  });

  test('redacted plain m.reaction: no bubble, no count', () async {
    await BareChatBackend().init();
    final c = ChatController('!r:x', BareChatBackend());
    final r = BCEvent(
      '\$r',
      senderId: 'u',
      eventType: 'm.reaction',
      redacted: true,
      content: {},
    );
    c.events = [r, msg()];
    expect(c.filteredEvents.map((e) => e.id).toList(), ['\$m']);
    expect(c.messageCount, 1);
  });

  test('redacted normal message still shows as deleted', () async {
    await BareChatBackend().init();
    final c = ChatController('!r:x', BareChatBackend());
    c.events = [msg()];
    c.events = [redactedEnc('\$m')];
    expect(c.filteredEvents.map((e) => e.id).toList(), ['\$m']);
    expect(c.messageCount, 1);
  });

  test('redacted reaction stays hidden after the controller is recreated',
      () async {
    SharedPreferences.setMockInitialValues({});
    await BareChatBackend().init();
    final first = ChatController('!restart:x', BareChatBackend());
    first.events = [liveReaction(), msg()];
    await first.reactionIdsLoaded;
    await Future<void>.delayed(Duration.zero);
    first.dispose();

    final second = ChatController('!restart:x', BareChatBackend());
    await second.reactionIdsLoaded;
    second.events = [redactedEnc('\$r'), msg()];
    expect(second.filteredEvents.map((e) => e.id).toList(), ['\$m']);
    expect(second.messageCount, 1);
    second.dispose();
  });

  test('redacted message is still shown as deleted after recreation',
      () async {
    SharedPreferences.setMockInitialValues({});
    await BareChatBackend().init();
    final first = ChatController('!restart2:x', BareChatBackend());
    first.events = [msg()];
    await first.reactionIdsLoaded;
    first.dispose();

    final second = ChatController('!restart2:x', BareChatBackend());
    await second.reactionIdsLoaded;
    second.events = [redactedEnc('\$m')];
    expect(second.filteredEvents.map((e) => e.id).toList(), ['\$m']);
    expect(second.messageCount, 1);
    second.dispose();
  });

  group('stored reaction ids never block the first timeline load', () {
    tearDown(() {
      ChatController.prefsProvider = SharedPreferences.getInstance;
    });

    test('storage throws: the timeline still loads', () async {
      SharedPreferences.setMockInitialValues({});
      await BareChatBackend().init();
      ChatController.prefsProvider = () async => throw StateError('no store');
      final c = ChatController('!throws:x', BareChatBackend());
      await c.loadMessages().timeout(const Duration(seconds: 10));
      c.dispose();
    });

    test('storage never answers: the timeline loads after the timeout',
        () async {
      SharedPreferences.setMockInitialValues({});
      await BareChatBackend().init();
      ChatController.prefsProvider = () => Completer<SharedPreferences>().future;
      final c = ChatController('!silent:x', BareChatBackend());
      await c.loadMessages().timeout(const Duration(seconds: 10));
      c.dispose();
    });
  });
}
