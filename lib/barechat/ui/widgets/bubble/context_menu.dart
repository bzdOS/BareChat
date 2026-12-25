// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_BUBBLE_CONTEXT_MENU
/// purpose: The right-click menu of a message.
// END_BUBBLE_CONTEXT_MENU
import 'dart:async';

import 'package:barechat/barechat/ui/chat_controller.dart'
    show kMediaEditMsgTypes;
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
// Prefixed: intl exports its own TextDirection, which would otherwise
// collide with dart:ui/material's TextDirection (already used unqualified
// throughout this file for RTL/LTR text rendering).
import 'package:url_launcher/url_launcher.dart';
import 'package:barechat/barechat/ui/widgets/bubble/inputs.dart';
import 'package:barechat/barechat/ui/widgets/bubble/permalink.dart';
import 'package:barechat/barechat/ui/widgets/bubble/reactions.dart';
import 'package:barechat/barechat/ui/widgets/bubble/system_bodies.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';

extension BubbleContextMenu on BCMessageBubbleInputs {
  /// Desktop right-click context menu at the cursor (FC #2870).
  Future<void> showContextMenuAt(BuildContext context, Offset position) async {
    final l10n = Localizations.of<L10n>(context, L10n);
    final entries = <PopupMenuEntry<String>>[
      PopupMenuItem(
        value: 'reply',
        child: ListTile(
          leading: BCIcon(BCIcons.reply),
          title: Text(l10n?.reply ?? 'Reply'),
          dense: true,
        ),
      ),
      PopupMenuItem(
        value: 'react',
        child: ListTile(
          leading: BCIcon(BCIcons.smile),
          title: Text(l10n?.chatViewReactAction ?? 'React'),
          dense: true,
        ),
      ),
      PopupMenuItem(
        value: 'replyprivate',
        child: ListTile(
          leading: BCIcon(BCIcons.lock),
          title: Text(l10n?.chatViewReplyPrivatelyTooltip ?? 'Reply privately'),
          dense: true,
        ),
      ),
      PopupMenuItem(
        value: 'copy',
        child: ListTile(
          leading: BCIcon(BCIcons.copy),
          title: Text(l10n?.copy ?? 'Copy'),
          dense: true,
        ),
      ),
      if (event.senderId != null)
        PopupMenuItem(
          value: 'copymention',
          child: ListTile(
            leading: BCIcon(BCIcons.at),
            title: Text(l10n?.memberListCopyMention ?? 'Copy mention'),
            dense: true,
          ),
        ),
      if ((event.senderName ?? event.senderId) != null)
        PopupMenuItem(
          value: 'copysender',
          child: ListTile(
            leading: BCIcon(BCIcons.user),
            title: Text(
              l10n?.chatViewCopySenderNameAction ?? 'Copy sender name',
            ),
            dense: true,
          ),
        ),
      if (event.senderId != null)
        PopupMenuItem(
          value: 'copysenderid',
          child: ListTile(
            leading: BCIcon(BCIcons.at),
            title: Text(l10n?.chatViewCopySenderIdAction ?? 'Copy sender ID'),
            dense: true,
          ),
        ),
      if (event.messageType == 'm.file')
        PopupMenuItem(
          value: 'open',
          child: ListTile(
            leading: BCIcon(BCIcons.external),
            title: Text(l10n?.open ?? 'Open'),
            dense: true,
          ),
        ),
      if (isImage || event.messageType == 'm.image')
        PopupMenuItem(
          value: 'copyurl',
          child: ListTile(
            leading: BCIcon(BCIcons.copy),
            title: Text(l10n?.chatViewCopyImageUrlAction ?? 'Copy image URL'),
            dense: true,
          ),
        ),
      PopupMenuItem(
        value: 'permalink',
        child: ListTile(
          leading: BCIcon(BCIcons.link),
          title: Text(l10n?.chatViewPermalinkAction ?? 'Permalink'),
          dense: true,
        ),
      ),
      PopupMenuItem(
        value: 'profile',
        child: ListTile(
          leading: BCIcon(BCIcons.user),
          title: Text(l10n?.chatViewViewProfileAction ?? 'View profile'),
          dense: true,
        ),
      ),
      PopupMenuItem(
        value: 'pin',
        child: ListTile(
          leading: BCIcon(BCIcons.pin),
          title: Text(l10n?.chatViewPinUnpinItem ?? 'Pin/Unpin'),
          dense: true,
        ),
      ),
      PopupMenuItem(
        value: 'source',
        child: ListTile(
          leading: BCIcon(BCIcons.code),
          title: Text(l10n?.chatViewViewSourceAction ?? 'View source'),
          dense: true,
        ),
      ),
      PopupMenuItem(
        value: 'forward',
        child: ListTile(
          leading: BCIcon(BCIcons.forward),
          title: Text(l10n?.forward ?? 'Forward'),
          dense: true,
        ),
      ),
      if (outgoing)
        PopupMenuItem(
          value: 'edit',
          // REQ-MEDIA-044: same "Edit caption" vs "Edit" split as the
          // mobile long-press sheet (showActionSheet above) — a media message's
          // edit only ever changes its caption, never the attachment.
          child: ListTile(
            leading: const BCIcon(BCIcons.pencil),
            title: Text(
              kMediaEditMsgTypes.contains(event.messageType)
                  ? l10n?.chatViewEditCaptionAction ?? 'Edit caption'
                  : l10n?.edit ?? 'Edit',
            ),
            dense: true,
          ),
        ),
      if (onHideForMe != null)
        PopupMenuItem(
          value: 'hideForMe',
          child: ListTile(
            leading: const BCIcon(BCIcons.eyeOff),
            title: Text(l10n?.chatViewHideForMeAction ?? 'Delete for me'),
            dense: true,
          ),
        ),
      if (outgoing || canRedactOthers)
        PopupMenuItem(
          value: 'delete',
          child: ListTile(
            leading: BCIcon(BCIcons.trash),
            title: Text(l10n?.delete ?? 'Delete'),
            dense: true,
          ),
        ),
    ];
    final choice = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(
        position.dx,
        position.dy,
        position.dx,
        position.dy,
      ),
      items: entries,
    );
    if (choice == null || !context.mounted) return;
    switch (choice) {
      case 'reply':
        onReply?.call();
      case 'react':
        showReactionPicker(context);
        break;
      case 'replyprivate':
        onReplyPrivate?.call();
      case 'copy':
        Clipboard.setData(ClipboardData(text: event.body ?? ''));
      case 'copymention':
        if (event.senderId != null)
          Clipboard.setData(ClipboardData(text: '@${event.senderId}'));
      case 'copysender':
        Clipboard.setData(
          ClipboardData(text: event.senderName ?? event.senderId ?? ''),
        );
      case 'copysenderid':
        Clipboard.setData(ClipboardData(text: event.senderId ?? ''));
      case 'open':
        final url = resolveMxc(event.content?['url']?.toString() ?? '');
        if (await canLaunchUrl(Uri.parse(url))) await launchUrl(Uri.parse(url));
      case 'copyurl':
        Clipboard.setData(
          ClipboardData(
            text: resolveMxc(event.content?['url']?.toString() ?? ''),
          ),
        );
      case 'permalink':
        Clipboard.setData(ClipboardData(text: permalinkFor(roomId, event.id)));
      case 'profile':
        onViewProfile?.call();
      case 'pin':
        onPin?.call();
      case 'source':
        showSourceDialog(context);
      case 'forward':
        onForward?.call();
      case 'edit':
        onEdit?.call();
      case 'hideForMe':
        onHideForMe?.call();
      case 'delete':
        onDelete();
    }
  }
}
