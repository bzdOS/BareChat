// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:barechat/barechat/features/exif_stripper.dart';
import 'package:barechat/barechat/features/image_orientation.dart';
import 'package:flutter_test/flutter_test.dart';

// A real, decodable 4x2 JPEG (solid color) with a big-endian Exif/TIFF APP1
// segment declaring orientation 6 ("rotate 90° CW for display") — built by
// hand-splicing a minimal TIFF IFD0 into a Pillow-generated JPEG (see
// scripts/ used to generate this comment's sibling script during
// development; kept inline so this test has no file-system dependency).
const String _orientation6Jpeg =
    '/9j/4QAiRXhpZgAATU0AKgAAAAgAAQESAAMAAAABAAYAAAAAAAD/4AAQSkZJRgABAQAAAQABAAD/'
    '2wBDAAgGBgcGBQgHBwcJCQgKDBQNDAsLDBkSEw8UHRofHh0aHBwgJC4nICIsIxwcKDcpLDAxNDQ0'
    'Hyc5PTgyPC4zNDL/2wBDAQkJCQwLDBgNDRgyIRwhMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIy'
    'MjIyMjIyMjIyMjIyMjIyMjIyMjIyMjL/wAARCAACAAQDASIAAhEBAxEB/8QAHwAAAQUBAQEBAQEA'
    'AAAAAAAAAAECAwQFBgcICQoL/8QAtRAAAgEDAwIEAwUFBAQAAAF9AQIDAAQRBRIhMUEGE1FhByJx'
    'FDKBkaEII0KxwRVS0fAkM2JyggkKFhcYGRolJicoKSo0NTY3ODk6Q0RFRkdISUpTVFVWV1hZWmNk'
    'ZWZnaGlqc3R1dnd4eXqDhIWGh4iJipKTlJWWl5iZmqKjpKWmp6ipqrKztLW2t7i5usLDxMXGx8jJ'
    'ytLT1NXW19jZ2uHi4+Tl5ufo6erx8vP09fb3+Pn6/8QAHwEAAwEBAQEBAQEBAQAAAAAAAAECAwQF'
    'BgcICQoL/8QAtREAAgECBAQDBAcFBAQAAQJ3AAECAxEEBSExBhJBUQdhcRMiMoEIFEKRobHBCSMz'
    'UvAVYnLRChYkNOEl8RcYGRomJygpKjU2Nzg5OkNERUZHSElKU1RVVldYWVpjZGVmZ2hpanN0dXZ3'
    'eHl6goOEhYaHiImKkpOUlZaXmJmaoqOkpaanqKmqsrO0tba3uLm6wsPExcbHyMnK0tPU1dbX2Nna'
    '4uPk5ebn6Onq8vP09fb3+Pn6/9oADAMBAAIRAxEAPwDnqKKK8k/Qz//Z';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // covers: REQ-MEDIA-043
  group('ImageOrientation.bake (REQ-MEDIA-043)', () {
    test('bakes a real orientation-6 JPEG into a tag-free image with the '
        'same (already-corrected) dimensions', () async {
      final source = base64Decode(_orientation6Jpeg);
      // Sanity check the fixture actually carries what this test thinks it
      // does, so a future change to the constant fails loudly here instead
      // of silently testing nothing.
      expect(ExifStripper.readOrientation(source), 6);

      // This is the crux of the bug this file fixes: `dart:ui`'s decoder
      // *already* applies the Orientation tag while decoding — the raw
      // 4x2 sensor grid comes out already rotated to 2x4 here, with no
      // extra code. The bug is that this correction is only available
      // while the tag still exists; once ExifStripper.strip() removes it
      // (for GPS/location privacy, before upload), no later decode of the
      // uploaded copy has anything left to correct with.
      final sourceCodec = await ui.instantiateImageCodec(source);
      final sourceFrame = await sourceCodec.getNextFrame();
      expect(sourceFrame.image.width, 2);
      expect(sourceFrame.image.height, 4);
      sourceFrame.image.dispose();

      final baked = await ImageOrientation.bake(source);
      expect(identical(baked, source), isFalse);
      // The baked output must carry no Orientation tag of its own — it's
      // PNG, which readOrientation (JPEG-only) reports as 1 either way,
      // but the real guarantee is that ExifStripper.strip() afterward has
      // nothing left to remove that would undo this.
      expect(ExifStripper.readOrientation(baked), 1);

      final codec = await ui.instantiateImageCodec(baked);
      final frame = await codec.getNextFrame();
      // Same 2x4 dimensions as the (already Skia-corrected) source — baking
      // must preserve, not re-apply, the rotation.
      expect(frame.image.width, 2);
      expect(frame.image.height, 4);
      frame.image.dispose();
    });
    test('returns the same bytes untouched for non-JPEG data', () async {
      final bytes = Uint8List.fromList([0x89, 0x50, 0x4E, 0x47]);
      final result = await ImageOrientation.bake(bytes);
      // identical() — not just equal — matters here: it's how callers (e.g.
      // chat_view.dart's _sendStaged) detect "nothing to correct" and
      // skip switching the mimetype/filename to PNG.
      expect(identical(result, bytes), isTrue);
    });

    test(
      'returns the same bytes untouched for a JPEG with no Exif segment',
      () async {
        final bytes = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xD9]);
        final result = await ImageOrientation.bake(bytes);
        expect(identical(result, bytes), isTrue);
      },
    );

    test(
      'never throws on a JPEG whose Exif orientation is already normal (1)',
      () async {
        // Even a byte sequence that merely *looks* like a well-formed
        // "orientation 1" JPEG (but isn't a real decodable image) must not
        // attempt a decode — bake() should short-circuit on
        // ExifStripper.readOrientation() returning 1 before ever touching
        // dart:ui.
        final bytes = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xD9]);
        expect(await ImageOrientation.bake(bytes), same(bytes));
      },
    );
  });
}
