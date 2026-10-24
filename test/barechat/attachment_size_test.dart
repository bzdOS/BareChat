// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Unit tests for REQ-CHAT-049's "invalid files are rejected with a specific
// error message identifying the problem" gap as it applies to ordinary
// message attachments (not just the wallpaper picker, which already had its
// own validation): ChatController.sendMedia now rejects anything over
// maxAttachmentBytes before ever touching the network, with a message that
// names the actual sizes involved rather than a generic failure.
import 'dart:typed_data';

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  setUpAll(() async {
    // Ephemeral (no dbPath) init — mirrors
    // thread_view_scroll_persistence_test.dart's setup. sendMedia's size
    // check runs before ever reaching a real backend call, so this works
    // the same whether or not the native library happens to be built in
    // this environment.
    await BareChatBackend().init();
  });

  // covers: REQ-CHAT-049
  group('REQ-CHAT-049: checkAttachmentSize (pure guard)', () {
    // A small custom limit here, not maxAttachmentBytes itself — proves the
    // boundary logic without allocating a real multi-hundred-MB buffer.
    test('throws when over the limit', () {
      expect(
        () => checkAttachmentSize(101, limitBytes: 100),
        throwsA(isA<AttachmentTooLargeException>()),
      );
    });

    test('does not throw exactly at the limit', () {
      expect(() => checkAttachmentSize(100, limitBytes: 100), returnsNormally);
    });

    test('does not throw comfortably under the limit', () {
      expect(() => checkAttachmentSize(1, limitBytes: 100), returnsNormally);
    });

    test('the real default limit is a generous, sane size (well over 1 MB, '
        'well under 10 GB)', () {
      expect(maxAttachmentBytes, greaterThan(1024 * 1024));
      expect(maxAttachmentBytes, lessThan(10 * 1024 * 1024 * 1024));
    });
  });

  // covers: REQ-CHAT-049
  group('REQ-CHAT-049: AttachmentTooLargeException', () {
    test(
      'formats a specific message naming both the file size and the limit',
      () {
        final e = AttachmentTooLargeException(
          250 * 1024 * 1024,
          maxAttachmentBytes,
        );
        expect(e.toString(), contains('250.0 MB'));
        expect(e.toString(), contains('200 MB'));
        expect(
          e.toString(),
          isNot(contains('Exception')),
          reason:
              'must read as a specific, human message, not a raw exception dump',
        );
      },
    );
  });

  // covers: REQ-CHAT-049
  group('REQ-CHAT-049: ChatController.sendMedia wires the size check in', () {
    test('an attachment over the limit throws AttachmentTooLargeException '
        'before any upload is attempted', () async {
      final ctrl = ChatController('!room:example.org', BareChatBackend());
      // Just past the real default limit — one real Uint8List byte
      // beyond it is exactly what a caller would pass, unlike the pure
      // group above which probes the guard directly with a tiny custom
      // limit. maxAttachmentBytes + 1 comfortably fits as an actual
      // zero-filled buffer (~200 MB) without being wasteful.
      final oversized = Uint8List(maxAttachmentBytes + 1);
      await expectLater(
        ctrl.sendMedia(oversized, 'video/mp4', 'huge.mp4', 'm.video'),
        throwsA(isA<AttachmentTooLargeException>()),
      );
      ctrl.dispose();
    });
  });
}
