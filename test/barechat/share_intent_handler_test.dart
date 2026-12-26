// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:barechat/barechat/features/share_intent_handler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:receive_sharing_intent/receive_sharing_intent.dart';

void main() {
  // covers: REQ-MEDIA-020
  // covers: REQ-MEDIA-041
  // covers: REQ-MEDIA-020
  // covers: REQ-MEDIA-041
  group('ShareIntentHandler (REQ-MEDIA-020/041)', () {
    test('consumeInitialShare returns the mocked initial media', () async {
      final files = [
        SharedMediaFile(
          path: '/tmp/photo.jpg',
          type: SharedMediaType.image,
          mimeType: 'image/jpeg',
        ),
      ];
      ReceiveSharingIntent.setMockValues(
        initialMedia: files,
        mediaStream: const Stream.empty(),
      );

      final result = await ShareIntentHandler.consumeInitialShare();
      expect(result.length, 1);
      expect(result.first.path, '/tmp/photo.jpg');
      expect(result.first.type, SharedMediaType.image);
    });

    test('consumeInitialShare with no initial share returns empty', () async {
      ReceiveSharingIntent.setMockValues(
        initialMedia: [],
        mediaStream: const Stream.empty(),
      );
      final result = await ShareIntentHandler.consumeInitialShare();
      expect(result, isEmpty);
    });

    test('a link into the app is never a share', () async {
      SharedMediaFile text(String path) =>
          SharedMediaFile(path: path, type: SharedMediaType.text);
      final links = [
        text('im.barechat://login-callback?loginToken=k'),
        text(' IM.BareChat://chat/!r:s\n'),
        text('matrix:roomid/r:s'),
      ];
      final kept = [
        text('https://a.example/p'),
        text('matrix: the film'),
        text('see im.barechat://chat/!r:s'),
      ];
      for (final shared in [links, kept]) {
        final expected = shared == kept
            ? [for (final f in kept) f.path]
            : <String>[];
        ReceiveSharingIntent.setMockValues(
          initialMedia: List.of(shared),
          mediaStream: Stream.value(List.of(shared)),
        );
        final first = await ShareIntentHandler.consumeInitialShare();
        expect([for (final f in first) f.path], expected);
        final live = await ShareIntentHandler.onShare.first;
        expect([for (final f in live) f.path], expected);
      }
    });

    test('onShare forwards the mocked media stream', () async {
      final controller = Stream<List<SharedMediaFile>>.fromIterable([
        [SharedMediaFile(path: 'hello world', type: SharedMediaType.text)],
      ]);
      ReceiveSharingIntent.setMockValues(
        initialMedia: [],
        mediaStream: controller,
      );

      final event = await ShareIntentHandler.onShare.first;
      expect(event.length, 1);
      expect(event.first.type, SharedMediaType.text);
      expect(event.first.path, 'hello world');
    });
  });
}
