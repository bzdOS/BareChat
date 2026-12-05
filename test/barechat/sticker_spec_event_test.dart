// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// purpose: A sticker is sent as the Matrix spec event `m.sticker` (its own event
//   type; content body/info/url, no msgtype), never as an `m.room.message` with
//   msgtype m.sticker, which other clients show as an unknown message. A reply
//   keeps its m.relates_to. A backend with the queued typed send
//   (TypedEventSender: the core's persisted send queue, off the UI isolate) is
//   used in preference to the synchronous call-event send. A sticker the core
//   could only queue (offline) is shown as a queued bubble, like a message.
//   The local echo is an `m.sticker` event.
import 'dart:convert';

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'b3_chat_view_harness.dart';

const _roomId = '!r:localhost';

/// Records every send; a sticker must never reach sendMessage.
class _Backend extends B3ChatBackend {
  final typed = <({String type, Map<String, dynamic> content})>[];
  final messages = <String>[];

  @override
  Future<Map<String, dynamic>?> prepareStickerMedia(String roomId, String mxcUrl) async =>
      {'url': mxcUrl, 'info': {'mimetype': 'image/png', 'w': 64, 'h': 64}};

  @override
  Future<String?> sendMessage(String roomId, String contentJson, {String? sendToken}) async {
    messages.add(contentJson);
    return r'$msg';
  }

  @override
  Future<String?> sendCallEvent(String roomId, String eventType, String contentJson) async {
    typed.add((type: eventType, content: jsonDecode(contentJson) as Map<String, dynamic>));
    return r'$sticker';
  }

  @override
  Future<List<Map<String, dynamic>>> getPendingSends(String roomId) async => [];
}

/// The same backend with the queued typed send: the controller must use it.
class _QueuedBackend extends _Backend implements TypedEventSender {
  bool offline = false;

  @override
  Future<String?> sendTypedEvent(String roomId, String eventType, String contentJson,
      {String? sendToken}) async {
    typed.add((type: 'queued:$eventType', content: jsonDecode(contentJson) as Map<String, dynamic>));
    if (offline) throw const MessageQueuedException('txn-9');
    return r'$sticker';
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await BareChatBackend().init();
    await initializeDateFormatting();
  });
  tearDown(BareChatBackend.resetBackend);

  ChatController make(_Backend b) {
    BareChatBackend.injectTestBackend(b);
    final c = ChatController(_roomId, BareChatBackend());
    addTearDown(c.dispose);
    c.events = [];
    return c;
  }

  test('sticker is the event type m.sticker, content without msgtype', () async {
    final b = _Backend();
    final c = make(b);
    await c.sendSticker('mxc://s/stk');
    expect(b.messages, isEmpty, reason: 'not an m.room.message');
    expect(b.typed, hasLength(1));
    expect(b.typed.single.type, 'm.sticker');
    final content = b.typed.single.content;
    expect(content.containsKey('msgtype'), isFalse);
    expect(content['url'], 'mxc://s/stk');
    expect(content['body'], 'Sticker');
    expect((content['info'] as Map)['mimetype'], 'image/png');
    expect(c.events.first.eventType, 'm.sticker');
    expect(c.events.first.id, r'$sticker');
  });

  test('a reply keeps m.relates_to', () async {
    final b = _Backend();
    final c = make(b);
    c.replyTo = BCEvent(r'$orig',
        senderId: '@bob:localhost', body: 'hi', messageType: 'm.text',
        eventType: 'm.room.message', originServerTs: 1);
    await c.sendSticker('mxc://s/stk');
    final content = b.typed.single.content;
    expect(content.containsKey('msgtype'), isFalse);
    expect(((content['m.relates_to'] as Map)['m.in_reply_to'] as Map)['event_id'], r'$orig');
  });

  test('a backend with the queued typed send gets the sticker through it', () async {
    final b = _QueuedBackend();
    final c = make(b);
    await c.sendSticker('mxc://s/stk');
    expect(b.typed.map((e) => e.type), ['queued:m.sticker']);
    expect(b.typed.single.content.containsKey('msgtype'), isFalse);
    expect(c.events.first.id, r'$sticker');
  });

  test('a sticker the core only queued is a queued bubble, not an error', () async {
    final b = _QueuedBackend()..offline = true;
    final c = make(b);
    c.replyTo = BCEvent(r'$orig',
        senderId: '@bob:localhost', body: 'hi', messageType: 'm.text',
        eventType: 'm.room.message', originServerTs: 1);
    await c.sendSticker('mxc://s/stk');
    expect(c.events.first.status, BCEventStatus.queued);
    expect(c.events.first.eventType, 'm.sticker');
    expect(c.replyTo, isNull, reason: 'the reply is used up');
  });

  test('content always has info (the spec requires it)', () async {
    final b = _Backend();
    final c = make(b);
    await c.sendSticker('mxc://s/stk');
    expect(b.typed.single.content['info'], isA<Map>());
  });
}
