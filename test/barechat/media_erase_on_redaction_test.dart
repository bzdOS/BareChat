// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Cached decrypted media of a locally erased message is deleted: an event with
// media that turns into a redacted, content-cleared event (own redaction, or
// allowErase for others, per applyRedactions) hands its mxc urls to the erase
// hook; a kept-history redaction does not.
import 'dart:io';

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final soAvailable = File(
    'native/barechat_core/target/debug/libbarechat_core.so',
  ).existsSync();

  BCEvent media(String id, String sender) => BCEvent(
    id,
    senderId: sender,
    body: 'pic.png',
    messageType: 'm.image',
    eventType: 'm.room.message',
    originServerTs: 1,
    content: {
      'msgtype': 'm.image',
      'file': {'url': 'mxc://example.org/$id'},
      'info': {
        'thumbnail_file': {'url': 'mxc://example.org/$id-t'},
      },
    },
  );
  BCEvent redaction(String id, String target, String sender) => BCEvent(
    id,
    senderId: sender,
    eventType: 'm.room.redaction',
    originServerTs: 2,
    content: {'redacts': target},
  );

  // covers: REQ-MEDIA-031
  group('erase cached media with the local erase rule', () {
    test('own redaction erases the event media', () async {
      await BareChatBackend().init();
      final c = ChatController('!r:x', BareChatBackend());
      final erased = <String>[];
      c.eraseMediaHook = (u) async => erased.addAll(u);
      c.events = [media('e1', '@me:x')];
      c.events = applyRedactions(
        c.events,
        [redaction('r1', 'e1', '@me:x')],
        null,
        eraseLocal: false,
        myUserId: '@me:x',
      );
      expect(erased, ['mxc://example.org/e1', 'mxc://example.org/e1-t']);
    }, skip: !soAvailable);

    test('others redaction erases only when allowErase applies', () async {
      await BareChatBackend().init();
      final c = ChatController('!r:x', BareChatBackend());
      final erased = <String>[];
      c.eraseMediaHook = (u) async => erased.addAll(u);
      c.events = [media('e2', '@bob:x')];
      // allowErase off: history is kept, media is kept.
      c.events = applyRedactions(
        c.events,
        [redaction('r2', 'e2', '@bob:x')],
        null,
        eraseLocal: false,
        myUserId: '@me:x',
      );
      expect(erased, isEmpty);
      c.events = [media('e3', '@bob:x')];
      c.events = applyRedactions(
        c.events,
        [redaction('r3', 'e3', '@bob:x')],
        null,
        eraseLocal: true,
        myUserId: '@me:x',
      );
      expect(erased, ['mxc://example.org/e3', 'mxc://example.org/e3-t']);
    }, skip: !soAvailable);
  });
}
