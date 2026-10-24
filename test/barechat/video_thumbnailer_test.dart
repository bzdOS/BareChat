// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:io';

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
    test(
      'fails soft to null when no native thumbnail extractor is available',
      () async {
        // On the flutter_test host (no Android/iOS plugin registered), the
        // underlying MethodChannel call throws MissingPluginException — this
        // must be swallowed so a video upload never fails just because a
        // thumbnail couldn't be produced.
        final result = await extractVideoThumbnail('does/not/exist.mp4');
        expect(result, isNull);
      },
    );
  });

  group('probeVideoMetadata', () {
    test(
      'fails soft to null when no video_player backend is available',
      () async {
        final result = await probeVideoMetadata('does/not/exist.mp4');
        expect(result, isNull);
      },
    );
  });

  // REQ-MEDIA-040 (desktop poster frames): the flutter_test host has no
  // Android/iOS plugin registered, so the tests above only prove the
  // *original* MissingPluginException path fails soft. These prove the new
  // system-ffmpeg fallback (lib/barechat/features/video_thumbnailer.dart's
  // `_extractViaSystemFfmpeg`) against files ffmpeg itself produces or
  // rejects — a real decodable JPEG in, a real corrupt/empty file out — not
  // mocks of either.
  group('extractVideoThumbnail via system ffmpeg (REQ-MEDIA-040)', () {
    late Directory tempDir;
    late String realVideoPath;
    late String corruptVideoPath;
    late String zeroByteVideoPath;
    var ffmpegAvailable = false;

    setUpAll(() async {
      try {
        final probe = await Process.run('ffmpeg', ['-version']);
        ffmpegAvailable = probe.exitCode == 0;
      } catch (_) {
        ffmpegAvailable = false;
      }

      tempDir = await Directory.systemTemp.createTemp(
        'video_thumbnailer_test_',
      );
      realVideoPath = '${tempDir.path}/real_test.mp4';
      corruptVideoPath = '${tempDir.path}/corrupt_test.mp4';
      zeroByteVideoPath = '${tempDir.path}/zero_test.mp4';

      if (ffmpegAvailable) {
        // A genuine, decodable 320x240 test-pattern video — ffmpeg can only
        // produce this by actually encoding real frames, so a passing
        // extraction below is proof against a real source, not a mock.
        final gen = await Process.run('ffmpeg', [
          '-v',
          'error',
          '-y',
          '-f',
          'lavfi',
          '-i',
          'testsrc=duration=2:size=320x240:rate=10',
          '-pix_fmt',
          'yuv420p',
          realVideoPath,
        ]);
        expect(
          gen.exitCode,
          0,
          reason: 'fixture generation itself must succeed: ${gen.stderr}',
        );
      }

      // Same .mp4 extension, but random bytes — a real corrupt file, not
      // just a missing one (the existing "does/not/exist.mp4" test above
      // never reaches ffmpeg's decoder at all).
      await File(
        corruptVideoPath,
      ).writeAsBytes(List<int>.generate(2000, (i) => i % 256));
      await File(zeroByteVideoPath).create();
    });

    tearDownAll(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test(
      'extracts a real, decodable poster frame matching the source video',
      () async {
        if (!ffmpegAvailable) {
          markTestSkipped('system ffmpeg not on PATH in this environment');
          return;
        }
        final result = await extractVideoThumbnail(realVideoPath);
        expect(result, isNotNull);
        expect(result!.mimeType, 'image/jpeg');
        expect(result.bytes, isNotEmpty);
        // JPEG SOI marker — falsifies "some placeholder blob" as opposed to
        // an actually-decodable image (also independently confirmed via
        // ui.instantiateImageCodec inside extractVideoThumbnail itself,
        // since a non-JPEG would already have made `result` null here).
        expect(result.bytes[0], 0xFF);
        expect(result.bytes[1], 0xD8);
        // Plausible dimensions matching the synthesized 320x240 source
        // (default maxWidth=480 doesn't upscale it).
        expect(result.width, 320);
        expect(result.height, 240);
      },
    );

    test(
      'downscales to the requested maxWidth, proving real re-encoding (not a passthrough)',
      () async {
        if (!ffmpegAvailable) {
          markTestSkipped('system ffmpeg not on PATH in this environment');
          return;
        }
        final result = await extractVideoThumbnail(
          realVideoPath,
          maxWidth: 160,
        );
        expect(result, isNotNull);
        expect(result!.width, 160);
        expect(result.height, 120);
      },
    );

    test(
      'fails gracefully (returns null) for a corrupt non-video file',
      () async {
        // No ffmpegAvailable guard: this must return null either way — via
        // ffmpeg's own nonzero exit when present, or via the caught
        // ProcessException when absent. Same observable contract either way.
        final result = await extractVideoThumbnail(corruptVideoPath);
        expect(result, isNull);
      },
    );

    test('fails gracefully (returns null) for a zero-byte file', () async {
      final result = await extractVideoThumbnail(zeroByteVideoPath);
      expect(result, isNull);
    });
  });
}
