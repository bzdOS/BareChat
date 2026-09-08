// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-CHAT-040: closes the "HEIC photo sent from an iOS device can't be
// *viewed* by an Android/Linux recipient" gap at the *source* — transcoding
// to plain JPEG before upload — instead of trying to teach every recipient
// platform a new HEIC decoder.
//
// Why recipient-side decoding stays out of scope: Flutter's own `Image`
// widget has no reliable HEIC decoder of its own to lean on. Android's
// OS-level HEIF codec, when Flutter does reach it, is inconsistent across
// OS versions — confirmed via flutter/flutter#176407 (filed 2026): the same
// HEIC file displays with the wrong orientation on Android 15 and fails
// outright ("Could not decompress image") on Android 16 — and Linux has no
// HEIC decoder available to Flutter at all. Making recipient-side decoding
// reliable would mean adding a new native codec dependency on every
// platform this app ships (Android/iOS/macOS/Linux/Windows/web) — still the
// kind of broad, non-trivial dependency the previous pass correctly ruled
// out, and re-confirmed this pass: the one actively-maintained package with
// genuine Linux HEIC support (`heic_native` on pub.dev, checked 2026-08) is
// a single-maintainer plugin with 1 pub.dev like and ~1k downloads/30
// days — too new and unproven to take on as a rendering-path dependency for
// every user, on every platform, just to cover the recipient side.
//
// The safe alternative: transcode at *send* time, on whichever platform the
// sender is using, so every recipient — regardless of platform — receives
// an ordinary JPEG and this gap never arises for them. This needs no new
// dependency at all. `flutter_image_compress` (already a dependency —
// MediaCompressor, features/media_compressor.dart, uses it for
// REQ-PLAT-032's Android-compression-consent flow) already ships a genuine
// HEIC *decoder* on the platforms that matter most for this app's real HEIC
// traffic:
//   - iOS/macOS: decodes via `UIImage`/ImageIO
//     (flutter_image_compress_common's CompressHandler.m:
//     `[[UIImage alloc] initWithData:data]`, with no format-specific
//     branching — it decodes whatever ImageIO/CoreGraphics understands,
//     HEIC included). This is the primary real-world source of HEIC
//     photos, since it's the iOS Camera app's default format.
//   - Android API 28+ (Android 9 "Pie"): decodes via
//     `android.graphics.BitmapFactory.decodeByteArray`, which has had a
//     native platform HEIF codec since API 28
//     (flutter_image_compress_common's CommonHandler.kt calls this same
//     decoder regardless of the source format — it's how MediaCompressor's
//     own jpeg/png/webp re-encoding already works).
// Both paths also apply the image's own EXIF rotation before re-encoding
// (`autoCorrectionAngle`, true by default) and default to stripping EXIF
// entirely (`keepExif: false`), so the JPEG this produces is already
// upright with no leftover GPS/metadata — the same properties this
// codebase's own bake/strip pipeline (features/image_orientation.dart's
// `ImageOrientation.bake` / features/exif_stripper.dart's `ExifStripper.strip`)
// separately enforces for ordinary JPEGs, just done for free by the
// plugin's decode step here instead of needing a second pass (though both
// still run afterward on the resulting plain JPEG — harmlessly, since
// there's no EXIF left to bake/strip; see chat_view.dart's call sites).
//
// This is necessarily best-effort, matching MediaCompressor's own
// never-throws contract: a platform with no `flutter_image_compress` native
// implementation at all (Linux, Windows, web — none of them are in its
// pubspec.yaml's `platforms:` list) throws on any call, caught here and
// falling back to the original HEIC bytes, completely unchanged. A HEIC
// file picked *on* one of those platforms (e.g. a Linux user forwarding a
// `.heic` file they obtained some other way, rather than one straight off
// an iPhone camera) is the one real gap this pass doesn't close — see
// requirements/audit/chat_timeline.xml's REQ-CHAT-040 entry for the
// up-to-date, honest scope of what remains.
import 'dart:typed_data';

import 'package:flutter_image_compress/flutter_image_compress.dart';

class HeicTranscoder {
  HeicTranscoder._();

  static bool isHeic(String mimeType) =>
      mimeType == 'image/heic' || mimeType == 'image/heif';

  /// Best-effort HEIC/HEIF -> JPEG transcode. Returns [bytes] unchanged
  /// (the exact same instance — callers can check with `identical()`) for
  /// non-HEIC input, and on any failure to transcode (no native decoder on
  /// this platform, a corrupt/unsupported file, etc.) — this must never
  /// throw, since it sits directly in the send path.
  static Future<Uint8List> transcode(Uint8List bytes, String mimeType) async {
    if (!isHeic(mimeType)) return bytes;
    try {
      return await FlutterImageCompress.compressWithList(
        bytes,
        format: CompressFormat.jpeg,
        quality: 92,
        // A pure format conversion for viewability, not a size/quality
        // tradeoff (that's MediaCompressor's separate, opt-in job) —
        // minWidth/minHeight this large guarantee the plugin's own
        // `calcScale` (scale = max(1, min(srcW/minWidth, srcH/minHeight)))
        // never downscales any realistic photo: scale can only exceed 1,
        // and thus shrink the image, once minWidth/minHeight are smaller
        // than the source's actual dimensions.
        minWidth: 1 << 16,
        minHeight: 1 << 16,
      );
    } catch (_) {
      return bytes;
    }
  }

  /// [name] with its extension replaced by `.jpg` — used after a successful
  /// transcode so a "photo.heic" attachment is filed/displayed as
  /// "photo.jpg", matching its new actual content instead of lying about
  /// what format it's really in.
  static String jpegFilename(String name) {
    final dot = name.lastIndexOf('.');
    final stem = dot > 0 ? name.substring(0, dot) : name;
    return '$stem.jpg';
  }
}
