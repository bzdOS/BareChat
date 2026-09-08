// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// purpose: REQ-CHAT-054 — pure pixel operations behind the pre-send image
///   editor (crop + rotate), built entirely on `dart:ui`'s Canvas/Picture
///   API so no extra image-editing package dependency is needed. Kept
///   separate from the editor widget (image_editor.dart) so the actual
///   pixel math is unit-testable without pumping a widget tree.
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

/// Decode [bytes] (any format Flutter's codec supports — PNG/JPEG/WebP/...)
/// to a [ui.Image].
Future<ui.Image> decodeImage(Uint8List bytes) async {
  final codec = await ui.instantiateImageCodec(bytes);
  final frame = await codec.getNextFrame();
  return frame.image;
}

/// Encode [image] to PNG bytes (lossless — safe for repeated edit/re-encode
/// round trips before the final upload).
Future<Uint8List> encodeImagePng(ui.Image image) async {
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  if (data == null) {
    throw StateError('Failed to encode edited image to PNG');
  }
  return data.buffer.asUint8List();
}

/// Rotate [image] 90 degrees clockwise. The returned image has width/height
/// swapped relative to [image] (a landscape photo becomes portrait).
Future<ui.Image> rotateImage90(ui.Image image) async {
  final oldW = image.width.toDouble();
  final oldH = image.height.toDouble();
  final newW = oldH;
  final newH = oldW;
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder, ui.Rect.fromLTWH(0, 0, newW, newH));
  // Standard "rotate about center" recipe: move the new canvas's center to
  // the origin, rotate, then move back by half the OLD image's extent so
  // drawImage(..., Offset.zero, ...) paints the (now-rotated) image over
  // exactly the new canvas.
  canvas.translate(newW / 2, newH / 2);
  canvas.rotate(math.pi / 2);
  canvas.translate(-oldW / 2, -oldH / 2);
  canvas.drawImage(image, ui.Offset.zero, ui.Paint());
  final picture = recorder.endRecording();
  return picture.toImage(newW.round(), newH.round());
}

/// Crop [image] to [rect] (in the image's own pixel coordinates). [rect] is
/// clamped to the image's bounds first, so an out-of-range selection (e.g.
/// from a stale drag) degrades to the nearest valid crop instead of throwing.
Future<ui.Image> cropImage(ui.Image image, ui.Rect rect) async {
  final w = image.width.toDouble();
  final h = image.height.toDouble();
  final left = rect.left.clamp(0.0, w - 1);
  final top = rect.top.clamp(0.0, h - 1);
  final right = rect.right.clamp(left + 1, w);
  final bottom = rect.bottom.clamp(top + 1, h);
  final clamped = ui.Rect.fromLTRB(left, top, right, bottom);
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(
    recorder,
    ui.Rect.fromLTWH(0, 0, clamped.width, clamped.height),
  );
  canvas.drawImageRect(
    image,
    clamped,
    ui.Rect.fromLTWH(0, 0, clamped.width, clamped.height),
    ui.Paint(),
  );
  final picture = recorder.endRecording();
  return picture.toImage(clamped.width.round(), clamped.height.round());
}

/// Convenience: rotate raw image [bytes] 90 degrees clockwise, returning new
/// PNG bytes.
Future<Uint8List> rotateImageBytes90(Uint8List bytes) async {
  final img = await decodeImage(bytes);
  final rotated = await rotateImage90(img);
  return encodeImagePng(rotated);
}

/// Convenience: crop raw image [bytes] to [rect] (image pixel space),
/// returning new PNG bytes.
Future<Uint8List> cropImageBytes(Uint8List bytes, ui.Rect rect) async {
  final img = await decodeImage(bytes);
  final cropped = await cropImage(img, rect);
  return encodeImagePng(cropped);
}
