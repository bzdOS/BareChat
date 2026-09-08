// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
/// purpose: Bakes a JPEG's EXIF orientation into its pixel grid before that
/// tag is ever stripped (see [ExifStripper]) — fixing FC #1501 ("photo
/// taken in portrait displays sideways").
///
/// The subtlety this file exists for: `dart:ui`'s Skia-backed image codec
/// (used by every `Image`/`BCMediaImage` in this app, on every platform
/// BareChat ships) *does* already respect the EXIF Orientation tag when
/// decoding a JPEG for display — verified empirically in
/// test/barechat/image_orientation_test.dart, a JPEG tagged orientation
/// 6/7/8 decodes pre-rotated (width/height swapped) with no extra code
/// needed. The bug is a *pipeline ordering* one, not a decoder one:
/// `ExifStripper.strip()` (chat_view.dart, FC #49 — strips GPS/location
/// metadata for privacy) removes the whole APP1/Exif segment, Orientation
/// tag included, *before* the bytes are uploaded. Every later decode of
/// that uploaded copy — the sender's own message bubble, every recipient,
/// the fullscreen viewer — only ever sees the tag-less bytes, so nothing
/// is left to auto-correct and the raw (often sideways) sensor pixel grid
/// is what displays everywhere.
///
/// The fix: decode once *before* stripping (letting Skia apply the
/// correction it already knows how to do) and re-encode the now-correctly-
/// oriented pixels to a tag-free format, so every later decode — which
/// never sees an Orientation tag at all afterward — already has correct
/// pixels to show.
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:barechat/barechat/features/exif_stripper.dart';

class ImageOrientation {
  ImageOrientation._();

  /// Re-encodes [bytes] with its EXIF orientation baked into the pixel
  /// grid. Returns [bytes] unchanged (the exact same instance — callers
  /// can check with `identical()`) when the orientation is already normal
  /// or unreadable, so the common case (most photos, screenshots,
  /// already-corrected images) never pays for a decode/re-encode.
  ///
  /// Output is PNG: there is no pure-Dart JPEG *encoder* available here
  /// (only Skia's decoder, via `dart:ui`), so callers that care about
  /// upload size should run the result through `MediaCompressor` afterward
  /// (PNG is one of its compressible formats). Fails soft to the original
  /// bytes on any decode/encode error.
  static Future<Uint8List> bake(Uint8List bytes) async {
    final orientation = ExifStripper.readOrientation(bytes);
    if (orientation <= 1) return bytes;

    ui.Image? image;
    try {
      final codec = await ui.instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      // Skia has already applied the Orientation tag while decoding this
      // frame (see this file's doc comment) — `image` is already the
      // correctly-oriented pixel grid, so there is nothing left to
      // transform; re-encoding it as-is to a tag-free format is the whole
      // fix.
      image = frame.image;
      final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
      if (byteData == null) return bytes;
      return byteData.buffer.asUint8List();
    } catch (_) {
      return bytes;
    } finally {
      image?.dispose();
    }
  }
}
