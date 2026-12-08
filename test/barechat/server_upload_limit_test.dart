// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// START_SERVER_UPLOAD_LIMIT_TEST
// purpose: The composer's size check knows the homeserver upload limit on the
//   first send of a session, retries a failed lookup later, and never lets a
//   lookup of a previous account decide for the next one.
// intent: REQ-CHAT-049's check read a getter that answered null on its first
//   call and gave up for the whole session after two failed lookups, so a
//   file over the server's m.upload.size (50 MiB) but under the local ceiling
//   (200 MiB) was shown as a bubble and only then refused by the server.
// END_SERVER_UPLOAD_LIMIT_TEST
import 'dart:async';
import 'dart:typed_data';

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _mb = 1024 * 1024;

class _Backend implements MatrixBackend {
  _Backend(this.limit);
  final Future<int> Function(int call) limit;
  int lookups = 0;
  int mediaSends = 0;

  @override
  String? get userId => '@me:localhost';

  @override
  Future<int> mediaUploadLimit() => limit(++lookups);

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
    mediaSends++;
    throw Exception('stub: no upload');
  }

  @override
  Future<List<Map<String, dynamic>>> getPendingSends(String roomId) async =>
      const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<Object?> _send(ChatController c, int bytes) => c
    .sendMedia(Uint8List(bytes), 'application/octet-stream', 'f.bin', 'm.file')
    .then<Object?>((v) => v, onError: (Object e) => e);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final savedRetry = BareChatBackend.limitRetryAfter;
  setUpAll(() => SharedPreferences.setMockInitialValues({}));
  tearDown(() {
    BareChatBackend.limitRetryAfter = savedRetry;
    BareChatBackend.resetBackend();
  });

  ChatController make(_Backend b) {
    BareChatBackend.injectTestBackend(b);
    final c = ChatController('!r:localhost', BareChatBackend());
    addTearDown(c.dispose);
    c.events = [];
    return c;
  }

  // covers: REQ-CHAT-049
  test('the very first send of a session is checked against a limit that '
      'lands a moment after the lookup starts (50 MiB + 1 vs 50 MiB)', () async {
    final b = _Backend((_) async {
      await Future<void>.delayed(const Duration(milliseconds: 150));
      return 50 * _mb;
    });
    final c = make(b);
    final r = await _send(c, 50 * _mb + 1);
    expect(r, isA<AttachmentTooLargeException>());
    expect((r as AttachmentTooLargeException).limitBytes, 50 * _mb);
    expect(b.mediaSends, 0, reason: 'rejected before any upload or bubble');
    expect(c.events, isEmpty);
  });

  // covers: REQ-CHAT-049
  test('a file exactly at the server limit is not rejected', () async {
    final b = _Backend((_) async => 50 * _mb);
    final c = make(b);
    final r = await _send(c, 50 * _mb);
    expect(r, isNot(isA<AttachmentTooLargeException>()));
    expect(b.mediaSends, 1);
  });

  // covers: REQ-CHAT-049
  test('two failed lookups do not end the lookups for the session: a later '
      'send retries and rejects the over-limit file', () async {
    BareChatBackend.limitRetryAfter = Duration.zero;
    final b = _Backend((n) async {
      if (n <= 2) throw Exception('network cut');
      return 50 * _mb;
    });
    final c = make(b);
    expect(await _send(c, 51 * _mb), isNot(isA<AttachmentTooLargeException>()));
    expect(await _send(c, 51 * _mb), isNot(isA<AttachmentTooLargeException>()));
    expect(await _send(c, 51 * _mb), isA<AttachmentTooLargeException>());
    expect(b.lookups, 3);
  });

  // covers: REQ-CHAT-049
  test('a failed lookup is not repeated on every call: within the retry '
      'delay the getter starts no second lookup', () async {
    BareChatBackend.limitRetryAfter = const Duration(hours: 1);
    final b = _Backend((n) async => throw Exception('network cut'));
    final c = make(b);
    for (var i = 0; i < 5; i++) {
      await _send(c, 1);
      BareChatBackend().serverUploadLimitBytes;
    }
    expect(b.lookups, 1);
  });

  // covers: REQ-CHAT-049
  test('a lookup of the previous account that lands late does not set the '
      'limit of the next one', () async {
    final first = Completer<int>();
    final second = Completer<int>();
    final b1 = _Backend((_) => first.future);
    BareChatBackend.injectTestBackend(b1);
    BareChatBackend().serverUploadLimitBytes; // starts the lookup on b1
    final b2 = _Backend((_) => second.future);
    BareChatBackend.injectTestBackend(b2); // account switch
    BareChatBackend().serverUploadLimitBytes; // starts the lookup on b2
    second.complete(50 * _mb);
    await Future<void>.delayed(Duration.zero);
    first.complete(1 * _mb); // the old account's answer arrives last
    await Future<void>.delayed(Duration.zero);
    expect(BareChatBackend().serverUploadLimitBytes, 50 * _mb);
  });
}
