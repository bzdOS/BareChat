// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-CHAT-064/065's own recorded gap ("media/voice sends still go through
// their own upload+send path, unchanged by this fix"), now closed for the
// image/video/file path: ChatController.sendMedia routes through
// MatrixBackend.sendMedia (native/barechat_core/src/lib.rs's
// barechat_send_media, wrapping matrix-sdk's own
// `RoomSendQueue::send_attachment`) instead of the old two-step
// uploadMediaForRoom + sendMessage. See
// native/barechat_core/src/lib.rs's `chat_064_065_repro` test module for the
// live, real-server proof of durability (kill mid-upload survives) and of
// the encrypted-attachment behavior (genuinely non-plaintext on the wire).
//
// This file covers the DART-SIDE half with a fake backend (no live
// homeserver needed):
//
// 1. A confirmed send's `content` map (the real url/file/info the send
//    queue's own ReplacedLocalEvent reported) is attached to the resolved
//    bubble immediately — required because mergeIncomingEvents (see its own
//    doc comment in chat_controller.dart) never replaces an event id already
//    present, so a contentless bubble would never get one from a later sync
//    tick either.
// 2. A durably-queued-but-unconfirmed media send renders as
//    `BCEventStatus.queued`, exactly like sendText's own MessageQueuedException
//    handling — not `error`.
// 3. A genuine, non-recoverable failure still renders `error`.
// 4. caption/replyEventId are forwarded to the backend call correctly.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:flutter_test/flutter_test.dart';

/// A scriptable fake covering only what these tests touch; `noSuchMethod`
/// covers every other abstract `MatrixBackend` member (same pattern as
/// req_chat_064_065_pending_sends_test.dart's `_FakeBackend`).
class _FakeBackend implements MatrixBackend {
  /// If set, `sendMedia` throws `MessageQueuedException(this)` instead of
  /// returning a result map.
  String? queueOnSend;

  /// If set (and [queueOnSend] is null), `sendMedia` throws this instead.
  Object? failOnSend;

  /// The `content` map a confirmed send returns, alongside a fixed event id.
  Map<String, dynamic>? contentOnSend;

  /// Captures every `sendMedia` call's arguments for assertion.
  final List<Map<String, dynamic>> calls = [];

  @override
  String? get userId => '@me:localhost';

  @override
  Future<Map<String, dynamic>?> sendMedia(
    String roomId,
    List<int> data,
    String mimeType,
    String filename, {
    String? caption,
    String? replyEventId,
    int? width,
    int? height,
    int? durationMs,
    bool isVoice = false,
    bool videoNote = false,
    List<int>? thumbnailBytes,
    String? thumbnailMimeType,
    int? thumbnailWidth,
    int? thumbnailHeight,
    String? sendToken,
  }) async {
    calls.add({
      'roomId': roomId,
      'mimeType': mimeType,
      'filename': filename,
      'caption': caption,
      'replyEventId': replyEventId,
      'isVoice': isVoice,
      'videoNote': videoNote,
    });
    if (queueOnSend != null) throw MessageQueuedException(queueOnSend!);
    if (failOnSend != null) throw failOnSend!;
    return {'event_id': '\$evt-real-id', 'content': contentOnSend};
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  const roomId = '!media:s.org';
  final bytes = List<int>.filled(10, 1);

  setUp(() {
    BareChatBackend.injectTestBackend(_FakeBackend());
  });
  tearDown(BareChatBackend.resetBackend);

  group(
    'REQ-CHAT-064/065 (media): ChatController.sendMedia routes through the durable send queue',
    () {
      test(
        'a confirmed send attaches the real content (url/info) the backend reported, '
        'not null — required so the bubble renders without waiting for a sync tick that '
        'will never replace an event id already known',
        () async {
          final backend = _FakeBackend()
            ..contentOnSend = {
              'url': 'mxc://server/real',
              'info': {'mimetype': 'image/png', 'size': 10},
            };
          BareChatBackend.injectTestBackend(backend);

          final ctrl = ChatController(roomId, BareChatBackend());
          addTearDown(ctrl.dispose);

          final eventId = await ctrl.sendMedia(
            bytes,
            'image/png',
            'photo.png',
            'm.image',
          );

          expect(eventId, '\$evt-real-id');
          expect(ctrl.events, hasLength(1));
          final sent = ctrl.events.single;
          expect(sent.id, '\$evt-real-id');
          expect(sent.messageType, 'm.image');
          expect(sent.status, isNot(BCEventStatus.error));
          expect(sent.status, isNot(BCEventStatus.queued));
          expect(
            sent.content,
            backend.contentOnSend,
            reason:
                'without this, mergeIncomingEvents would never backfill it later — '
                'see chat_controller.dart\'s own doc comment on why this can\'t just wait '
                'for the next sync tick',
          );
        },
      );

      test('MessageQueuedException marks the bubble queued, not error — same distinction '
          'sendText already makes for text', () async {
        final backend = _FakeBackend()..queueOnSend = 'txn-media-1';
        BareChatBackend.injectTestBackend(backend);

        final ctrl = ChatController(roomId, BareChatBackend());
        addTearDown(ctrl.dispose);

        final result = await ctrl.sendMedia(
          bytes,
          'image/png',
          'photo.png',
          'm.image',
        );

        expect(
          result,
          isNull,
          reason: 'sendMedia returns null on anything but a confirmed send',
        );
        expect(ctrl.events, hasLength(1));
        expect(
          ctrl.events.single.status,
          BCEventStatus.queued,
          reason:
              'REQ-CHAT-064/065: a durably-queued-but-unconfirmed media send must not '
              'be shown as BCEventStatus.error — that says "given up", which would not be '
              'true here',
        );
      });

      test(
        'a genuine (non-queued) failure still marks the bubble error, unchanged behavior',
        () async {
          final backend = _FakeBackend()
            ..failOnSend = Exception('rejected by server');
          BareChatBackend.injectTestBackend(backend);

          final ctrl = ChatController(roomId, BareChatBackend());
          addTearDown(ctrl.dispose);

          await ctrl.sendMedia(bytes, 'image/png', 'photo.png', 'm.image');

          expect(ctrl.events, hasLength(1));
          expect(ctrl.events.single.status, BCEventStatus.error);
        },
      );

      test(
        'caption and the active reply target are forwarded to the backend call',
        () async {
          final backend = _FakeBackend()
            ..contentOnSend = {'url': 'mxc://server/x'};
          BareChatBackend.injectTestBackend(backend);

          final ctrl = ChatController(roomId, BareChatBackend());
          addTearDown(ctrl.dispose);
          ctrl.replyTo = BCEvent(
            '\$original-msg',
            senderId: '@other:s.org',
            body: 'hi',
          );

          await ctrl.sendMedia(
            bytes,
            'image/png',
            'photo.png',
            'm.image',
            caption: 'a caption',
          );

          expect(backend.calls, hasLength(1));
          expect(backend.calls.single['caption'], 'a caption');
          expect(backend.calls.single['replyEventId'], '\$original-msg');
          expect(
            backend.calls.single['isVoice'],
            isFalse,
            reason:
                'ChatController.sendMedia never sends a voice message — voice notes go '
                'through a separate path (VoiceUseCase/sendVoiceMessage), unaffected by this fix',
          );
          // A successful media send clears the active reply target, same as sendText.
          expect(ctrl.replyTo, isNull);
        },
      );

      test(
        'a failed send names no server media on its error bubble and offers no '
        'Retry of its own: only the core, which holds the bytes, may offer it',
        () async {
          final backend = _FakeBackend()
            ..failOnSend = Exception('offline, gave up');
          BareChatBackend.injectTestBackend(backend);

          final ctrl = ChatController(roomId, BareChatBackend());
          addTearDown(ctrl.dispose);

          await ctrl.sendMedia(bytes, 'image/png', 'photo.png', 'm.image');

          final failed = ctrl.events.single;
          expect(failed.status, BCEventStatus.error);
          // What the send knew (the size) stays shown; nothing to download.
          expect(failed.content?.keys, ['info']);
          expect(failed.canRetry, isFalse);
        },
      );
    },
  );

  test(
    'a video note send forwards videoNote to the backend; any other send does not',
    () async {
      final backend = _FakeBackend()..contentOnSend = const {};
      BareChatBackend.injectTestBackend(backend);
      final ctrl = ChatController(roomId, BareChatBackend());
      addTearDown(ctrl.dispose);

      await ctrl.sendMedia(bytes, 'video/mp4', 'video-note.mp4', 'm.video',
          width: 480, height: 480, videoNote: true);
      await ctrl.sendMedia(bytes, 'video/mp4', 'clip.mp4', 'm.video');

      expect(backend.calls.map((c) => c['videoNote']), [true, false]);
    },
  );
}
