// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_BUBBLE_AUDIO_PARTS

import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/utils.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
// Prefixed: intl exports its own TextDirection, which would otherwise
// collide with dart:ui/material's TextDirection (already used unqualified
// throughout this file for RTL/LTR text rendering).
import 'package:barechat/barechat/ui/widgets/bubble/audio_player.dart';
import 'package:barechat/barechat/ui/widgets/bubble/file_parts.dart';
import 'package:barechat/barechat/ui/widgets/bubble/inputs.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';

String _audioDuration(BCEvent event) {
  final info = event.content?['info'];
  if (info is Map && info['duration'] != null) {
    final ms = (info['duration'] as num).toInt();
    final secs = ms ~/ 1000;
    return ' (${secs ~/ 60}:${(secs % 60).toString().padLeft(2, '0')})';
  }
  return '';
}

/// Seconds from the audio `info.duration` (ms), or null when absent —
/// used for an upfront '· Ns' label shown before the player loads.
int? audioDurationSeconds(BCEvent event) {
  final info = event.content?['info'];
  if (info is Map && info['duration'] is num) {
    return (info['duration'] as num) ~/ 1000;
  }
  return null;
}

/// Default bodies/filenames voice message senders use when there is no
/// meaningful audio caption (recordings, not named audio files).
const _defaultVoiceBodies = <String>{
  'voice message',
  'voice-message',
  'voice.m4a',
  'voice.ogg',
  'voice-message.ogg',
  'voice-message.m4a',
  'audio.ogg',
  'audio.m4a',
};

extension BubbleAudioParts on BCMessageBubbleInputs {
  /// True when an m.audio event has an empty body or a default voice message
  /// body/filename, i.e. it is a recording rather than a named audio file.
  bool get _isDefaultVoiceBody {
    final body = event.body;
    if (body == null || body.trim().isEmpty) return true;
    return _defaultVoiceBodies.contains(body.trim().toLowerCase());
  }

  /// Muted filename caption for a named audio file (e.g. 'song.mp3'), shown
  /// above the player when the body is a real filename rather than a default
  /// voice-message placeholder. Mirrors the m.file row's name + ext badge;
  /// tapping copies the filename. Returns a zero-size widget for default
  /// voice bodies so the player renders exactly as before.
  Widget _audioCaption(ThemeData theme, BuildContext context) {
    final l10n = Localizations.of<L10n>(context, L10n);
    final body = event.body;
    if (body == null || body.trim().isEmpty || _isDefaultVoiceBody) {
      return const SizedBox.shrink();
    }
    final ext = extBadge(body);
    final nameColor = outgoing
        ? theme.colorScheme.onPrimary
        : theme.colorScheme.onSurfaceVariant;
    return Padding(
      padding: const EdgeInsets.only(bottom: BCTokens.space4),
      child: Tooltip(
        message:
            l10n?.chatViewAudioFileTapToCopyNameTooltip ??
            'Audio file — tap to copy name',
        // REQ-THEME-019: was a bare GestureDetector — see the timestamp fix
        // above for the full rationale.
        child: Semantics(
          button: true,
          label:
              l10n?.chatViewCopyAudioNameLabel(body) ??
              'Copy audio file name: $body',
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              onTap: () {
                Clipboard.setData(ClipboardData(text: body));
                ScaffoldMessenger.of(context)
                  ..hideCurrentSnackBar()
                  ..showSnackBar(
                    SnackBar(
                      content: Text(
                        l10n?.chatViewAudioNameCopiedMessage ??
                            'Audio name copied',
                      ),
                      duration: Duration(seconds: 2),
                    ),
                  );
              },
              child: ExcludeSemantics(
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(
                      child: Text(
                        body,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: BCTokens.sizeMeta, color: nameColor),
                      ),
                    ),
                    if (ext.isNotEmpty) ...[
                      const SizedBox(width: 4),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: BCTokens.space4,
                          vertical: 1,
                        ),
                        decoration: BoxDecoration(
                          color: outgoing
                              ? theme.colorScheme.onPrimary.withValues(
                                  alpha: 0.15,
                                )
                              : theme.colorScheme.surfaceContainerHigh,
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(
                          '.${ext.toLowerCase()}',
                          style: TextStyle(
                            fontSize: BCTokens.sizeChip,
                            fontFamily: BCTokens.fontMono,
                            color: outgoing
                                ? theme.colorScheme.onPrimary.withValues(
                                    alpha: 0.8,
                                  )
                                : theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// An m.audio message: caption, voice line, player.
  Widget audioBody(BuildContext context, {required ThemeData theme, required L10n? l10n, required String fileMeta, required String fileSizeText}) =>
      Column(
        crossAxisAlignment:
            CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          _audioCaption(theme, context),
          if (_isDefaultVoiceBody)
            Padding(
              padding: const EdgeInsets.only(
                bottom: BCTokens.space4,
              ),
              child: Wrap(
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Tooltip(
                    message:
                        l10n?.voiceMessage ??
                        'Voice message',
                    child: BCIcon(
                      BCIcons.mic,
                      size: 11,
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
                  const SizedBox(width: 4),
                  Text(
                    l10n?.voiceMessage ??
                        'Voice message',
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
                  if (audioDurationSeconds(
                        event,
                      ) !=
                      null) ...[
                    const SizedBox(width: 4),
                    withTooltipBoundary(Tooltip(
                      message:
                          l10n?.chatViewDurationTooltip ??
                          'Duration',
                      child: Text(
                        '· ${audioDurationSeconds(event)}s',
                        style: TextStyle(
                          fontSize: BCTokens.sizeMeta,
                          color: outgoing
                              ? theme
                                    .colorScheme
                                    .onPrimary
                                    .withValues(
                                      alpha: 0.6,
                                    )
                              : theme
                                    .colorScheme
                                    .onSurfaceVariant
                                    .withValues(
                                      alpha: 0.8,
                                    ),
                        ),
                      ),
                    )),
                  ],
                  if (fileSizeText.isNotEmpty) ...[
                    const SizedBox(width: 4),
                    Text(
                      '· $fileSizeText',
                      style: TextStyle(
                        fontSize: BCTokens.sizeMeta,
                        color: outgoing
                            ? theme
                                  .colorScheme
                                  .onPrimary
                                  .withValues(
                                    alpha: 0.6,
                                  )
                            : theme
                                  .colorScheme
                                  .onSurfaceVariant
                                  .withValues(
                                    alpha: 0.8,
                                  ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          AudioMessagePlayer(
            url: event.content?['file'] == null
                ? resolveMxc(
                    event.content?['url']
                            ?.toString() ??
                        '',
                  )
                : null,
            content: event.content,
            body: event.body,
            file: event.content?['file'] is Map
                ? Map<String, dynamic>.from(
                    event.content!['file'] as Map,
                  )
                : null,
            jobId: event.id,
            duration: _audioDuration(event),
            durationSeconds: audioDurationSeconds(
              event,
            ),
            meta: fileMeta,
            outgoing: outgoing,
            sizeText: fileSizeText,
          ),
        ],
      );
}
