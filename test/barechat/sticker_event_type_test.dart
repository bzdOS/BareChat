// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// purpose: Matrix interop for stickers. (a) sendSticker sends the spec event
//   type m.sticker with body/info/url content and no msgtype (never an
//   m.room.message with msgtype m.sticker, which other clients do not show as a
//   sticker). (b) Receiving: a spec m.sticker event (no msgtype) and a legacy
//   m.room.message with msgtype m.sticker both render as a sticker bubble, and
//   both count as a sticker for the chat-list order (RoomStore.bumpsOrder).
import 'dart:convert';

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/domain/room_store.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:barechat/barechat/ui/widgets/message_bubble.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'b3_chat_view_harness.dart';

const _roomId = '!r:localhost';

class _Backend extends B3ChatBackend {
  final sent = <({String type, Map<String, dynamic> content})>[];

  @override
  Future<Map<String, dynamic>?> prepareStickerMedia(String roomId, String mxcUrl) async =>
      {'url': mxcUrl, 'info': {'mimetype': 'image/png', 'w': 64, 'h': 64}};

  @override
  Future<String?> sendMessage(String roomId, String contentJson, {String? sendToken}) async {
    sent.add((type: 'm.room.message', content: jsonDecode(contentJson) as Map<String, dynamic>));
    return r'$msg';
  }

  @override
  Future<String?> sendCallEvent(String roomId, String eventType, String contentJson) async {
    sent.add((type: eventType, content: jsonDecode(contentJson) as Map<String, dynamic>));
    return r'$sticker';
  }

  @override
  Future<List<Map<String, dynamic>>> getPendingSends(String roomId) async => [];
}

Map<String, dynamic> _coreJson(String eventType, String msgtype, Map<String, dynamic> content) => {
  'id': 'e1',
  'sender_id': '@alice:example.org',
  'body': content['body'] ?? '',
  'formatted_body': '',
  'message_type': msgtype,
  'event_type': eventType,
  'origin_server_ts': 5,
  'redacted': false,
  'status': 'sent',
  'content': content,
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await BareChatBackend().init();
    await initializeDateFormatting();
  });
  tearDown(BareChatBackend.resetBackend);

  test('sendSticker sends event type m.sticker, body/url/info, no msgtype', () async {
    final b = _Backend();
    BareChatBackend.injectTestBackend(b);
    final c = ChatController(_roomId, BareChatBackend());
    addTearDown(c.dispose);
    c.events = [];
    await c.sendSticker('mxc://s/stk');
    expect(b.sent, hasLength(1));
    expect(b.sent.single.type, 'm.sticker');
    final content = b.sent.single.content;
    expect(content.containsKey('msgtype'), isFalse);
    expect(content['body'], isNotEmpty);
    expect(content['url'], 'mxc://s/stk');
    expect(content['info'], isA<Map>());
    expect(c.events.first.eventType, 'm.sticker');
  });

  final spec = _coreJson('m.sticker', '', {
    'body': 'cat.png',
    'url': 'mxc://example.org/st',
    'info': {'w': 64, 'h': 64, 'mimetype': 'image/png'},
  });
  final legacy = _coreJson('m.room.message', 'm.sticker', {
    'msgtype': 'm.sticker',
    'body': 'cat.png',
    'url': 'mxc://example.org/st',
    'info': {'w': 64, 'h': 64, 'mimetype': 'image/png'},
  });

  for (final entry in {'spec m.sticker event': spec, 'legacy msgtype m.sticker': legacy}.entries) {
    testWidgets('${entry.key} renders as a sticker bubble', (tester) async {
      final h = tester.ensureSemantics();
      final e = BCEvent.fromJson(entry.value);
      expect(e.messageType, 'm.sticker');
      await tester.runAsync(() => L10n.delegate.load(const Locale('en')));
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: Scaffold(
            body: BCMessageBubble(
              event: e,
              roomId: '!room:example.org',
              outgoing: false,
              canRedactOthers: false,
              reactions: const [],
              resolveMxc: (s) => s,
              isImage: true,
              imageUrl: 'mxc://example.org/st',
              encrypted: false,
              isPinned: false,
              ogDataList: const [],
              autoLoadImage: true,
              showCaptions: true,
              onReact: (_) {},
              onDelete: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('Unsupported'), findsNothing);
      expect(find.bySemanticsLabel(RegExp(r'Sticker cat\.png')), findsWidgets);
      h.dispose();
    });

    test('${entry.key} bumps the chat-list order', () {
      final e = BCEvent.fromJson(entry.value);
      expect(RoomStore.bumpsOrder(e, '@me:localhost'), isTrue);
    });
  }
}
