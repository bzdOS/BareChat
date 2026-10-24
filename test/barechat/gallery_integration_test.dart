// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:barechat/barechat/features/gallery_integration.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // covers: REQ-MEDIA-039
  group(
    'GalleryIntegration.isImageExtension/isVideoExtension (REQ-MEDIA-039)',
    () {
      test('recognizes common image extensions, case-insensitively', () {
        expect(GalleryIntegration.isImageExtension('photo.jpg'), isTrue);
        expect(GalleryIntegration.isImageExtension('photo.JPEG'), isTrue);
        expect(GalleryIntegration.isImageExtension('photo.png'), isTrue);
        expect(GalleryIntegration.isImageExtension('photo.webp'), isTrue);
        expect(GalleryIntegration.isImageExtension('photo.heic'), isTrue);
      });

      test('recognizes common video extensions, case-insensitively', () {
        expect(GalleryIntegration.isVideoExtension('clip.mp4'), isTrue);
        expect(GalleryIntegration.isVideoExtension('clip.MOV'), isTrue);
        expect(GalleryIntegration.isVideoExtension('clip.webm'), isTrue);
      });

      test('a document is neither an image nor a video', () {
        expect(GalleryIntegration.isImageExtension('report.pdf'), isFalse);
        expect(GalleryIntegration.isVideoExtension('report.pdf'), isFalse);
      });

      test(
        'classification is based on the full path, not just a bare name',
        () {
          expect(
            GalleryIntegration.isImageExtension(
              '/downloads/nested/dir/photo.png',
            ),
            isTrue,
          );
        },
      );
    },
  );

  group(
    'GalleryIntegration.registerImage/registerVideo fail-soft contract',
    () {
      test('never throws even when the platform has no gallery plugin '
          'registered (this test host)', () async {
        // On this flutter_test host (a plain Linux VM with no gal plugin
        // registered), GalleryIntegration.isSupported is false, so these
        // must both be pure no-ops rather than reaching for the plugin at
        // all — verifying they complete without throwing either way.
        await expectLater(
          GalleryIntegration.registerImage('/tmp/does-not-matter.jpg'),
          completes,
        );
        await expectLater(
          GalleryIntegration.registerVideo('/tmp/does-not-matter.mp4'),
          completes,
        );
      });
    },
  );
}
