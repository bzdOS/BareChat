// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
/// purpose: Registers a saved photo/video with the device's own native
/// gallery/photo library (REQ-MEDIA-039, issue #174) — without this, media
/// BareChat saves via features/image_download.dart lands in a plain
/// Downloads/Documents folder that the system Photos/Gallery app never
/// scans, so it never shows up "alongside other device media" the way the
/// requirement asks.
///
/// Wraps the `gal` package, which also covers macOS (PHPhotoLibrary) and
/// Windows — deliberately restricted to Android/iOS here though: those
/// need their own extra platform config (macOS: photo-library sandbox
/// entitlement; both: `NSPhotoLibraryAddUsageDescription`, added to
/// ios/Runner/Info.plist for this feature) that couldn't be verified end
/// to end in this environment (no macOS/Xcode to build+run against), and
/// "the system gallery" is primarily a mobile-platform concept anyway —
/// desktop users already browse saved files with their file manager.
/// Linux and web have no equivalent native gallery/photo-library concept
/// for `gal` to register with regardless.
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:gal/gal.dart';

class GalleryIntegration {
  GalleryIntegration._();

  static bool get isSupported =>
      !kIsWeb && (Platform.isAndroid || Platform.isIOS);

  static const _album = 'BareChat';

  /// Registers the already-saved image at [path] with the system gallery.
  /// Best-effort: permission prompts, an unsupported platform, or any
  /// gallery-side failure are all swallowed — the file has already been
  /// saved to disk successfully by the time this runs, so a gallery-
  /// registration failure must never surface as a save failure.
  static Future<void> registerImage(String path) async {
    if (!isSupported) return;
    try {
      if (!await _ensureAccess()) return;
      await Gal.putImage(path, album: _album);
    } catch (e) {
      debugPrint('GalleryIntegration.registerImage failed: $e');
    }
  }

  /// Registers the already-saved video at [path] with the system gallery.
  static Future<void> registerVideo(String path) async {
    if (!isSupported) return;
    try {
      if (!await _ensureAccess()) return;
      await Gal.putVideo(path, album: _album);
    } catch (e) {
      debugPrint('GalleryIntegration.registerVideo failed: $e');
    }
  }

  static Future<bool> _ensureAccess() async {
    if (await Gal.hasAccess()) return true;
    return Gal.requestAccess();
  }

  /// Whether [pathOrName]'s extension is one `gal`/the platform gallery can
  /// register as a photo. Videos aren't currently routed through this
  /// file's caller (features/image_download.dart only ever handles
  /// image/file saves — see REQ-MEDIA-013's separate, still-open gap for
  /// video's own save path), but the check is format-based rather than
  /// hardcoded to the current caller so it stays correct if that changes.
  static bool isImageExtension(String pathOrName) {
    final lower = pathOrName.toLowerCase();
    return lower.endsWith('.jpg') ||
        lower.endsWith('.jpeg') ||
        lower.endsWith('.png') ||
        lower.endsWith('.gif') ||
        lower.endsWith('.webp') ||
        lower.endsWith('.bmp') ||
        lower.endsWith('.heic') ||
        lower.endsWith('.heif');
  }

  static bool isVideoExtension(String pathOrName) {
    final lower = pathOrName.toLowerCase();
    return lower.endsWith('.mp4') ||
        lower.endsWith('.mov') ||
        lower.endsWith('.webm') ||
        lower.endsWith('.mkv') ||
        lower.endsWith('.avi');
  }
}
