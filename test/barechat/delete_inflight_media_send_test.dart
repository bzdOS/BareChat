// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// START_DELETE_INFLIGHT_MEDIA_SEND_TEST
// purpose: Deleting an own bubble whose send call has not returned yet works
//   for media and voice sends, the same way it does for text.
// intent: Only text sends registered themselves as in flight, so a delete of
//   a still-sending attachment, voice note or retried bubble fell through to
//   "no event to redact" and was refused. The delete now waits for the real
//   event id and redacts that; a failed send leaves nothing to redact.
// END_DELETE_INFLIGHT_MEDIA_SEND_TEST
import 'dart:async';

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/domain/voice_usecase.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _roomId = '!r:localhost';
const _me = '@me:localhost';

class _Backend implements MatrixBackend {
  final mediaGate = Completer<Map<String, dynamic>?>();
  final messageGate = Completer<String?>();
  final redacted = <String>[];

  @override
  String? get userId => _me;

  int? get serverUploadLimitBytes => null;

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
  }) => mediaGate.future;

  @override
  Future<String?> sendMessage(String roomId, String contentJson, {String? sendToken}) =>
      messageGate.future;

  @override
  Future<void> redact(String roomId, String eventId, {String? reason}) async {
    if (!eventId.startsWith(r'$')) throw Exception('invalid event id');
    redacted.add(eventId);
  }

  @override
  Future<List<Map<String, dynamic>>> getPendingSends(String roomId) async => [];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Voice extends VoiceUseCase {
  _Voice(super.backend);

  @override
  Future<RecordedVoice?> stopRecording() async => const RecordedVoice(
    path: '/nonexistent/v.m4a',
    bytes: [1, 2, 3],
    mimeType: 'audio/m4a',
    filename: 'voice.m4a',
  );
}

Future<void> _settle() =>
    Future<void>.delayed(const Duration(milliseconds: 20));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // VoiceUseCase eagerly creates a record package AudioRecorder().
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(
        const MethodChannel('com.llfbandit.record/messages'),
        (call) async => null,
      );
  setUpAll(() => SharedPreferences.setMockInitialValues({}));
  tearDown(BareChatBackend.resetBackend);

  ChatController make(_Backend b) {
    BareChatBackend.injectTestBackend(b);
    final c = ChatController(_roomId, BareChatBackend());
    addTearDown(c.dispose);
    c.events = [];
    return c;
  }

  test(
    'media send that succeeds: delete waits, then redacts the real id once',
    () async {
      final b = _Backend();
      final c = make(b);
      final sending = c.sendMedia([1, 2, 3], 'image/png', 'a.png', 'm.image');
      await _settle();
      final bubble = c.events.single;
      expect(bubble.id, startsWith('temp-'));

      final deleting = c.deleteMessage(bubble);
      await _settle();
      expect(b.redacted, isEmpty);

      b.mediaGate.complete({'event_id': r'$real1'});
      expect(await sending, r'$real1');
      expect(await deleting, isTrue);
      expect(b.redacted, [r'$real1']);
      expect(c.events.where((e) => e.id.startsWith('temp-')), isEmpty);
      expect(c.events.single.id, r'$real1');
      expect(c.events.single.redacted, isTrue);
    },
  );

  test('media send that fails: nothing is redacted and no temp bubble is '
      'left claiming to be sending', () async {
    final b = _Backend();
    final c = make(b);
    final sending = c.sendMedia([1, 2, 3], 'image/png', 'a.png', 'm.image');
    await _settle();
    final deleting = c.deleteMessage(c.events.single);
    await _settle();
    b.mediaGate.completeError(Exception('offline'));
    expect(await sending, isNull);
    await deleting;
    expect(b.redacted, isEmpty);
    expect(c.events.where((e) => e.status == BCEventStatus.sending), isEmpty);
  });

  // The old "retried bubble" cases (retrySend/retryVoiceSend resending a copy
  // from Dart) are gone with those methods: a failed send is retried by the
  // core under its own txn (chat_retry_pending_test.dart).
  test(
    'voice send: delete while pending redacts the real id once',
    () async {
      final b = _Backend();
      final c = make(b);
      final voice = _Voice(b);
      final sending = c.sendVoiceMessage(voice, durationMs: 1000);
      await _settle();
      expect(c.events.single.status, BCEventStatus.sending);

      final deleting = c.deleteMessage(c.events.single);
      await _settle();
      expect(b.redacted, isEmpty);

      b.mediaGate.complete({'event_id': r'$real3'});
      await sending;
      expect(await deleting, isTrue);
      expect(b.redacted, [r'$real3']);
      expect(c.events.single.id, r'$real3');
      expect(c.events.single.redacted, isTrue);
    },
  );
}
