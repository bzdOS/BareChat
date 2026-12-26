// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_BUBBLE_MENU_MESSAGE_TILES

import 'package:barechat/barechat/ui/widgets/bubble/permalink.dart';
import 'package:barechat/barechat/ui/chat_controller.dart'
    show kMediaEditMsgTypes;
import 'package:barechat/barechat/ui/utils.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
// Prefixed: intl exports its own TextDirection, which would otherwise
// collide with dart:ui/material's TextDirection (already used unqualified
// throughout this file for RTL/LTR text rendering).
import 'package:barechat/barechat/ui/generated/keys.g.dart' show ChatIds, ChatKeys;
import 'package:barechat/barechat/ui/widgets/bubble/inputs.dart';
import 'package:barechat/barechat/ui/widgets/bubble/system_bodies.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';

extension BubbleMenuMessageTiles on BCMessageBubbleInputs {
  /// Sender, report and the message actions.
  List<Widget> senderTiles(BuildContext context, {required BuildContext ctx, required L10n? l10n}) => [
      ListTile(
        leading: const BCIcon(BCIcons.user),
        title: Text(
          l10n?.chatViewViewProfileAction ?? 'View profile',
        ),
        onTap: () {
          Navigator.pop(ctx);
          onViewProfile?.call();
        },
      ),
      Tooltip(
        message:
            event.messageType == 'm.text' ||
                event.messageType == 'm.emote' ||
                event.messageType == null
            ? (l10n?.messageCopyQuoteTooltip ?? 'Copies the message as a quote')
            : (l10n?.messageCopyMediaQuoteTooltip ?? 'Copies the media as a quoted link'),
        child: ListTile(
          leading: const BCIcon(BCIcons.quote),
          title: Text(
            l10n?.chatViewCopyAsQuoteAction ?? 'Copy as quote',
          ),
          onTap: () {
            final isText =
                event.messageType == 'm.text' ||
                event.messageType == 'm.emote' ||
                event.messageType == null;
            final String quote;
            if (isText) {
              quote = '> ${event.body ?? ''}\n';
            } else {
              quote =
                  '> [${event.body ?? 'File'}](${permalinkFor(roomId, event.id)})';
            }
            Clipboard.setData(ClipboardData(text: quote));
            Navigator.pop(ctx);
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  l10n?.chatViewQuoteCopiedMessage ?? 'Quote copied',
                ),
                duration: Duration(seconds: 2),
              ),
            );
          },
        ),
      ),
      if (event.senderId != null)
        Tooltip(
          message:
              l10n?.chatViewCopyMentionTooltip ??
              'Copy a mention of the sender',
          child: ListTile(
            leading: const BCIcon(BCIcons.at),
            title: Text(
              l10n?.memberListCopyMention ?? 'Copy mention',
            ),
            onTap: () {
              Clipboard.setData(
                ClipboardData(text: '@${event.senderId}'),
              );
              Navigator.pop(ctx);
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text(
                    l10n?.chatViewMentionCopied ?? 'Mention copied',
                  ),
                  duration: Duration(seconds: 2),
                ),
              );
            },
          ),
        ),
      if ((event.senderName ?? event.senderId) != null)
        Tooltip(
          message:
              l10n?.chatViewCopySenderNameTooltip ??
              "Copy the sender's display name",
          child: ListTile(
            leading: const BCIcon(BCIcons.user),
            title: Text(
              l10n?.chatViewCopySenderNameAction ??
                  'Copy sender name',
            ),
            onTap: () {
              Clipboard.setData(
                ClipboardData(
                  text: event.senderName ?? event.senderId ?? '',
                ),
              );
              Navigator.pop(ctx);
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text(
                    l10n?.chatViewSenderNameCopiedMessage ??
                        'Sender name copied',
                  ),
                  duration: Duration(seconds: 2),
                ),
              );
            },
          ),
        ),
      if (event.senderId != null)
        Tooltip(
          message:
              l10n?.chatViewCopySenderIdTooltip ??
              "Copy the sender's Matrix ID",
          child: ListTile(
            leading: const BCIcon(BCIcons.at),
            title: Text(
              l10n?.chatViewCopySenderIdAction ?? 'Copy sender ID',
            ),
            onTap: () {
              Clipboard.setData(
                ClipboardData(text: event.senderId ?? ''),
              );
              Navigator.pop(ctx);
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text(
                    l10n?.chatViewSenderIdCopiedMessage ??
                        'Sender ID copied',
                  ),
                  duration: Duration(seconds: 2),
                ),
              );
            },
          ),
        ),
      if (event.senderId != null)
        ListTile(
          leading: const BCIcon(BCIcons.server),
          title: Text(
            l10n?.chatViewCopySenderServerAction ??
                'Copy sender server',
          ),
          onTap: () {
            final sender = event.senderId;
            final server = sender != null && sender.contains(':')
                ? sender.substring(sender.lastIndexOf(':') + 1)
                : (sender ?? '');
            Clipboard.setData(ClipboardData(text: server));
            Navigator.pop(ctx);
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  l10n?.chatViewServerCopiedMessage ??
                      'Server copied',
                ),
                duration: Duration(seconds: 2),
              ),
            );
          },
        ),
      Tooltip(
        message: onTranslate != null
            ? (l10n?.messageTranslateTooltip ?? 'Translate the message into your preferred language')
            : (l10n?.messageTranslateUnavailableTooltip ?? 'Translate — not available for this message'),
        child: ListTile(
          leading: const Icon(Icons.translate_outlined),
          title: Text(l10n?.chatViewTranslateAction ?? 'Translate'),
          onTap: () {
            Navigator.pop(ctx);
            onTranslate?.call();
          },
        ),
      ),
      Tooltip(
        message: onReplyPrivate != null
            ? (l10n?.messageReplyPrivatelyTooltip ?? 'Reply to this message privately — opens a direct message with the sender')
            : (l10n?.messageReplyPrivatelyUnavailableTooltip ?? 'Reply privately — not available in this room'),
        child: ListTile(
          leading: const BCIcon(BCIcons.lock),
          title: Text(
            l10n?.chatViewReplyPrivatelyTooltip ?? 'Reply privately',
          ),
          onTap: () {
            Navigator.pop(ctx);
            onReplyPrivate?.call();
          },
        ),
      ),
      Tooltip(
        message:
            l10n?.chatViewReportTooltip ??
            'Report this message to the server admins — abuse or spam gets flagged for review',
        child: withSemanticsId(
          ChatIds.chatMenuReport,
          ListTile(
            key: ChatKeys.chatMenuReport,
            leading: const BCIcon(BCIcons.flag),
            title: Text(l10n?.chatViewReportAction ?? 'Report'),
            onTap: () {
              Navigator.pop(ctx);
              onReport?.call();
            },
          ),
        ),
      ),
      Tooltip(
        message:
            l10n?.chatViewViewSourceTooltip ??
            'View source — shows the raw event JSON with the full body',
        child: ListTile(
          leading: const BCIcon(BCIcons.code),
          title: Text(
            l10n?.chatViewViewSourceAction ?? 'View source',
          ),
          onTap: () {
            Navigator.pop(ctx);
            showSourceDialog(context);
          },
        ),
      ),
      Tooltip(
        message: l10n?.pin ?? 'Pin',
        child: ListTile(
          leading: const BCIcon(BCIcons.pin),
          title: Text(l10n?.chatViewPinUnpinItem ?? 'Pin/Unpin'),
          onTap: () {
            Navigator.pop(ctx);
            onPin?.call();
          },
        ),
      ),
  ];

  /// Translate, edit, hide and delete.
  List<Widget> ownTiles({required BuildContext ctx, required L10n? l10n}) => [
      Tooltip(
        message:
            l10n?.chatViewForwardTooltip ?? 'Forward this message',
        child: ListTile(
          leading: const BCIcon(BCIcons.forward),
          title: Text(l10n?.forward ?? 'Forward'),
          onTap: () {
            Navigator.pop(ctx);
            onForward?.call();
          },
        ),
      ),
      if (outgoing)
        Tooltip(
          // REQ-MEDIA-044: a media message's "Edit" only ever changes
          // its caption (the attachment itself is preserved) — say so
          // explicitly rather than the generic "Edit this message"
          // wording, which used to also be shown here even though the
          // action silently replaced the image/video/file with a
          // plain-text message before this fix.
          message: kMediaEditMsgTypes.contains(event.messageType)
              ? (l10n?.messageEditCaptionTooltip ?? 'Edit this message\'s caption — keeps the attachment')
              : (l10n?.messageEditTextTooltip ?? 'Edit this message — opens the input with the current text'),
          child: withSemanticsId(
            ChatIds.chatMenuEdit,
            ListTile(
              key: ChatKeys.chatMenuEdit,
              leading: const BCIcon(BCIcons.pencil),
              title: Text(
                kMediaEditMsgTypes.contains(event.messageType)
                    ? l10n?.chatViewEditCaptionAction ?? 'Edit caption'
                    : l10n?.edit ?? 'Edit',
              ),
              onTap: () {
                Navigator.pop(ctx);
                onEdit?.call();
              },
            ),
          ),
        ),
      if (onHideForMe != null)
        ListTile(
          leading: const BCIcon(BCIcons.eyeOff),
          title: Text(l10n?.chatViewHideForMeAction ?? 'Delete for me'),
          onTap: () {
            Navigator.pop(ctx);
            onHideForMe?.call();
          },
        ),
      if (outgoing || canRedactOthers)
        Tooltip(
          message:
              l10n?.chatViewDeleteMessageTooltip ??
              'Delete this message — this cannot be undone',
          child: withSemanticsId(
            ChatIds.chatMenuDelete,
            ListTile(
              key: ChatKeys.chatMenuDelete,
              leading: const BCIcon(BCIcons.trash),
              title: Text(l10n?.delete ?? 'Delete'),
              onTap: () {
                Navigator.pop(ctx);
                onDelete();
              },
            ),
          ),
        ),
  ];
}
