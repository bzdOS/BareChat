// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Best-effort image compression for the Android multi-image send flow.
// REQ-PLAT-032 / issue #1531: "[Android] Selecting multiple images to send
// does not ask for permission to compress them." The consent dialog in
// chat_view.dart needs a real compression step to say yes to — this wraps
// flutter_image_compress so the resulting file is smaller than the original,
// never larger, and never throws (any codec/platform failure just falls back
// to sending the original bytes untouched).
import 'dart:typed_data';

import 'package:flutter_image_compress/flutter_image_compress.dart';

class MediaCompressor {
  /// Only formats flutter_image_compress can genuinely re-encode with a
  /// quality/size tradeoff. Animated GIF is deliberately excluded: the
  /// plugin would flatten it to a single static JPEG frame, which is not
  /// what "compress this image" should silently do.
  static bool isCompressible(String mimeType) =>
      mimeType == 'image/jpeg' ||
      mimeType == 'image/png' ||
      mimeType == 'image/webp';

  /// Whichever of [original]/[recompressed] is smaller. A handful of small
  /// or already-optimized images come back larger after re-encoding, so the
  /// "compress" choice must never make an upload bigger than the source.
  static Uint8List pickSmaller(Uint8List original, Uint8List recompressed) =>
      recompressed.length < original.length ? recompressed : original;

  /// Re-encodes [bytes] at [quality] (0-100) and keeps whichever of the
  /// original/re-encoded bytes is smaller. Never throws: any platform or
  /// codec failure (including running where the plugin has no native
  /// implementation, e.g. Linux/Windows) falls back to the original bytes.
  static Future<Uint8List> compress(
    Uint8List bytes,
    String mimeType, {
    int quality = 70,
  }) async {
    if (!isCompressible(mimeType)) return bytes;
    try {
      final recompressed = await FlutterImageCompress.compressWithList(
        bytes,
        quality: quality,
      );
      return pickSmaller(bytes, recompressed);
    } catch (_) {
      return bytes;
    }
  }
}
