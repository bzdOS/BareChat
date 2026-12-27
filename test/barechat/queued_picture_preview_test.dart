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
import 'package:barechat/barechat/ui/widgets/bubble/pending_media.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _roomId = '!r:localhost';

class _Offline implements MatrixBackend {
  /// The core has the sends in hand and not yet in its queue.
  bool preparing = false;
  BCSyncResult? next;
  @override
  Future<BCSyncResult?> syncPoll() async {
    final result = next;
    next = null;
    return result;
  }

  @override
  Future<Map<String, dynamic>> getReadUpTo(String roomId) async => {};
  @override
  Future<void> syncStart({String? since}) async {}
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
        'msgtype': preparing ? 'm.file' : type,
        'wedged': false,
        'created_at_ms': 1,
        if (!preparing) 'content': {'x_local_media': 'mxc://local/$txn'},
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
  late _Offline core;
  late ChatController chat;
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    BareChatBackend.injectTestBackend(core = _Offline());
    chat = ChatController(_roomId, BareChatBackend());
  });
  tearDown(() {
    chat.dispose();
    OutgoingPreview.clear();
    BareChatBackend.resetBackend();
  });

  Future<void> send() async {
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
  }

  Future<void> reload() async {
    chat.nextToken = null;
    await chat.loadMessages();
    await pumpEventQueue();
  }

  void showsBoth(String when, {bool held = true}) {
    expect(
      {for (final e in chat.events) e.id: e.messageType},
      {'queued-txn1': 'm.image', 'queued-txn2': 'm.video'},
      reason: when,
    );
    for (final e in chat.events) {
      expect(isPendingMedia(e), isTrue, reason: '$when: ${e.body}');
      if (held) {
        expect(OutgoingPreview.of(e), isNotNull, reason: '$when: ${e.body}');
      }
    }
  }

  test('the bubble of the queue shows the picture of the send', () async {
    await send();
    await reload();
    showsBoth('queued');
  });

  test('a send the core still prepares stays a picture and a video', () async {
    core.preparing = true;
    await send();
    await reload();
    showsBoth('preparing');
    core.preparing = false;
    await reload();
    showsBoth('queued after that');
  });

  test('a send found again as a plain file becomes what it is', () async {
    core.preparing = true;
    await reload();
    expect(chat.events.map((e) => e.messageType), everyElement('m.file'));
    core.preparing = false;
    core.next = BCSyncResult('s1', rooms: [BCRoom(_roomId, name: 'r')]);
    await BareChatBackend().startSync();
    for (var i = 0; i < 100 && core.next != null; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    await pumpEventQueue();
    showsBoth('once the queue has it', held: false);
  });
}
