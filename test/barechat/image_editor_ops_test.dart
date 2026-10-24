// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-CHAT-054: pixel-level correctness tests for the pre-send image
// editor's rotate/crop operations — verifies actual pixel movement, not
// just "it didn't throw".
import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:barechat/barechat/features/image_editor_ops.dart';
import 'package:flutter_test/flutter_test.dart';

/// Builds a 2x1 test image: left pixel opaque red, right pixel opaque blue.
Future<ui.Image> _redBlueImage() async {
  final pixels = Uint8List.fromList([
    255, 0, 0, 255, // left: red
    0, 0, 255, 255, // right: blue
  ]);
  final completer = Completer<ui.Image>();
  ui.decodeImageFromPixels(
    pixels,
    2,
    1,
    ui.PixelFormat.rgba8888,
    (image) => completer.complete(image),
  );
  return completer.future;
}

Future<List<int>> _pixelAt(ui.Image image, int x, int y) async {
  final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
  final bytes = data!.buffer.asUint8List();
  final offset = (y * image.width + x) * 4;
  return bytes.sublist(offset, offset + 4);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // covers: REQ-CHAT-054
  group('REQ-CHAT-054: rotateImage90', () {
    test('swaps width/height and rotates pixels 90° clockwise', () async {
      final img = await _redBlueImage(); // 2x1: [red, blue]
      final rotated = await rotateImage90(img);
      // A 2-wide, 1-tall image rotated 90° clockwise becomes 1-wide, 2-tall.
      expect(rotated.width, 1);
      expect(rotated.height, 2);
      // Clockwise rotation: the left (red) column becomes the top row; the
      // right (blue) column becomes the bottom row.
      final top = await _pixelAt(rotated, 0, 0);
      final bottom = await _pixelAt(rotated, 0, 1);
      expect(top, [
        255,
        0,
        0,
        255,
      ], reason: 'top pixel should be the original left (red) pixel');
      expect(bottom, [
        0,
        0,
        255,
        255,
      ], reason: 'bottom pixel should be the original right (blue) pixel');
    });

    test('four 90° rotations return to the original orientation', () async {
      var img = await _redBlueImage();
      for (var i = 0; i < 4; i++) {
        img = await rotateImage90(img);
      }
      expect(img.width, 2);
      expect(img.height, 1);
      expect(await _pixelAt(img, 0, 0), [255, 0, 0, 255]);
      expect(await _pixelAt(img, 1, 0), [0, 0, 255, 255]);
    });
  });

  // covers: REQ-CHAT-054
  group('REQ-CHAT-054: cropImage', () {
    test('crops to exactly the requested region', () async {
      final img = await _redBlueImage();
      final cropped = await cropImage(img, const ui.Rect.fromLTWH(1, 0, 1, 1));
      expect(cropped.width, 1);
      expect(cropped.height, 1);
      expect(
        await _pixelAt(cropped, 0, 0),
        [0, 0, 255, 255],
        reason: 'should keep only the blue (right) pixel',
      );
    });

    test(
      'clamps an out-of-bounds rect to the image bounds instead of throwing',
      () async {
        final img = await _redBlueImage();
        final cropped = await cropImage(
          img,
          const ui.Rect.fromLTWH(-5, -5, 100, 100),
        );
        expect(cropped.width, 2);
        expect(cropped.height, 1);
      },
    );
  });

  // covers: REQ-CHAT-054
  group('REQ-CHAT-054: bytes round trip', () {
    test('rotateImageBytes90 produces valid, re-decodable PNG bytes', () async {
      final img = await _redBlueImage();
      final pngBytes = await encodeImagePng(img);
      final rotatedBytes = await rotateImageBytes90(pngBytes);
      final decoded = await decodeImage(rotatedBytes);
      expect(decoded.width, 1);
      expect(decoded.height, 2);
    });

    test('cropImageBytes produces valid, re-decodable PNG bytes', () async {
      final img = await _redBlueImage();
      final pngBytes = await encodeImagePng(img);
      final croppedBytes = await cropImageBytes(
        pngBytes,
        const ui.Rect.fromLTWH(0, 0, 1, 1),
      );
      final decoded = await decodeImage(croppedBytes);
      expect(decoded.width, 1);
      expect(decoded.height, 1);
    });
  });
}
