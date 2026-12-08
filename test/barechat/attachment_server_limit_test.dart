// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-CHAT-049: ChatController.sendMedia checks an attachment against the
// homeserver's upload limit (m.upload.size, via MatrixBackend.mediaUploadLimit)
// as well as the local ceiling. A file between the two sizes is rejected with
// the existing size error; an unknown limit (-1 or a failing lookup) keeps the
// local ceiling alone.
import 'dart:async';
import 'dart:typed_data';

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _LimitBackend implements MatrixBackend {
  _LimitBackend(this.limit);
  final Future<int> Function() limit;
  int lookups = 0;

  @override
  String? get userId => '@me:localhost';

  @override
  Future<int> mediaUploadLimit() {
    lookups++;
    return limit();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const _mb = 1024 * 1024;

Future<void> _inject(_LimitBackend b) async {
  SharedPreferences.setMockInitialValues({});
  BareChatBackend.injectTestBackend(b);
}

void main() {
  // covers: REQ-CHAT-049
  test('an attachment between the server limit and the local default is '
      'rejected with the size error naming the server limit', () async {
    final b = _LimitBackend(() async => 10 * _mb);
    await _inject(b);
    final ctrl = ChatController('!r:localhost', BareChatBackend());
    addTearDown(ctrl.dispose);
    // The limit is fetched in the background, never inside the send.
    expect(BareChatBackend().serverUploadLimitBytes, isNull);
    await Future<void>.delayed(Duration.zero);
    await expectLater(
      ctrl.sendMedia(Uint8List(11 * _mb), 'video/mp4', 'a.mp4', 'm.video'),
      throwsA(
        isA<AttachmentTooLargeException>().having(
          (e) => e.limitBytes,
          'limitBytes',
          10 * _mb,
        ),
      ),
    );
    expect(b.lookups, 1);
  });

  // covers: REQ-CHAT-049
  test('unknown server limit (-1 or a failing lookup) keeps the local '
      'ceiling: an 11 MB file is not rejected by the size check', () async {
    for (final limit in <Future<int> Function()>[
      () async => -1,
      () async => throw Exception('boom'),
    ]) {
      final b = _LimitBackend(limit);
      await _inject(b);
      final ctrl = ChatController('!r:localhost', BareChatBackend());
      addTearDown(ctrl.dispose);
      // Passes the size check, then fails later on the stub (no upload):
      // anything but AttachmentTooLargeException proves the guard let it by.
      await expectLater(
        ctrl
            .sendMedia(Uint8List(11 * _mb), 'video/mp4', 'a.mp4', 'm.video')
            .then<Object?>((v) => v, onError: (Object e) => e),
        completion(isNot(isA<AttachmentTooLargeException>())),
      );
    }
  });

  // covers: REQ-CHAT-049
  test('a lookup that never completes holds the send for the bounded wait '
      'only (3 s), then the local ceiling applies', () async {
    final never = Completer<int>();
    final b = _LimitBackend(() => never.future);
    await _inject(b);
    final ctrl = ChatController('!r:localhost', BareChatBackend());
    addTearDown(ctrl.dispose);
    final r = await ctrl
        .sendMedia(Uint8List(11 * _mb), 'video/mp4', 'a.mp4', 'm.video')
        .then<Object?>((v) => v, onError: (Object e) => e)
        .timeout(const Duration(seconds: 6), onTimeout: () => 'HUNG');
    expect(r, isNot('HUNG'));
    expect(r, isNot(isA<AttachmentTooLargeException>()));
    expect(b.lookups, 1, reason: 'the fetch was started, once, in background');
  });
}
