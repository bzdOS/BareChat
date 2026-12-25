// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_BUBBLE_MENU_TILES
import 'dart:convert';

import 'package:barechat/barechat/ui/utils.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
// Prefixed: intl exports its own TextDirection, which would otherwise
// collide with dart:ui/material's TextDirection (already used unqualified
// throughout this file for RTL/LTR text rendering).
import 'package:barechat/barechat/ui/widgets/bubble/format.dart';
import 'package:barechat/barechat/ui/widgets/bubble/info_sheet.dart';
import 'package:barechat/barechat/ui/widgets/bubble/inputs.dart';
import 'package:barechat/barechat/ui/widgets/bubble/permalink.dart';
import 'package:barechat/barechat/ui/widgets/bubble/reactions.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';

extension BubbleMenuTiles on BCMessageBubbleInputs {
  /// React, reply, thread, select, quote, forward.
  List<Widget> replyTiles(BuildContext context, {required BuildContext ctx, required L10n? l10n}) => [
      Tooltip(
        message:
            l10n?.chatViewReactPickerTooltip ??
            'Opens the reaction picker — pick an emoji to add or remove a reaction',
        child: ListTile(
          leading: const BCIcon(BCIcons.smile),
          title: Text(l10n?.chatViewReactAction ?? 'React'),
          onTap: () {
            Navigator.pop(ctx);
            showReactionPicker(context);
          },
        ),
      ),
      Tooltip(
        message: onReply != null
            ? (l10n?.messageReplyTooltip ?? 'Reply to this message')
            : (l10n?.messageReplyUnavailableTooltip ?? 'Reply to this message — not available in this room'),
        child: ListTile(
          leading: const BCIcon(BCIcons.reply),
          title: Text(l10n?.reply ?? 'Reply'),
          onTap: () {
            Navigator.pop(ctx);
            onReply?.call();
          },
        ),
      ),
      if (onOpenThread != null)
        Tooltip(
          message: threadReplyCount > 0
              ? l10n?.chatViewOpenThreadTooltip ??
                    "Open this message's thread"
              : l10n?.chatViewStartThreadTooltip ??
                    'Start a Matrix thread from this message',
          child: ListTile(
            leading: const BCIcon(BCIcons.thread),
            title: Text(
              threadReplyCount > 0
                  ? l10n?.chatViewViewThreadAction(
                          threadReplyCount,
                        ) ??
                        'View thread ($threadReplyCount)'
                  : l10n?.chatViewStartThreadAction ??
                        'Start a thread',
            ),
            onTap: () {
              Navigator.pop(ctx);
              onOpenThread?.call();
            },
          ),
        ),
      // Long press belongs to reactions; the selection entry point rides in
      // the same sheet rather than beside them. On a desktop pointer the
      // equivalent gesture is right-drag or a checkbox in the row, neither of
      // which exists on a touchscreen, so a touch-only user had no way in.
      // Gated on the callback so a bubble rendered outside a timeline (a
      // preview, a test) does not show an action that does nothing.
      if (onStartSelection != null)
        ListTile(
          leading: const BCIcon(BCIcons.checklist),
          title: Text(
            l10n?.chatViewSelectMessagesTooltip ?? 'Select messages',
          ),
          onTap: () {
            Navigator.pop(ctx);
            onStartSelection?.call();
          },
        ),
      Tooltip(
        message:
            l10n?.chatViewCopyReplyTooltip ??
            'Copies this message as a quoted reply — paste it into the composer to answer',
        child: ListTile(
          leading: const BCIcon(BCIcons.reply),
          title: Text(l10n?.chatViewCopyReplyAction ?? 'Copy reply'),
          onTap: () {
            final quoted = event.threadRoot != null
                ? lookupEvent?.call(event.threadRoot!)
                : null;
            final String copyText;
            if (quoted != null) {
              final quotedBody = quoted.redacted
                  ? (l10n?.chatViewMessageRemovedLabel ?? 'Message removed')
                  : quoted.formattedBody != null &&
                        quoted.formattedBody!.isNotEmpty
                  ? stripHtml(quoted.formattedBody!)
                  : (quoted.body ?? '');
              copyText =
                  '> ${shortSenderId(quoted.senderId ?? '')}: $quotedBody';
            } else {
              copyText = event.body ?? '';
            }
            Clipboard.setData(ClipboardData(text: copyText));
            Navigator.pop(ctx);
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  l10n?.chatViewReplyCopiedMessage ?? 'Reply copied',
                ),
                duration: Duration(seconds: 2),
              ),
            );
          },
        ),
      ),
      Tooltip(
        message:
            l10n?.chatViewCopyMessageLinkTooltip ??
            'Copy a link to this message',
        child: ListTile(
          leading: const BCIcon(BCIcons.link),
          title: Text(l10n?.chatViewPermalinkAction ?? 'Permalink'),
          onTap: () {
            final url = permalinkFor(roomId, event.id);
            Clipboard.setData(ClipboardData(text: url));
            Navigator.pop(ctx);
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  l10n?.chatViewPermalinkCopied ?? 'Permalink copied',
                ),
                duration: Duration(seconds: 2),
              ),
            );
          },
        ),
      ),
      ListTile(
        leading: const BCIcon(BCIcons.hash),
        title: Text(
          l10n?.chatViewCopyMessageIdAction ?? 'Copy message ID',
        ),
        onTap: () {
          Clipboard.setData(ClipboardData(text: event.id));
          Navigator.pop(ctx);
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                l10n?.chatViewMessageIdCopiedMessage ??
                    'Message ID copied',
              ),
              duration: Duration(seconds: 2),
            ),
          );
        },
      ),
      ListTile(
        leading: const BCIcon(BCIcons.clock),
        title: Text(
          l10n?.chatViewCopyTimestampAction ?? 'Copy timestamp',
        ),
        onTap: () {
          Clipboard.setData(
            ClipboardData(
              text: fullTimestamp(
                DateTime.fromMillisecondsSinceEpoch(
                  event.originServerTs,
                ).toLocal(),
                Localizations.localeOf(ctx),
              ),
            ),
          );
          Navigator.pop(ctx);
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                l10n?.chatViewTimestampCopiedMessage ??
                    'Timestamp copied',
              ),
              duration: Duration(seconds: 2),
            ),
          );
        },
      ),
  ];

  /// Message info, pin and the copy actions.
  List<Widget> copyTiles(BuildContext context, {required BuildContext ctx, required L10n? l10n, required String displayText, required bool hasCodeBlock}) => [
      // REQ-CHAT-013: sent time + per-recipient read receipts, not
      // just the single send timestamp the header/tooltip already show.
      Tooltip(
        message:
            l10n?.chatViewMessageInfoTooltip ??
            'When this message was sent and who has read it',
        child: ListTile(
          leading: const BCIcon(BCIcons.info),
          title: Text(l10n?.messageInfo ?? 'Message Info'),
          onTap: () {
            Navigator.pop(ctx);
            showModalBottomSheet(
              context: context,
              isScrollControlled: true,
              builder: (_) =>
                  MessageInfoSheet(roomId: roomId, event: event),
            );
          },
        ),
      ),
      ListTile(
        leading: const BCIcon(BCIcons.copy),
        title: Text(l10n?.copy ?? 'Copy'),
        onTap: () {
          Clipboard.setData(ClipboardData(text: event.body ?? ''));
          Navigator.pop(ctx);
        },
      ),
      ListTile(
        leading: const BCIcon(BCIcons.copy),
        title: Text(l10n?.chatViewCopyTextAction ?? 'Copy text'),
        onTap: () {
          Clipboard.setData(ClipboardData(text: event.body ?? ''));
          Navigator.pop(ctx);
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                l10n?.chatViewTextCopiedMessage ?? 'Text copied',
              ),
              duration: Duration(seconds: 2),
            ),
          );
        },
      ),
      Tooltip(
        message:
            l10n?.chatViewCopyFormattedTextTooltip ??
            'Copies the formatted text',
        child: ListTile(
          leading: const Icon(Icons.text_fields_outlined),
          title: Text(
            l10n?.chatViewCopyFormattedTextAction ??
                'Copy formatted text',
          ),
          onTap: () {
            final formatted =
                event.formattedBody != null &&
                    event.formattedBody!.isNotEmpty
                ? event.formattedBody!
                : event.body ?? '';
            Clipboard.setData(ClipboardData(text: formatted));
            Navigator.pop(ctx);
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  l10n?.chatViewFormattedTextCopiedMessage ??
                      'Formatted text copied',
                ),
                duration: Duration(seconds: 2),
              ),
            );
          },
        ),
      ),
      Tooltip(
        message:
            l10n?.chatViewCopyAsPlainTextTooltip ??
            'Copies the message as plain text',
        child: ListTile(
          leading: const BCIcon(BCIcons.copy),
          title: Text(
            l10n?.chatViewCopyAsPlainTextAction ??
                'Copy as plain text',
          ),
          onTap: () {
            Clipboard.setData(ClipboardData(text: event.body ?? ''));
            Navigator.pop(ctx);
          },
        ),
      ),
      Tooltip(
        message:
            l10n?.chatViewCopyBodyTooltip ?? 'Copy the message body',
        child: ListTile(
          leading: const Icon(Icons.text_snippet_outlined),
          title: Text(l10n?.chatViewCopyBodyAction ?? 'Copy body'),
          onTap: () {
            Clipboard.setData(ClipboardData(text: event.body ?? ''));
            Navigator.pop(ctx);
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  l10n?.chatViewBodyCopiedMessage ?? 'Body copied',
                ),
                duration: Duration(seconds: 2),
              ),
            );
          },
        ),
      ),
      if (hasCodeBlock)
        Tooltip(
          message:
              l10n?.chatViewCopyAsCodeTooltip ??
              'Copies the body as a code block',
          child: ListTile(
            leading: const BCIcon(BCIcons.code),
            title: Text(
              l10n?.chatViewCopyAsCodeAction ?? 'Copy as code',
            ),
            onTap: () {
              Clipboard.setData(
                ClipboardData(text: event.body ?? ''),
              );
              Navigator.pop(ctx);
            },
          ),
        ),
      Tooltip(
        message:
            event.messageType == 'm.text' ||
                event.messageType == 'm.emote' ||
                event.messageType == null
            ? (l10n?.messageCopyQuoteMarkdownTooltip ?? 'Copies the message as a markdown blockquote')
            : (l10n?.messageCopyMediaMarkdownTooltip ?? 'Copies the media as a markdown link'),
        child: ListTile(
          leading: const BCIcon(BCIcons.code),
          title: Text(
            l10n?.chatViewCopyAsMarkdownAction ?? 'Copy as markdown',
          ),
          onTap: () {
            final isText =
                event.messageType == 'm.text' ||
                event.messageType == 'm.emote' ||
                event.messageType == null;
            final String markdown;
            if (isText) {
              markdown =
                  '> ${displayText.replaceAll('\n', '\n> ')}\n';
            } else {
              markdown =
                  '[${event.body ?? 'File'}](${resolveMxc(event.content?['url']?.toString() ?? '')})';
            }
            Clipboard.setData(ClipboardData(text: markdown));
            Navigator.pop(ctx);
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  l10n?.chatViewCopiedAsMarkdownMessage ??
                      'Copied as markdown',
                ),
                duration: Duration(seconds: 2),
              ),
            );
          },
        ),
      ),
      Tooltip(
        message: l10n?.chatViewCopyAsHtmlTooltip ?? 'Copies as HTML',
        child: ListTile(
          leading: const BCIcon(BCIcons.code),
          title: Text(
            l10n?.chatViewCopyAsHtmlAction ?? 'Copy as HTML',
          ),
          onTap: () {
            final raw =
                event.formattedBody != null &&
                    event.formattedBody!.isNotEmpty
                ? event.formattedBody!
                : null;
            final html = raw ?? '<p>${event.body ?? ''}</p>';
            Clipboard.setData(ClipboardData(text: html));
            Navigator.pop(ctx);
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  l10n?.chatViewCopiedAsHtmlMessage ??
                      'Copied as HTML',
                ),
                duration: Duration(seconds: 2),
              ),
            );
          },
        ),
      ),
      Tooltip(
        message:
            l10n?.chatViewCopyJsonTooltip ??
            'Copy the raw event JSON',
        child: ListTile(
          leading: const BCIcon(BCIcons.code),
          title: Text(l10n?.chatViewCopyJsonAction ?? 'Copy JSON'),
          onTap: () {
            Clipboard.setData(
              ClipboardData(text: jsonEncode(event.content)),
            );
            Navigator.pop(ctx);
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  l10n?.chatViewJsonCopiedMessage ?? 'JSON copied',
                ),
                duration: Duration(seconds: 2),
              ),
            );
          },
        ),
      ),
  ];
}
