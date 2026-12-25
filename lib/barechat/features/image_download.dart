// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_IMAGE_DOWNLOAD
/// purpose: Shared "save image to disk" logic used by the fullscreen
///   preview and the message bubble (FC #2403).
// END_IMAGE_DOWNLOAD
import 'package:barechat/barechat/app/app_dirs.dart';
import 'dart:io';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/features/download_history.dart';
import 'package:barechat/barechat/features/gallery_integration.dart';
import 'package:barechat/barechat/features/internet_mark.dart';
import 'package:barechat/barechat/features/safe_file_name.dart';
import 'package:barechat/barechat/features/temp_cleanup.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Download [url] to Downloads (fallback: Documents). Returns the saved
/// path, or throws on failure.
Future<String> saveImageToDisk(String url) async {
  final tmp = await TempCleanup.openedDir(await AppDirs.temporary());
  final dest = '${tmp.path}/bc_media_${DateTime.now().microsecondsSinceEpoch}';
  final response = await BareChatBackend().downloadMedia({
    'url': url,
    'dest': dest,
  });
  if (response['error'] != null) {
    throw HttpException('media download failed: ${response['error']}');
  }
  final dir = await AppDirs.downloads() ?? await AppDirs.documents();
  final contentType = response['content_type']?.toString();
  final filename = _resolvedFilename(url, contentType);
  final file = uniqueFileFor(dir.path, filename);
  await File(dest).copy(file.path);
  await File(dest).delete();
  await markFromInternet(file.path);
  // REQ-MEDIA-037 (issues #3214/#3331): record every successful save so it
  // can be revisited and re-opened from a download-history screen later.
  await DownloadHistory.record(
    file.path,
    file.uri.pathSegments.last,
    contentType?.split(';').first.trim() ?? '',
  );
  // REQ-MEDIA-039 (issue #174): also hand it to the system gallery, so it
  // shows up alongside other device photos instead of only in this app's
  // own Downloads folder.
  if (GalleryIntegration.isImageExtension(file.path)) {
    await GalleryIntegration.registerImage(file.path);
  }
  return file.path;
}

/// FC #1717: a target filename that doesn't already exist in [dirPath],
/// incrementing the *stem* rather than the suffix when it does — 'photo.jpg'
/// becomes 'photo_1.jpg', 'photo_2.jpg', etc. (never 'photo.jpg_1' or
/// 'photo_jpg.jpg').
File uniqueFileFor(String dirPath, String filename) {
  var candidate = File('$dirPath/$filename');
  if (!candidate.existsSync()) return candidate;
  final ext = _extensionOf(filename) ?? '';
  final stem = ext.isEmpty
      ? filename
      : filename.substring(0, filename.length - ext.length);
  var n = 1;
  do {
    candidate = File('$dirPath/${stem}_$n$ext');
    n++;
  } while (candidate.existsSync());
  return candidate;
}

String _resolvedFilename(String url, String? contentType) {
  final segments = Uri.parse(url).pathSegments;
  var base = segments.isEmpty ? '' : segments.last;
  base = safeFileName(base, fallback: '');
  if (base.isEmpty) {
    base = 'image_${DateTime.now().millisecondsSinceEpoch}';
  }
  final nameExt = _extensionOf(base);
  final ctExt = _extensionFor(contentType);
  if (ctExt != null) {
    return nameExt == ctExt
        ? base
        : '${base.substring(0, base.length - (nameExt?.length ?? 0))}$ctExt';
  }
  return nameExt != null ? base : '$base.png';
}

/// Test hook: overrides Platform.isAndroid for [saveLocalFileToDisk].
@visibleForTesting
bool? debugIsAndroidOverride;

/// Android "Save file": MainActivity copies into the public Downloads
/// collection (`Download/BareChat/<name>`); answers the real resulting path.
const MethodChannel _publicDownloads = MethodChannel(
  'im.barechat/public_downloads',
);

String _mimeForName(String name) {
  switch (_extensionOf(name)?.toLowerCase()) {
    case '.pdf':
      return 'application/pdf';
    case '.jpg':
    case '.jpeg':
      return 'image/jpeg';
    case '.png':
      return 'image/png';
    case '.gif':
      return 'image/gif';
    case '.webp':
      return 'image/webp';
    case '.mp4':
      return 'video/mp4';
    case '.txt':
      return 'text/plain';
    default:
      return 'application/octet-stream';
  }
}

/// Saves an already-local file (e.g. a decrypted encrypted attachment —
/// there is no network URL to re-download, unlike [saveImageToDisk]) to
/// Downloads (fallback: Documents). [suggestedName] is the original
/// filename (e.g. the event's body) when known — used verbatim (FC #1717's
/// stem-incrementing applied via [uniqueFileFor] if it collides) instead of
/// the generic timestamp name [extensionHint] falls back to.
Future<String> saveLocalFileToDisk(
  String path, {
  String extensionHint = '.jpg',
  String? suggestedName,
}) async {
  final name = (suggestedName != null && suggestedName.isNotEmpty)
      ? _sanitizeFilename(suggestedName)
      : 'image_${DateTime.now().millisecondsSinceEpoch}$extensionHint';
  if (debugIsAndroidOverride ?? Platform.isAndroid) {
    try {
      final shown = await _publicDownloads.invokeMethod<String>('saveFile', {
        'path': path,
        'name': name,
        'mime': _mimeForName(name),
      });
      if (shown != null && shown.isNotEmpty) {
        await DownloadHistory.record(
          shown,
          shown.substring(shown.lastIndexOf('/') + 1),
          '',
        );
        return shown;
      }
      debugPrint('public downloads save answered no path; using app dir');
    } catch (e) {
      debugPrint('public downloads save failed ($e); using app dir');
    }
  }
  final dir = await AppDirs.downloads() ?? await AppDirs.documents();
  final dest = uniqueFileFor(dir.path, name);
  await File(path).copy(dest.path);
  await markFromInternet(dest.path);
  // REQ-MEDIA-037: see saveImageToDisk's identical call for why. No
  // Content-Type header to read here (this is a local-to-local copy, not a
  // network response) — the download-history UI falls back to the
  // filename's own extension for its icon when mimeType is empty.
  await DownloadHistory.record(dest.path, dest.uri.pathSegments.last, '');
  // REQ-MEDIA-039: see saveImageToDisk's identical call for why.
  if (GalleryIntegration.isImageExtension(dest.path)) {
    await GalleryIntegration.registerImage(dest.path);
  } else if (GalleryIntegration.isVideoExtension(dest.path)) {
    await GalleryIntegration.registerVideo(dest.path);
  }
  return dest.path;
}

String _sanitizeFilename(String name) {
  return safeFileName(
    name,
    fallback: 'file_${DateTime.now().millisecondsSinceEpoch}',
  );
}

String? _extensionOf(String name) {
  final dot = name.lastIndexOf('.');
  if (dot <= 0 || dot == name.length - 1) return null;
  return name.substring(dot);
}

String? _extensionFor(String? contentType) {
  switch (contentType?.split(';').first.trim().toLowerCase()) {
    case 'image/jpeg':
    case 'image/jpg':
      return '.jpg';
    case 'image/png':
      return '.png';
    case 'image/gif':
      return '.gif';
    case 'image/webp':
      return '.webp';
    case 'image/bmp':
      return '.bmp';
    case 'image/svg+xml':
      return '.svg';
    case 'image/avif':
      return '.avif';
    case 'image/tiff':
      return '.tiff';
    case 'image/x-icon':
    case 'image/vnd.microsoft.icon':
      return '.ico';
    default:
      return null;
  }
}
