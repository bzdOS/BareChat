// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
import 'dart:typed_data';

import 'package:barechat/barechat/features/exif_stripper.dart';
import 'package:barechat/barechat/features/media_metadata_stripper.dart';

/// What happens to a media file's bytes between picking and upload.
///
/// Owner requirement (docs/adr-local-history.md, D7): files go out as the
/// original bytes, with their EXIF, with no HEIC transcode, no orientation
/// bake and no downscale. The only transformation left is the explicit
/// "Remove metadata" toggle in the send dialog, off by default; it removes
/// the EXIF segment from JPEG data and touches nothing else.
Future<Uint8List> prepareOutgoingBytes(
  Uint8List bytes,
  String mimeType, {
  required bool removeMetadata,
}) async {
  if (!removeMetadata) return bytes;
  // REQ-MEDIA-061: the format is decided by the file's own signature as
  // well as the declared MIME type, because the declared type can be wrong
  // (a PNG labelled 'image/jpeg'). Anything not recognised or not rewritable
  // goes out as-is.
  if (MediaMetadataStripper.isPng(bytes)) {
    return MediaMetadataStripper.stripPng(bytes) ?? bytes;
  }
  if (MediaMetadataStripper.isMp4(bytes)) {
    return MediaMetadataStripper.stripMp4(bytes) ?? bytes;
  }
  if (mimeType == 'image/jpeg') {
    return await ExifStripper.strip(bytes) ?? bytes;
  }
  return bytes;
}
