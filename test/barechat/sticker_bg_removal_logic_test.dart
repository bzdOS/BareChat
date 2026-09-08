// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-EMOJI-004: pixel-level correctness tests for the heuristic (non-ML)
// sticker background removal — verifies actual alpha changes on real
// pixel data, not just "it didn't throw". Mirrors the synthetic-image
// style established by image_editor_ops_test.dart.
import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:barechat/barechat/features/sticker_background_removal.dart';
import 'package:flutter_test/flutter_test.dart';

Future<ui.Image> _imageFromRgba(Uint8List pixels, int width, int height) async {
  final completer = Completer<ui.Image>();
  ui.decodeImageFromPixels(pixels, width, height, ui.PixelFormat.rgba8888, (image) => completer.complete(image));
  return completer.future;
}

Future<List<int>> _pixelAt(ui.Image image, int x, int y) async {
  final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
  final bytes = data!.buffer.asUint8List();
  final offset = (y * image.width + x) * 4;
  return bytes.sublist(offset, offset + 4);
}

/// Builds a 5x5 RGBA buffer: every pixel opaque white (255,255,255,255)
/// except a solid opaque-red 3x3 block in the center (rows/cols 1..3).
Uint8List _whiteBorderRedCenter() {
  final pixels = Uint8List(5 * 5 * 4);
  for (var y = 0; y < 5; y++) {
    for (var x = 0; x < 5; x++) {
      final o = (y * 5 + x) * 4;
      final isCenter = x >= 1 && x <= 3 && y >= 1 && y <= 3;
      if (isCenter) {
        pixels[o] = 255; pixels[o + 1] = 0; pixels[o + 2] = 0; pixels[o + 3] = 255;
      } else {
        pixels[o] = 255; pixels[o + 1] = 255; pixels[o + 2] = 255; pixels[o + 3] = 255;
      }
    }
  }
  return pixels;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // covers: REQ-EMOJI-004
  group('REQ-EMOJI-004: removeSolidBackground (solid/near-solid background)', () {
    test('flood-fills a white background transparent while leaving the red subject opaque', () async {
      final image = await _imageFromRgba(_whiteBorderRedCenter(), 5, 5);
      final result = await removeSolidBackground(image);

      // Every white border pixel should now be fully transparent.
      for (var y = 0; y < 5; y++) {
        for (var x = 0; x < 5; x++) {
          final isCenter = x >= 1 && x <= 3 && y >= 1 && y <= 3;
          final pixel = await _pixelAt(result, x, y);
          if (isCenter) {
            expect(pixel, [255, 0, 0, 255], reason: 'center red subject pixel ($x,$y) must stay opaque and unchanged');
          } else {
            expect(pixel[3], 0, reason: 'border white pixel ($x,$y) must become transparent');
          }
        }
      }
    });

    test('does not touch a subject color similar to the background beyond tolerance', () async {
      // A pale-pink center (still opaque) that is NOT within the default
      // tolerance of pure white should survive untouched, same as red did.
      final pixels = Uint8List(5 * 5 * 4);
      for (var y = 0; y < 5; y++) {
        for (var x = 0; x < 5; x++) {
          final o = (y * 5 + x) * 4;
          final isCenter = x >= 1 && x <= 3 && y >= 1 && y <= 3;
          if (isCenter) {
            pixels[o] = 200; pixels[o + 1] = 0; pixels[o + 2] = 0; pixels[o + 3] = 255;
          } else {
            pixels[o] = 255; pixels[o + 1] = 255; pixels[o + 2] = 255; pixels[o + 3] = 255;
          }
        }
      }
      final image = await _imageFromRgba(pixels, 5, 5);
      final result = await removeSolidBackground(image);
      final center = await _pixelAt(result, 2, 2);
      expect(center, [200, 0, 0, 255]);
      final corner = await _pixelAt(result, 0, 0);
      expect(corner[3], 0);
    });

    test('absorbs light anti-aliasing near the edge (near-white counts as background)', () async {
      final pixels = _whiteBorderRedCenter();
      // Make the pixel directly above the subject a light anti-aliased
      // blend rather than pure white.
      final o = (0 * 5 + 2) * 4;
      pixels[o] = 250; pixels[o + 1] = 245; pixels[o + 2] = 248; pixels[o + 3] = 255;
      final image = await _imageFromRgba(pixels, 5, 5);
      final result = await removeSolidBackground(image);
      final blended = await _pixelAt(result, 2, 0);
      expect(blended[3], 0, reason: 'near-white anti-aliased pixel should still count as background');
    });
  });

  // covers: REQ-EMOJI-004
  group('REQ-EMOJI-004: removeSolidBackground (safety gates — leaves image unchanged)', () {
    test('leaves a busy image alone when the four corners disagree with each other', () async {
      // Four very differently-colored corners: no single background to key on.
      final pixels = Uint8List(4 * 4 * 4);
      final cornerColors = {
        (0, 0): [255, 0, 0, 255], // red
        (3, 0): [0, 255, 0, 255], // green
        (0, 3): [0, 0, 255, 255], // blue
        (3, 3): [255, 255, 0, 255], // yellow
      };
      for (var y = 0; y < 4; y++) {
        for (var x = 0; x < 4; x++) {
          final o = (y * 4 + x) * 4;
          final c = cornerColors[(x, y)] ?? [128, 128, 128, 255];
          pixels[o] = c[0]; pixels[o + 1] = c[1]; pixels[o + 2] = c[2]; pixels[o + 3] = c[3];
        }
      }
      final image = await _imageFromRgba(pixels, 4, 4);
      final result = await removeSolidBackground(image);
      // Every pixel must be byte-for-byte identical to the input — the
      // safety gate should refuse to process this image at all.
      for (var y = 0; y < 4; y++) {
        for (var x = 0; x < 4; x++) {
          final before = pixels.sublist((y * 4 + x) * 4, (y * 4 + x) * 4 + 4);
          final after = await _pixelAt(result, x, y);
          expect(after, before, reason: 'pixel ($x,$y) must be untouched when corners disagree');
        }
      }
    });

    test('leaves an already-fully-transparent-cornered image alone (no-op on a correct sticker)', () async {
      final pixels = Uint8List(4 * 4 * 4);
      for (var y = 0; y < 4; y++) {
        for (var x = 0; x < 4; x++) {
          final o = (y * 4 + x) * 4;
          final isCorner = (x == 0 || x == 3) && (y == 0 || y == 3);
          if (isCorner) {
            pixels[o] = 0; pixels[o + 1] = 0; pixels[o + 2] = 0; pixels[o + 3] = 0;
          } else {
            pixels[o] = 10; pixels[o + 1] = 20; pixels[o + 2] = 200; pixels[o + 3] = 255;
          }
        }
      }
      final image = await _imageFromRgba(pixels, 4, 4);
      final result = await removeSolidBackground(image);
      for (var y = 0; y < 4; y++) {
        for (var x = 0; x < 4; x++) {
          final before = pixels.sublist((y * 4 + x) * 4, (y * 4 + x) * 4 + 4);
          final after = await _pixelAt(result, x, y);
          expect(after, before);
        }
      }
    });

    test('ignores tiny (<2px) images instead of throwing', () async {
      final image = await _imageFromRgba(Uint8List.fromList([1, 2, 3, 255]), 1, 1);
      final result = await removeSolidBackground(image);
      expect(result.width, 1);
      expect(result.height, 1);
    });
  });

  // covers: REQ-EMOJI-004
  group('REQ-EMOJI-004: removeSolidBackground (mixed pre-existing transparency)', () {
    test('extends transparency from an already-transparent corner into a connected same-colored region', () async {
      // 5x5: top-left corner already transparent (0,0,0,0); the rest of a
      // wide white border is opaque white; red 3x3 subject in the center,
      // same layout as the main happy-path test otherwise.
      final pixels = _whiteBorderRedCenter();
      final o = (0 * 5 + 0) * 4;
      pixels[o] = 0; pixels[o + 1] = 0; pixels[o + 2] = 0; pixels[o + 3] = 0;
      final image = await _imageFromRgba(pixels, 5, 5);
      final result = await removeSolidBackground(image);
      // The whole border (including the far corners that started opaque
      // white) should still end up transparent, and the subject untouched.
      for (var y = 0; y < 5; y++) {
        for (var x = 0; x < 5; x++) {
          final isCenter = x >= 1 && x <= 3 && y >= 1 && y <= 3;
          final pixel = await _pixelAt(result, x, y);
          if (isCenter) {
            expect(pixel, [255, 0, 0, 255]);
          } else {
            expect(pixel[3], 0, reason: 'pixel ($x,$y)');
          }
        }
      }
    });
  });

  // covers: REQ-EMOJI-004
  group('REQ-EMOJI-004: removeSolidBackgroundBytes (PNG round trip)', () {
    test('produces valid, re-decodable PNG bytes with the background made transparent', () async {
      final image = await _imageFromRgba(_whiteBorderRedCenter(), 5, 5);
      final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
      final pngBytes = byteData!.buffer.asUint8List();

      final resultBytes = await removeSolidBackgroundBytes(pngBytes);
      final codec = await ui.instantiateImageCodec(resultBytes);
      final decoded = (await codec.getNextFrame()).image;

      expect(decoded.width, 5);
      expect(decoded.height, 5);
      final corner = await _pixelAt(decoded, 0, 0);
      expect(corner[3], 0);
      final center = await _pixelAt(decoded, 2, 2);
      expect(center, [255, 0, 0, 255]);
    });
  });
}
