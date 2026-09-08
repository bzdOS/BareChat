// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:barechat/barechat/features/video_thumbnailer.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('videoAspectRatioOf', () {
    test('computes width / height for valid dimensions', () {
      expect(videoAspectRatioOf(1920, 1080), closeTo(16 / 9, 0.0001));
      expect(videoAspectRatioOf(1080, 1920), closeTo(9 / 16, 0.0001));
      expect(videoAspectRatioOf(640, 640), 1.0);
    });

    test('falls back to 16:9 when dimensions are missing or invalid', () {
      expect(videoAspectRatioOf(null, null), 16 / 9);
      expect(videoAspectRatioOf(100, null), 16 / 9);
      expect(videoAspectRatioOf(null, 100), 16 / 9);
      expect(videoAspectRatioOf(0, 100), 16 / 9);
      expect(videoAspectRatioOf(100, 0), 16 / 9);
      expect(videoAspectRatioOf(-10, 100), 16 / 9);
    });
  });

  group('formatVideoDuration', () {
    test('formats seconds as M:SS', () {
      expect(formatVideoDuration(0), '0:00');
      expect(formatVideoDuration(5), '0:05');
      expect(formatVideoDuration(59), '0:59');
      expect(formatVideoDuration(60), '1:00');
      expect(formatVideoDuration(125), '2:05');
    });

    test('clamps negative durations to zero', () {
      expect(formatVideoDuration(-5), '0:00');
    });
  });

  group('extractVideoThumbnail', () {
    test('fails soft to null when no native thumbnail extractor is available', () async {
      // On the flutter_test host (no Android/iOS plugin registered), the
      // underlying MethodChannel call throws MissingPluginException — this
      // must be swallowed so a video upload never fails just because a
      // thumbnail couldn't be produced.
      final result = await extractVideoThumbnail('does/not/exist.mp4');
      expect(result, isNull);
    });
  });

  group('probeVideoMetadata', () {
    test('fails soft to null when no video_player backend is available', () async {
      final result = await probeVideoMetadata('does/not/exist.mp4');
      expect(result, isNull);
    });
  });
}
