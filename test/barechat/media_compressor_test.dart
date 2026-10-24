// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
import 'dart:typed_data';

import 'package:barechat/barechat/features/media_compressor.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('MediaCompressor.isCompressible', () {
    test('true for jpeg/png/webp', () {
      expect(MediaCompressor.isCompressible('image/jpeg'), isTrue);
      expect(MediaCompressor.isCompressible('image/png'), isTrue);
      expect(MediaCompressor.isCompressible('image/webp'), isTrue);
    });

    test('false for animated gif and any video', () {
      expect(MediaCompressor.isCompressible('image/gif'), isFalse);
      expect(MediaCompressor.isCompressible('video/mp4'), isFalse);
      expect(
        MediaCompressor.isCompressible('application/octet-stream'),
        isFalse,
      );
    });
  });

  group('MediaCompressor.pickSmaller', () {
    test('keeps whichever buffer is smaller, regardless of argument order', () {
      final small = Uint8List(10);
      final big = Uint8List(100);
      expect(MediaCompressor.pickSmaller(big, small), same(small));
      expect(MediaCompressor.pickSmaller(small, big), same(small));
    });

    test(
      'a same-size recompression keeps the original (not treated as smaller)',
      () {
        final original = Uint8List(50);
        final recompressed = Uint8List(50);
        expect(
          MediaCompressor.pickSmaller(original, recompressed),
          same(original),
        );
      },
    );
  });

  group('MediaCompressor.compress', () {
    // covers: REQ-PLAT-032
    test('never throws and falls back to the original bytes when the '
        'platform compressor is unavailable', () async {
      // No flutter_image_compress platform implementation is registered in
      // the plain `flutter test` harness (no Android/iOS/macOS/web host),
      // so this exercises the "compression failed" fallback path — the
      // exact case REQ-PLAT-032's consent dialog must degrade gracefully
      // from on platforms without a compressor (e.g. desktop).
      final bytes = Uint8List.fromList(List.generate(64, (i) => i));
      final result = await MediaCompressor.compress(bytes, 'image/jpeg');
      expect(result, same(bytes));
    });

    test(
      'skips non-compressible mime types without attempting to compress',
      () async {
        final bytes = Uint8List.fromList([1, 2, 3]);
        expect(await MediaCompressor.compress(bytes, 'video/mp4'), same(bytes));
        expect(await MediaCompressor.compress(bytes, 'image/gif'), same(bytes));
      },
    );
  });
}
