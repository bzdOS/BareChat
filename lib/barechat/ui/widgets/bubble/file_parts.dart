// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_BUBBLE_FILE_PARTS
/// purpose: Name badge, size, type, colour and opening of a file attachment.
// END_BUBBLE_FILE_PARTS
import 'dart:async';

import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/features/encrypted_media.dart';
import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
// Prefixed: intl exports its own TextDirection, which would otherwise
// collide with dart:ui/material's TextDirection (already used unqualified
// throughout this file for RTL/LTR text rendering).
import 'package:url_launcher/url_launcher.dart';
import 'package:barechat/barechat/ui/widgets/bubble/format.dart';
import 'package:barechat/barechat/ui/widgets/bubble/inputs.dart';

String extBadge(String? name) {
  if (name == null) return '';
  final dot = name.lastIndexOf('.');
  if (dot < 0 || dot == name.length - 1) return '';
  final ext = name.substring(dot + 1);
  if (ext.length > 6 || !RegExp(r'^[A-Za-z0-9]+$').hasMatch(ext)) return '';
  return ext.toUpperCase();
}

String fileMetaOf(BCEvent event) {
  final parts = <String>[];
  final ext = extBadge(event.body);
  if (ext.isNotEmpty) parts.add(ext);
  final sizeInfo = event.content?['info']?['size'];
  if (sizeInfo is num) {
    final size = formatSize(sizeInfo);
    if (size.isNotEmpty) parts.add(size);
  }
  return parts.join(' · ');
}

/// File-icon color for the m.file row, keyed by MIME type or file
/// extension: images → green, video → blue, audio → purple. When no MIME
/// is available but the filename carries a common-doc extension, the
/// extension derives the color (pdf → red, zip → amber, doc → blue).
/// Returns null for unknown types so callers can fall back to a readable
/// theme color.
Color? fileTypeColor(
  String mimeType,
  String filename,
  BCPalette palette,
) {
  final s = '$mimeType $filename'.toLowerCase();
  final green = palette.acc;
  final blue = palette.blue;
  final purple = palette.violet;
  final red = palette.red;
  final amber = palette.amberHi;
  if (s.contains('image') ||
      s.endsWith('.jpg') ||
      s.endsWith('.jpeg') ||
      s.endsWith('.png') ||
      s.endsWith('.gif') ||
      s.endsWith('.webp') ||
      s.endsWith('.bmp')) {
    return green;
  }
  if (s.contains('video') ||
      s.endsWith('.mp4') ||
      s.endsWith('.mkv') ||
      s.endsWith('.mov') ||
      s.endsWith('.webm')) {
    return blue;
  }
  if (s.contains('audio') ||
      s.contains('ogg') ||
      s.endsWith('.mp3') ||
      s.endsWith('.m4a') ||
      s.endsWith('.wav') ||
      s.endsWith('.flac') ||
      s.endsWith('.aac')) {
    return purple;
  }
  if (mimeType.isEmpty) {
    final name = filename.toLowerCase();
    final dot = name.lastIndexOf('.');
    final ext = dot >= 0 ? name.substring(dot + 1) : '';
    if (ext == 'pdf') return red;
    if (ext == 'zip' ||
        ext == 'rar' ||
        ext == '7z' ||
        ext == 'tar' ||
        ext == 'gz') {
      return amber;
    }
    if (ext == 'doc' || ext == 'docx' || ext == 'odt') return blue;
  }
  return null;
}

extension BubbleFileParts on BCMessageBubbleInputs {
  /// Opens an m.file attachment in the platform's default handler (FC #2009).
  Future<void> openFileAttachment() async {
    final file = event.content?['file'];
    if (file is Map) {
      final path = await EncryptedMediaCache.resolve(
        event.id,
        file.cast<String, dynamic>(),
      );
      if (path != null) await launchUrl(Uri.file(path));
      return;
    }
    final url = resolveMxc(event.content?['url']?.toString() ?? '');
    if (await canLaunchUrl(Uri.parse(url))) await launchUrl(Uri.parse(url));
  }
}
