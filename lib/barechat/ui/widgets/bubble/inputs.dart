// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_BUBBLE_INPUTS

import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/widgets/url_preview.dart';
import 'package:flutter/material.dart';
// Prefixed: intl exports its own TextDirection, which would otherwise
// collide with dart:ui/material's TextDirection (already used unqualified
// throughout this file for RTL/LTR text rendering).
import 'package:barechat/barechat/ui/widgets/bubble/gestures.dart';

/// The inputs of [BCMessageBubble]; its parts are extensions on this class.
abstract class BCMessageBubbleInputs extends StatelessWidget {
  final BCEvent event;
  final String roomId;
  final bool outgoing;
  final bool autoLoadImage;
  // REQ-MEDIA-034/044: media_settings.dart's "Show image captions" toggle
  // ('showCaptions') was declared but never actually read anywhere when
  // rendering — toggling it had no effect. Mirrors autoLoadImage's own
  // "read from AppState in chat_view.dart, thread down as a plain widget
  // field" pattern rather than reading AppState directly in here.
  final bool showCaptions;
  final bool grouped;
  final List<BCEvent> reactions;
  final bool isImage;
  final String? imageUrl;

  /// Encrypted-attachment counterpart of [imageUrl] (`content.file` instead
  /// of `content.url` — see BareChatBackend.uploadMediaForRoom/the Matrix
  /// spec's "Sending encrypted attachments"). Exactly one of the two is
  /// non-null for an image/sticker message in an encrypted room.
  final Map<String, dynamic>? imageFile;

  /// REQ-CHAT-056: OpenGraph metadata for every link in this message that's
  /// been successfully fetched so far (in the order the links appear in
  /// the body) — a message with several links shows one preview card per
  /// link, each matching its own title/description/image, rather than at
  /// most one overall.
  final List<OGData> ogDataList;
  final void Function(String) onReact;
  final VoidCallback onDelete;

  /// "Delete for me": hide this message on this device only.
  final VoidCallback? onHideForMe;
  final VoidCallback? onReply;
  final VoidCallback? onReplyPrivate;
  final VoidCallback? onEdit;
  final String Function(String) resolveMxc;
  final VoidCallback? onTranslate;
  final VoidCallback? onForward;
  final VoidCallback? onMessageTap;

  /// REQ-CHAT-033: entering selection mode AND selecting this message, in
  /// one hover+click — offered as a hover-only affordance (desktop/mouse,
  /// see [HoverSelectRegion]) so a user isn't forced to activate
  /// selection mode globally via the toolbar toggle/keyboard shortcut
  /// first, the only way in before this. Null while already in selection
  /// mode ([onMessageTap] non-null) — see its use in chat_view.dart.
  final VoidCallback? onHoverSelect;
  final VoidCallback? onSelectableTap;
  final VoidCallback? onRetry;

  /// Cancels this own attachment while it is still uploading or queued; the
  /// X is drawn only when this is set (and the status is sending or queued).
  final VoidCallback? onCancelUpload;
  final VoidCallback? onReport;
  final VoidCallback? onViewProfile;
  final String? searchHighlight;
  final void Function(String answerId)? onPollVote;
  final bool selected;
  final BCEvent? Function(String eventId)? lookupEvent;
  final void Function(String eventId)? onReplyTap;

  /// REQ-CHAT-039: called instead of navigating when a tapped matrix.to
  /// permalink (see [_openUrl]) names an event in THIS room — the room
  /// already on screen. Navigating via `context.go()` to the room's own
  /// current route only resets the one-shot "already jumped" state on a
  /// real room change (BCChatView.didUpdateWidget), so clicking the exact
  /// same permalink a second time while already viewing this room would
  /// otherwise silently do nothing — this callback (BCChatViewController's
  /// `jumpToEvent`) is re-armable and jumps every time it's called,
  /// regardless of whether it was already called with this same id before.
  final void Function(String eventId)? onJumpToEvent;

  /// The widest the sticker picture may be (the user's sticker-size setting).
  /// It bounds the picture only: the bubble also holds the "Sticker" chip, the
  /// name, the time row and, for a foreign message, the avatar, and a cap on the
  /// whole row left the picture 24-84 px wide inside a 100 px row and made the
  /// bubble's own Columns overflow.
  final double? stickerMaxExtent;
  final void Function()? onPin;

  /// REQ-CHAT-058: opens the thread view with this event as the thread
  /// root (starting a new thread, or viewing/replying in an existing one).
  /// Null hides the "Start a thread"/"N replies" affordances entirely.
  final VoidCallback? onOpenThread;

  /// Long-press sheet entry point into the timeline's existing selection mode.
  /// Null where there is no selection mode to enter (see the sheet's own comment).
  final VoidCallback? onStartSelection;

  /// Number of already-loaded replies whose `m.relates_to` points at this
  /// event as an `m.thread` root. 0 means "no thread here (yet)".
  final int threadReplyCount;

  /// Most recent loaded reply of this root's thread, for the summary row's
  /// time and one-line snippet. Null keeps the plain "N replies" summary.
  final BCEvent? threadLastReply;

  /// REQ-CHAT-058: replies of this thread the user has not seen yet; shown as
  /// a badge on the summary row when above zero.
  final int threadUnreadCount;

  /// Display name for [threadLastReply]'s sender when the event itself carries
  /// none (a bundled `latest_event` has only the user id).
  final String? threadLastReplySenderName;
  final String? senderAvatarUrl;

  /// The sender's room-member display name, when known; the header shows it
  /// ahead of the localpart (a local nickname still wins).
  final String? senderDisplayName;

  /// Room-member display names by user id, for naming the sender of a quoted
  /// original in a reply quote the same way the header does.
  final Map<String, String> memberNames;

  /// REQ-CHAT-060: the sender's last-known presence ('online'/'unavailable'/
  /// 'offline'), or null/empty when unknown. Rendered as a small colored dot
  /// on the sender avatar, incoming messages only.
  final String? senderPresence;
  final bool isNew;
  final bool encrypted;

  /// The message came in clear into an encrypted room.
  final bool notEncrypted;

  /// local-history: tick state of an own message (sent / delivered / read).
  final BCDeliveryState deliveryState;
  final bool highlighted;

  /// REQ-MOD-003: whether the viewer holds enough room power to redact
  /// *other* members' messages (their own power level >= the room's
  /// `m.room.power_levels` `redact` threshold, default 50 — see
  /// ChatController.canRedactOthers). Only widens the "Delete" menu item
  /// beyond [outgoing]; "Edit" stays outgoing-only since Matrix only ever
  /// accepts an `m.replace` from the original sender.
  final bool canRedactOthers;

  /// REQ-CHAT-023 (FC #2776): true when this event's id is in the room's
  /// current `pinned_event_ids`. Previously nothing rendered any
  /// per-message indication of this — a pinned message looked identical
  /// to any other while scrolling, with only a bottom summary bar
  /// ("N pinned messages") hinting anything was pinned at all.
  final bool isPinned;

  /// REQ-CHAT-038 (issue #2116): true when [roomId] is a 1:1 direct chat —
  /// suppresses the "via bridge-name" bridge-bot attribution below, since a
  /// DM already makes it obvious who a message is from without also naming
  /// the bridge every single ghost-user message goes through.
  final bool isDirectRoom;

  /// REQ-EMOJI-006/REQ-EMOJI-019: this room's MSC2545 custom-emoji
  /// shortcode → `mxc://` URL map (ChatController.customEmoji, populated via
  /// `getRoomImagePack` merged with the caller's own account-wide
  /// `getUserImagePack` — see `mergeCustomEmojiPacks`) — a `:shortcode:`
  /// token in the message body that's also a key here renders as an inline
  /// image instead of literal text. Empty by default so every existing call
  /// site (including every widget test that constructs a bubble directly)
  /// keeps its current plain-text rendering unless it opts in.
  final Map<String, String> customEmoji;

  const BCMessageBubbleInputs({
    super.key,
    required this.event,
    required this.roomId,
    required this.outgoing,
    this.autoLoadImage = true,
    this.showCaptions = true,
    this.grouped = false,
    this.senderAvatarUrl,
    this.senderDisplayName,
    this.memberNames = const {},
    this.senderPresence,
    required this.reactions,
    this.isImage = false,
    this.imageUrl,
    this.imageFile,
    this.ogDataList = const [],
    required this.onReact,
    required this.onDelete,
    this.onHideForMe,
    this.onReply,
    this.onReplyPrivate,
    this.onEdit,
    this.onTranslate,
    this.onForward,
    this.onMessageTap,
    this.onHoverSelect,
    this.onSelectableTap,
    this.onRetry,
    this.onCancelUpload,
    this.onReport,
    this.onViewProfile,
    this.searchHighlight,
    this.onPollVote,
    this.selected = false,
    this.lookupEvent,
    this.onReplyTap,
    this.onJumpToEvent,
    this.stickerMaxExtent,
    this.onPin,
    this.onOpenThread,
    this.onStartSelection,
    this.threadReplyCount = 0,
    this.threadLastReply,
    this.threadUnreadCount = 0,
    this.threadLastReplySenderName,
    required this.resolveMxc,
    this.isNew = false,
    this.encrypted = false,
    this.notEncrypted = false,
    this.deliveryState = BCDeliveryState.sent,
    this.highlighted = false,
    this.canRedactOthers = false,
    this.isPinned = false,
    this.isDirectRoom = false,
    this.customEmoji = const {},
  });
}
