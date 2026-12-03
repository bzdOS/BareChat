// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
import 'dart:convert';

import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/generated/settings.g.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

// START_REDACTION_APPLIED_TEST
// purpose: A live redaction is applied to its target and never drawn itself.
// intent: Event shapes below are verbatim from a live capture of an encrypted
//   room, so the test covers what the core really delivers.
// END_REDACTION_APPLIED_TEST
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => SharedPreferences.setMockInitialValues({}));

  BCEvent ev(String json) =>
      BCEvent.fromJson(jsonDecode(json) as Map<String, dynamic>);

  const target = r'$XR3XNNNX7bJAw-Rz2ihDxjlz7Q1GMto7XNyRKLLNsFA';
  final message = ev(
    '{"body":"M","content":{"body":"M","msgtype":"m.text"},"event_type":"m.room.message","id":"$target","message_type":"m.text","origin_server_ts":1794935243196,"redacted":false,"sender_id":"@a:s","status":"sent"}',
  );
  final reaction = ev(
    '{"event_type":"m.reaction","id":"\$03p0EbwNNT6FP6L9SQ8THMoUdVOPxzAuq9NUs4r2jbM","content":{"m.relates_to":{"event_id":"$target","key":"👍","rel_type":"m.annotation"}},"redacted":false,"origin_server_ts":1794935250447}',
  );
  final unreact = ev(
    '{"event_type":"m.room.redaction","id":"\$ELHQMdFFAD_Nn6vgPDC_PK3YNoSJKewJljN2ohCIyQs","content":{"reason":"unreact","redacts":"\$03p0EbwNNT6FP6L9SQ8THMoUdVOPxzAuq9NUs4r2jbM"},"redacted":false,"origin_server_ts":1794935259462}',
  );
  final histReaction = ev(
    '{"event_type":"m.room.encrypted","id":"\$03p0EbwNNT6FP6L9SQ8THMoUdVOPxzAuq9NUs4r2jbM","content":{},"redacted":true,"origin_server_ts":1794935250447}',
  );
  final delRedaction = ev(
    '{"event_type":"m.room.redaction","id":"\$m1WHl3zdb_gtSVO8ebKZfR72ilvvAYJqKmrNF2olrck","content":{"reason":"del","redacts":"$target"},"redacted":false,"origin_server_ts":1794935287227}',
  );

  Future<ChatController> make() async {
    await BareChatBackend().init();
    return ChatController('!r:x', BareChatBackend());
  }

  test(
    'live unreact: recipient loses the reaction, no redaction bubble',
    () async {
      final c = await make();
      c.events = mergeIncomingEvents([message], [reaction], reactionIds: {});
      expect(c.groupedReactions()[target], isNotEmpty);
      final before = c.messageCount;
      c.events = mergeIncomingEvents(c.events, [unreact], reactionIds: {});
      expect(c.groupedReactions()[target] ?? const [], isEmpty);
      expect(c.filteredEvents.map((e) => e.id), [target]);
      expect(c.messageCount, before);
      expect(c.myMessages.where((e) => e.isRedaction), isEmpty);
    },
  );

  test('history after restart on a fresh controller: no bubble', () async {
    final c = await make();
    c.events = [unreact, histReaction, message];
    expect(c.filteredEvents.map((e) => e.id), [target]);
    expect(c.messageCount, 1);
  });

  test(
    'allowErase off (default): a peer redaction keeps the text and marks the message deleted',
    () async {
      final out = mergeIncomingEvents([message], [delRedaction], reactionIds: {});
      expect(out.map((e) => e.id), [target]);
      expect(out.single.redacted, isFalse);
      expect(out.single.body, 'M');
      expect(out.single.content?['body'], 'M');
      expect(out.single.isRemoteDeleted, isTrue);
      final c = await make();
      c.events = out;
      expect(c.filteredEvents.single.isRemoteDeleted, isTrue);
      expect(c.messageCount, 1);
    },
  );

  test('allowErase on: a peer redaction erases the local copy', () async {
    await AppState().setBool(SettingKeys.allowErase, true);
    try {
      final out = mergeIncomingEvents([message], [delRedaction], reactionIds: {});
      expect(out.map((e) => e.id), [target]);
      expect(out.single.redacted, isTrue);
      expect(out.single.body, '');
      expect(out.single.content, isEmpty);
      final c = await make();
      c.events = out;
      expect(c.filteredEvents.single.redacted, isTrue);
      expect(c.messageCount, 1);
    } finally {
      await AppState().setBool(SettingKeys.allowErase, false);
    }
  });

  test('sender who removed the message locally: echo adds nothing', () {
    final out = mergeIncomingEvents(<BCEvent>[], [
      delRedaction,
    ], reactionIds: {});
    expect(out, isEmpty);
  });

  test('top-level redacts is honoured', () {
    final r = ev(
      '{"event_type":"m.room.redaction","id":"\$x","redacts":"$target","content":{}}',
    );
    expect(r.redactsId, target);
  });
}
