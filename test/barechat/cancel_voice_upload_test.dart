// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// START_CANCEL_VOICE_UPLOAD_TEST
// purpose: REQ-MEDIA-075. A voice message cancelled while it is being sent
//   never reaches the room: during the upload nothing is sent at all; while the
//   message send runs the core is asked to cancel it by the bubble id (the send
//   token), no redaction is needed and the bubble is gone; only when the core
//   says it was already sent is the real event redacted. A second voice send in
//   the same room is untouched.
// END_CANCEL_VOICE_UPLOAD_TEST
import 'dart:async';

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/voice_usecase.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:record_platform_interface/record_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'b3_chat_view_harness.dart';

const _roomId = '!r:localhost';

class _Backend extends B3ChatBackend {
  /// One gate per sendMessage call; completed by the test.
  final sendGates = <Completer<String?>>[];
  final sendTokens = <String?>[];
  final cancels = <({String room, String id})>[];
  final redacted = <String>[];
  bool cancelAnswer = true;

  @override
  Future<String?> sendMessage(String roomId, String contentJson,
      {String? sendToken}) {
    sendTokens.add(sendToken);
    final g = Completer<String?>();
    sendGates.add(g);
    return g.future;
  }

  @override
  Future<bool> cancelSend(String roomId, String localId) async {
    cancels.add((room: roomId, id: localId));
    return cancelAnswer;
  }

  @override
  Future<void> redact(String roomId, String eventId, {String? reason}) async {
    redacted.add(eventId);
  }

  @override
  Future<List<Map<String, dynamic>>> getPendingSends(String roomId) async => [];
}

/// VoiceUseCase whose upload stays pending until the test completes it; the
/// message send itself is the real [VoiceUseCase.sendVoice].
class _Voice extends VoiceUseCase {
  _Voice(super.backend);
  final uploadGates = <Completer<Map<String, dynamic>?>>[];

  @override
  Future<Map<String, dynamic>?> stopAndUpload(String roomId) {
    final g = Completer<Map<String, dynamic>?>();
    uploadGates.add(g);
    return g.future;
  }
}

class _NoRecord extends RecordPlatform {
  @override
  Future<void> create(String recorderId) async {}

  @override
  Future<void> dispose(String recorderId) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

Future<void> _settle() =>
    Future<void>.delayed(const Duration(milliseconds: 20));

const _media = {'url': 'mxc://localhost/abc', 'mimetype': 'audio/ogg'};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await BareChatBackend().init();
    await initializeDateFormatting();
    RecordPlatform.instance = _NoRecord();
  });
  tearDown(BareChatBackend.resetBackend);

  ({_Backend b, ChatController c, _Voice v}) make() {
    final b = _Backend();
    BareChatBackend.injectTestBackend(b);
    final c = ChatController(_roomId, BareChatBackend());
    addTearDown(c.dispose);
    c.events = [];
    return (b: b, c: c, v: _Voice(b));
  }

  test('cancel during the upload: nothing is ever sent', () async {
    final t = make();
    final sending = t.c.sendVoiceMessage(t.v, durationMs: 1000);
    await _settle();
    final bubble = t.c.events.single;

    expect(await t.c.cancelUpload(bubble), isTrue);
    t.v.uploadGates.single.complete(_media);
    await sending;

    expect(t.b.sendGates, isEmpty, reason: 'sendMessage must not be called');
    expect(t.b.cancels, isEmpty);
    expect(t.b.redacted, isEmpty);
    expect(t.c.events, isEmpty);
  });

  test('cancel while the message send runs: the core cancels by the bubble '
      'id, nothing is redacted, the bubble is gone', () async {
    final t = make();
    final sending = t.c.sendVoiceMessage(t.v, durationMs: 1000);
    await _settle();
    final bubble = t.c.events.single;
    t.v.uploadGates.single.complete(_media);
    await _settle();
    expect(t.b.sendGates, hasLength(1));
    expect(t.b.sendTokens.single, bubble.id, reason: 'token names the bubble');

    final cancelled = t.c.cancelUpload(bubble);
    await _settle();
    // The core aborts the pending send: the call ends as cancelled.
    t.b.sendGates.single.completeError(const MessageCancelledException());
    expect(await cancelled, isTrue);
    await sending;

    expect(t.b.cancels, [(room: _roomId, id: bubble.id)]);
    expect(t.b.redacted, isEmpty, reason: 'no event existed to redact');
    expect(t.c.events, isEmpty);
  });

  test('core says already sent: the real event id is redacted', () async {
    final t = make();
    t.b.cancelAnswer = false;
    final sending = t.c.sendVoiceMessage(t.v, durationMs: 1000);
    await _settle();
    final bubble = t.c.events.single;
    t.v.uploadGates.single.complete(_media);
    await _settle();

    final cancelled = t.c.cancelUpload(bubble);
    await _settle();
    expect(t.b.cancels, hasLength(1));
    expect(t.b.redacted, isEmpty, reason: 'the event id is not known yet');
    t.b.sendGates.single.complete(r'$real');
    await sending;
    expect(await cancelled, isTrue);

    expect(t.b.redacted, [r'$real']);
    expect(t.c.events.where((e) => e.id.startsWith('temp-')), isEmpty);
  });

  test('a second voice send in the room is untouched by the cancel', () async {
    final t = make();
    final first = t.c.sendVoiceMessage(t.v, durationMs: 1000);
    await _settle();
    final second = t.c.sendVoiceMessage(t.v, durationMs: 2000);
    await _settle();
    // New bubbles are inserted at the head of the list.
    final firstBubble = t.c.events.last;
    final secondBubble = t.c.events.first;
    t.v.uploadGates[0].complete(_media);
    t.v.uploadGates[1].complete(_media);
    await _settle();
    expect(t.b.sendGates, hasLength(2));
    expect(t.b.sendTokens, [firstBubble.id, secondBubble.id]);

    final cancelled = t.c.cancelUpload(firstBubble);
    await _settle();
    t.b.sendGates[0].completeError(const MessageCancelledException());
    expect(await cancelled, isTrue);
    await first;
    expect(t.b.cancels.map((e) => e.id), [firstBubble.id]);

    t.b.sendGates[1].complete(r'$two');
    await second;
    expect(t.c.events.map((e) => e.id), [r'$two']);
    expect(t.b.redacted, isEmpty);
  });
}
