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
import 'package:barechat/barechat/ui/widgets/bc_hover_tip.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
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
  Future<void> _openFileAttachment() async {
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

  /// An m.file message: icon, name, type, size.
  Widget fileBody(BuildContext context, {required ThemeData theme, required L10n? l10n, required String fileMeta, required String fileExt, required String mimeType, required String fileSizeText, required Color fileIconColor, required bool isMediaFile}) =>
      BCHoverTip(
        semanticsTooltip: true,
        message: l10n?.openFile ?? 'Open file',
        child: Semantics(
          button: true,
          // The file NAME is part of the label: the
          // SelectableText below only reports it as
          // a semantics value, which AT-SPI does not
          // expose as a name, so a screen reader
          // could not tell which file arrived.
          label:
              '${l10n?.openFile ?? 'Open file'}: '
              '${event.body ?? l10n?.chatViewTypeFile ?? 'File'}',
          // Also on the labelled node itself: it is the
          // one a screen reader focuses, the InkWell's
          // own tap node is a separate sibling.
          onTap: _openFileAttachment,
          child: InkWell(
            onTap: _openFileAttachment,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (fileSizeText.isEmpty)
                  BCHoverTip(
                    semanticsTooltip: true,
                    message:
                        l10n?.openFile ??
                        'Open file',
                    child: mimeType.isNotEmpty
                        ? BCHoverTip(
                            semanticsTooltip: true,
                            message:
                                l10n?.chatViewFileTypeValueTooltip(mimeType) ??
                                'File type: $mimeType',
                            child: Icon(
                              Icons
                                  .insert_drive_file,
                              size: isMediaFile
                                  ? 28
                                  : null,
                              color: fileIconColor,
                            ),
                          )
                        : Icon(
                            Icons.insert_drive_file,
                            size: isMediaFile
                                ? 28
                                : null,
                            color: fileIconColor,
                          ),
                  )
                else
                  BCHoverTip(
                    semanticsTooltip: true,
                    message:
                        l10n?.openFile ??
                        'Open file',
                    child: BCHoverTip(
                      semanticsTooltip: true,
                      message:
                          l10n?.chatViewFileSizeValueTooltip(fileSizeText) ??
                          'File size: $fileSizeText',
                      child: mimeType.isNotEmpty
                          ? BCHoverTip(
                              semanticsTooltip: true,
                              message:
                                  l10n?.chatViewFileTypeValueTooltip(mimeType) ??
                                  'File type: $mimeType',
                              child: Icon(
                                Icons
                                    .insert_drive_file,
                                size: isMediaFile
                                    ? 28
                                    : null,
                                color:
                                    fileIconColor,
                              ),
                            )
                          : Icon(
                              Icons
                                  .insert_drive_file,
                              size: isMediaFile
                                  ? 28
                                  : null,
                              color: fileIconColor,
                            ),
                    ),
                  ),
                const SizedBox(width: 8),
                Flexible(
                  child: Column(
                    crossAxisAlignment:
                        CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        mainAxisSize:
                            MainAxisSize.min,
                        children: [
                          Flexible(
                            child: SelectableText(
                              event.body ?? l10n?.chatViewTypeFile ?? 'File',
                              maxLines: 1,
                              style: TextStyle(
                                color: outgoing
                                    ? theme
                                          .colorScheme
                                          .onPrimary
                                    : theme
                                          .colorScheme
                                          .onSurface,
                              ),
                            ),
                          ),
                          if (fileExt.isNotEmpty)
                            Padding(
                              // REQ-L10N-002: direction-aware —
                              // separates this tag from the
                              // filename that precedes it in
                              // reading order.
                              padding:
                                  const EdgeInsetsDirectional.only(
                                    start: BCTokens.space6,
                                  ),
                              child: BCHoverTip(
                                semanticsTooltip: true,
                                message:
                                    l10n?.chatViewFileTypeTooltip ??
                                    'File type',
                                child: Container(
                                  padding:
                                      const EdgeInsets.symmetric(
                                        horizontal:
                                            BCTokens.space4,
                                        vertical: BCTokens.space2,
                                      ),
                                  decoration: BoxDecoration(
                                    color: outgoing
                                        ? theme
                                              .colorScheme
                                              .onPrimary
                                              .withValues(
                                                alpha:
                                                    0.15,
                                              )
                                        : theme
                                              .colorScheme
                                              .surfaceContainerHigh,
                                    borderRadius:
                                        BorderRadius.circular(
                                          4,
                                        ),
                                  ),
                                  child: Text(
                                    '.${fileExt.toLowerCase()}',
                                    style: TextStyle(
                                      fontSize: BCTokens.sizeChip,
                                      fontFamily:
                                          BCTokens.fontMono,
                                      color:
                                          outgoing
                                          ? theme
                                                .colorScheme
                                                .onPrimary
                                                .withValues(
                                                  alpha: 0.8,
                                                )
                                          : theme
                                                .colorScheme
                                                .onSurfaceVariant,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          IconButton(
                            icon: Icon(
                              Icons.copy,
                              size: 14,
                              color: outgoing
                                  ? theme
                                        .colorScheme
                                        .onPrimary
                                  : theme
                                        .colorScheme
                                        .primary,
                            ),
                            tooltip:
                                l10n?.chatViewCopyFilenameTooltip ??
                                'Copy filename',
                            visualDensity:
                                VisualDensity
                                    .compact,
                            padding:
                                EdgeInsets.zero,
                            constraints:
                                const BoxConstraints(
                                  minWidth: 28,
                                  minHeight: 28,
                                ),
                            onPressed: () {
                              Clipboard.setData(
                                ClipboardData(
                                  text:
                                      event.body ??
                                      '',
                                ),
                              );
                              ScaffoldMessenger.of(
                                context,
                              ).showSnackBar(
                                SnackBar(
                                  content: Text(
                                    l10n?.chatViewFilenameCopiedMessage ??
                                        'Filename copied',
                                  ),
                                  duration:
                                      Duration(
                                        seconds: 2,
                                      ),
                                ),
                              );
                            },
                          ),
                        ],
                      ),
                      if (mimeType.isNotEmpty)
                        Text(
                          mimeType,
                          overflow:
                              TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: BCTokens.sizeMeta,
                            color: outgoing
                                ? theme
                                      .colorScheme
                                      .onPrimary
                                      .withValues(
                                        alpha: 0.7,
                                      )
                                : theme
                                      .colorScheme
                                      .onSurfaceVariant,
                          ),
                        ),
                      if (fileMeta.isNotEmpty)
                        BCHoverTip(
                          semanticsTooltip: true,
                          message:
                              l10n?.chatViewFileSizeTooltip ??
                              'File size',
                          child: Text.rich(
                            TextSpan(
                              children: [
                                if (fileExt
                                    .isNotEmpty) ...[
                                  TextSpan(
                                    text: fileExt,
                                  ),
                                  const TextSpan(
                                    text: ' · ',
                                  ),
                                ],
                                if (fileSizeText
                                    .isNotEmpty)
                                  TextSpan(
                                    text:
                                        fileSizeText,
                                    style: const TextStyle(
                                      fontWeight:
                                          FontWeight
                                              .w600,
                                    ),
                                  ),
                              ],
                            ),
                            style: TextStyle(
                              fontSize: BCTokens.sizeMeta,
                              color: outgoing
                                  ? theme
                                        .colorScheme
                                        .onPrimary
                                        .withValues(
                                          alpha:
                                              0.7,
                                        )
                                  : theme
                                        .colorScheme
                                        .onSurfaceVariant,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      );
}
