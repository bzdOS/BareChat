// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// A picture sent without a network keeps its picture when the bubble of the
// send gives way to the bubble of the core's queue. Before, the held bytes
// stayed under the first bubble's id and the second showed a name and a size
// until the queue's file was read.
import 'dart:typed_data';

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/features/outgoing_preview.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _roomId = '!r:localhost';

class _Offline implements MatrixBackend {
  @override
  String? get userId => '@me:localhost';
  @override
  Future<BCMessagesResult> getMessages(
    String roomId, {
    String? from,
    int limit = 30,
  }) async => BCMessagesResult(<BCEvent>[], end: '');
  @override
  Future<List<Map<String, dynamic>>> getPendingSends(String roomId) async => [
    for (final (txn, body, type) in [
      ('txn1', 'photo.png', 'm.image'),
      ('txn2', 'clip.mp4', 'm.video'),
    ])
      {
        'transaction_id': txn,
        'body': body,
        'msgtype': type,
        'wedged': false,
        'created_at_ms': 1,
        'content': {'x_local_media': 'mxc://local/$txn'},
      },
  ];

  @override
  dynamic noSuchMethod(Invocation invocation) {
    if (invocation.memberName == #sendMedia) {
      final image = invocation.positionalArguments[3] == 'photo.png';
      return Future<Map<String, dynamic>?>.error(
        MessageQueuedException(image ? 'txn1' : 'txn2'),
      );
    }
    return super.noSuchMethod(invocation);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('the bubble of the queue shows the picture of the send', () async {
    SharedPreferences.setMockInitialValues({});
    addTearDown(OutgoingPreview.clear);
    addTearDown(BareChatBackend.resetBackend);
    BareChatBackend.injectTestBackend(_Offline());
    final chat = ChatController(_roomId, BareChatBackend());
    addTearDown(chat.dispose);
    await chat.sendMedia(Uint8List(10), 'image/png', 'photo.png', 'm.image');
    await chat.sendMedia(
      Uint8List(20),
      'video/mp4',
      'clip.mp4',
      'm.video',
      thumbnailBytes: Uint8List(5),
      thumbnailMimeType: 'image/png',
    );
    expect(chat.events, hasLength(2));

    await chat.loadMessages();
    await pumpEventQueue();
    expect(
      chat.events.map((e) => e.id),
      unorderedEquals(['queued-txn1', 'queued-txn2']),
    );
    for (final e in chat.events) {
      expect(OutgoingPreview.of(e), isNotNull, reason: e.body);
    }
  });
}
