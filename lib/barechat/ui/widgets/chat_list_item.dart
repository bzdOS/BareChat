// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_CHAT_LIST_ITEM
/// purpose: One row of the chat list: avatar, name, status badges (one lock for encrypted rooms), last message and unread count.
// END_CHAT_LIST_ITEM
import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/hidden_messages.dart';
import 'package:barechat/barechat/generated/settings.g.dart';
import 'package:barechat/barechat/ui/utils.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/widgets/bc_avatar.dart';
import 'package:barechat/barechat/ui/widgets/bc_long_press.dart';
import 'package:barechat/config/themes.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart' show ChatlistIds, ChatlistKeys;
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/barechat/ui/maybe_l10n.dart';
import 'package:barechat/barechat/generated/design_tokens.g.dart' show BCPalette;
import 'package:flutter/material.dart';

class BCChatListItem extends StatelessWidget {
  final BCRoom room;
  final void Function() onTap;
  final VoidCallback? onAccept;
  final VoidCallback? onDecline;
  final void Function()? onInviteInfo;
  final VoidCallback? onLongPress;

  /// Room manually marked unread by the user (long-press) — shows a dot.
  final bool manuallyUnread;

  /// Search query to bold/underline in the room name.
  final String? highlight;

  /// Space unread aggregation (REQ-ROOM-007): when set, overrides
  /// [room.notificationCount]/[room.hasNewMessages] for the unread badge and
  /// bold-name/"N unread" text — the space's own count plus its children's.
  final int? notificationCountOverride;
  final bool? hasUnreadOverride;

  /// Folder label (REQ-ROOM-028), shown as a small chip next to the name.
  final String? folder;

  /// REQ-FIND-005 (#57): this tile is the current Tab/Shift-Tab keyboard
  /// match while searching the chat list — a brief tinted background, the
  /// same idea as the in-chat search's per-message highlight flash
  /// (message_bubble.dart), so "Tab moves between results" is visible, not
  /// just an internal index nobody can see.
  final bool keyboardHighlighted;

  /// REQ-MISC-003 (FC #784): the direct-chat partner's last-known presence
  /// ('online'/'unavailable'/'offline'), or null when unknown/not a direct
  /// chat/the "Show online status in chat list" setting is off (the caller,
  /// chat_list.dart, only ever populates this for a direct chat and only
  /// while that setting is on — still re-checked here too, defensively, so
  /// toggling the setting off hides an already-loaded dot immediately
  /// rather than waiting for the next sync tick to clear it).
  final String? presence;

  /// A short tag (alias, else the start of the room id) shown next to the
  /// name when another room in the list is named the same, so the two rows
  /// can be told apart; null for a room whose name is its own. See
  /// `roomDisambiguators`.
  final String? disambiguator;

  /// The room is the one open in the wide layout's right pane: drawn on the
  /// palette's selected background and exposed as `selected` in semantics.
  final bool selected;

  const BCChatListItem({
    super.key,
    required this.room,
    required this.onTap,
    this.onLongPress,
    this.onAccept,
    this.onDecline,
    this.onInviteInfo,
    this.manuallyUnread = false,
    this.highlight,
    this.notificationCountOverride,
    this.hasUnreadOverride,
    this.folder,
    this.keyboardHighlighted = false,
    this.presence,
    this.disambiguator,
    this.selected = false,
  });

  /// Число событий этого тике (`newEvents`) с тем же телом и отправителем,
  /// что и `latestEvent` (previewable message only). Повторы подряд показывают
  // в превью один раз со счётчиком (пункт 3 задачи).
  int _trailingRepeatCount(BCRoom room) {
    final ev = room.latestEvent;
    if (ev == null || ev.body == null || ev.body!.isEmpty) return 0;
    if (ev.eventType != 'm.room.message') return 0;
    if (ev.messageType == 'm.notice') return 0;
    var count = 0;
    for (final e in room.newEvents) {
      if (e.eventType == ev.eventType &&
          e.messageType == ev.messageType &&
          e.senderId == ev.senderId &&
          e.body == ev.body &&
          !e.isUnpreviewable) {
        count++;
      }
    }
    return count;
  }

  @override
  Widget build(BuildContext context) {
    final _backend = BareChatBackend();
    final theme = Theme.of(context);
    final l10n = L10n.of(context);
    final displayName = room.displayName;
    // A reaction or its redaction is never a previewable message.
    final lastEvent =
        ((room.latestEvent?.isUnpreviewable ?? false) ||
            HiddenMessages.isHidden(room.id, room.latestEvent?.id))
        ? null
        : room.latestEvent;
    final effectiveNotificationCount =
        notificationCountOverride ?? room.notificationCount;
    final hasUnread =
        (hasUnreadOverride ?? room.hasNewMessages) ||
        effectiveNotificationCount > 0;
    final isInvite = room.membership == BCMembership.invite;
    final isKnock = room.membership == BCMembership.knock;
    // FC #2335: highlight rooms with an unread @mention of me.
    final myId = _backend.userId;
    final mention =
        myId != null &&
        lastEvent?.senderId != myId &&
        (lastEvent?.body?.contains('@$myId') ?? false);
    final compact = AppState().boolOf(SettingKeys.compactMode);
    final mediaIcon = switch (lastEvent?.messageType) {
      'm.image' => Icons.image,
      'm.video' => Icons.movie,
      'm.audio' => Icons.headset,
      'm.file' => Icons.insert_drive_file,
      'm.sticker' => Icons.emoji_emotions,
      _ => null,
    };
    final basePreview = room.typingUserIds.isNotEmpty
        ? (room.typingUserIds.length > 1
              ? l10n.chatListTypingMany(room.typingUserIds.length)
              : l10n.chatListTypingOne(
                  room.typingUserIds.first
                      .split(':')
                      .first
                      .replaceFirst('@', ''),
                ))
        : lastEvent?.eventType == 'm.call.invite'
        ? l10n.chatListCallInvitePreview
        : lastEvent?.messageType == 'm.image'
        ? lastEvent?.caption ?? lastEvent?.body ?? l10n.chatViewTypeImage
        : lastEvent?.messageType == 'm.audio'
        ? l10n.voiceMessage
        : lastEvent?.messageType == 'm.video'
        ? l10n.chatViewTypeVideo
        : lastEvent?.messageType == 'm.file'
        ? lastEvent?.body ?? l10n.chatViewTypeFile
        : lastEvent?.messageType == 'm.sticker'
        ? l10n.stickerLabel
        : lastEvent != null &&
              lastEvent.eventType == 'm.room.encrypted' &&
              (lastEvent.body ?? '').isEmpty
        ? (lastEvent.utdReason == 'waiting'
              ? l10n.chatListUndecryptableWaiting
              : lastEvent.utdReason == 'unavailable'
              ? l10n.chatListUndecryptableNoKey
              : l10n.chatListUndecryptableMessage)
        : lastEvent != null
        ? lastEvent.caption ?? lastEvent.body ?? ''
        // The room topic is deliberately not a preview: it is a description,
        // and shown here it passes for the last message. A room nobody has
        // written in (a queue, a fresh group) read "bridged from queues/..."
        // in the place a message goes, in 92 rows of one real account.
        : lastEvent == null && !room.isDirectChat && room.memberCount > 0
        ? l10n.chatListMembersCount(room.memberCount)
        : room.isEncrypted &&
              (room.latestEventTime > 0 ||
                  room.hasNewMessages ||
                  effectiveNotificationCount > 0)
        // The room has traffic we cannot read (yet): "no messages" would be
        // false, so say that an encrypted message is there.
        ? l10n.encryptedMessage
        : l10n.noMessagesYet;
    // П.3: повторы одного тела от одного отправителя в этом тике — показываем
    // превью один раз со счётчиком повторов.
    final repeatCount = _trailingRepeatCount(room);
    final previewBody = repeatCount > 1 ? '$basePreview (×$repeatCount)' : basePreview;
    final senderId = lastEvent?.senderId;
    final shortSender =
        !room.isDirectChat &&
            room.typingUserIds.isEmpty &&
            senderId != null &&
            senderId != myId
        ? displayNameFor(senderId, AppState().nicknames, {
            if ((lastEvent?.senderName ?? '').isNotEmpty)
              senderId: lastEvent!.senderName!,
          })
        : null;
    final previewText = shortSender != null && previewBody.isNotEmpty
        ? '$shortSender: $previewBody'
        : previewBody;

    // REQ-PLAT-020: gates haptic feedback on the app's own "Haptic feedback"
    // setting. This uses Material's InkWell (for the ripple), which doesn't
    // expose a custom long-press duration the way BCLongPress's
    // RawGestureDetector does, so unlike message_bubble.dart's primary
    // "long-press a message" gesture, this room-list long-press still uses
    // Flutter's fixed default delay — only the vibration is app-controlled
    // here.
    void onLongPressWithHaptics() {
      bcHapticFeedback();
      onLongPress!();
    }

    return AnimatedContainer(
      key: ChatlistKeys.bcChatListItemHighlightContainer,
      duration: const Duration(milliseconds: 200),
      color: keyboardHighlighted
          ? theme.colorScheme.primaryContainer.withValues(alpha: 0.45)
          : selected
          ? BCPalette.of(context).accSoft
          : null,
      // REQ-THEME-019: this outer GestureDetector is deliberately NOT
      // converted — it exists solely to catch `onSecondaryTapDown` (a
      // desktop mouse right-click, opening the same context menu as a
      // long-press), a pointer-only gesture with no keyboard equivalent to
      // give. The actual tap/long-press target — the `InkWell` it wraps —
      // is already fully keyboard-focusable and Enter/Space-activatable on
      // its own (that's what `InkWell` is for), so this row was already
      // keyboard-operable before this sweep; only the bonus right-click
      // shortcut is mouse-only, same as any right-click context menu.
      // REQ-THEME-037: the row's OWN semantics node carried no label — only
      // the avatar's tooltip merged up into it — so a screen reader announced
      // the row while find.bySemanticsLabel and the automation layer could not
      // reach it. The name now sits on the outer node as a real label, and the
      // avatar tooltip is left exactly where it was for sighted hover. This
      // block is self-closing: the GestureDetector below is untouched.
      //
      // REQ-THEME-039: the outer Semantics button node also needs its own
      // `onTap` — without it the node reports an `actions=[tap]` and accepts
      // the action silently (rc=0, screen unchanged) for any screen reader or
      // `devctl tap-id`/`activate` targeting the row as a whole, since the
      // InkWell's own tap action lives on the INNER text node only. The action
      // below is the SAME callback the InkWell uses, so the two cannot drift.
      child: Semantics(
        identifier: ChatlistIds.roomRow,
        button: true,
        // The row is ONE named node: its name is the room (plus the
        // disambiguator), and every child text (preview, timestamp, badges,
        // tooltips) stays its own node. Without this the engine merges those
        // child labels into the row's accessible name ("<room>\n<time>\n
        // <n> unread"), and the Windows UIA row matcher, which needs the
        // exact name, cannot find the row: the unread close-check then
        // clicks Back on an already-closed chat and the relaunch check
        // waits for a room that is on screen.
        explicitChildNodes: true,
        selected: selected,
        // The invite badge is part of the row's own name: with
        // explicitChildNodes the badge text is a separate node, and the
        // Android acceptance scenario names an invite row by the badge on the
        // row button (tool/android_scenario/scenario_lib.py invite_row_name,
        // which reads splitlines()[0]). The first line stays the room name
        // (plus the disambiguator). The Windows scenario matches an invite row
        // by its Accept button and only matches a row by name once the room is
        // joined (no badge), so the extra line changes none of its lookups.
        label: [
          if (disambiguator == null) displayName
          else '$displayName, $disambiguator',
          if (isInvite) l10n.chatListInviteBadge.toUpperCase(),
        ].join('\n'),
        onTap: isInvite ? onInviteInfo : onTap,
        onLongPress: onLongPress == null
            ? null
            : onLongPressWithHaptics,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          excludeFromSemantics: true,
          onSecondaryTapDown: onLongPress == null
              ? null
              : (d) => onLongPress!(),
          child: InkWell(
            excludeFromSemantics: true,
            onTap: isInvite ? onInviteInfo : onTap,
            onLongPress: onLongPress == null ? null : onLongPressWithHaptics,
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: 16,
                vertical: compact ? 4 : 10,
              ),
              child: Row(
                children: [
                  Tooltip(
                    message: l10n.chatListOpenChatTooltip,
                    // Hover-only: the row's own node carries the real label,
                    // and a semantics tooltip here is a tappable node named
                    // only by its tooltip.
                    excludeFromSemantics: true,
                    child: Stack(
                      clipBehavior: Clip.none,
                      children: [
                        room.avatarUrl != null
                            ? BCAvatar(
                                radius: 24,
                                avatarUrl: room.avatarUrl,
                                name: displayName,
                                resolveMxc: _backend.resolveMxc,
                              )
                            : CircleAvatar(
                                radius: 24,
                                child: Icon(
                                  room.isDirectChat
                                      ? Icons.person
                                      : Icons.group,
                                  size: 20,
                                ),
                              ),
                        // REQ-MISC-003 (FC #784, "Allow disabling user status
                        // segment in chat list"): only a direct chat has a
                        // single "other person" whose presence makes sense to
                        // show here — same local-cache-only presence signal
                        // (REQ-CHAT-060) already shown on the sender avatar in
                        // the timeline, one level up on the chat-list row.
                        if (room.isDirectChat &&
                            AppState().boolOf(SettingKeys.showOnlineStatusInChatList) &&
                            presenceColor(presence, BCPalette.of(context)) != null)
                          Positioned(
                            bottom: -1,
                            right: -1,
                            child: Tooltip(
                              message: presenceLabel(presence, l10n),
                              child: Container(
                                width: 10,
                                height: 10,
                                decoration: BoxDecoration(
                                  color: presenceColor(presence, BCPalette.of(context)),
                                  shape: BoxShape.circle,
                                  border: Border.all(
                                    color: theme.colorScheme.surface,
                                    width: 1.5,
                                  ),
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            // Expanded, not Flexible, and with no Spacer beside
                            // it. Both were flex:1, so the free width was split
                            // between them — and the timestamp after them was
                            // pinned to only its share, which is why its right
                            // edge moved with the width of the room name instead
                            // of standing on one line. One flex child absorbs
                            // everything; the timestamp then sits at the row's edge
                            // in every row.
                            Expanded(
                              child: withTooltipBoundary(Tooltip(
                                message: displayName,
                                // Hover-only (full name when ellipsized): the
                                // row's node already announces the name.
                                excludeFromSemantics: true,
                                // REQ-THEME-037: the row's own node now carries
                                // the name, so the name inside it would announce
                                // twice. Only the name text is dropped from the
                                // tree — badges, timestamp and everything else in
                                // the row keep their own semantics.
                                child: ExcludeSemantics(
                                  child:
                                      highlight != null && highlight!.isNotEmpty
                                      ? Text.rich(
                                          TextSpan(
                                            children: _highlightedName(
                                              displayName,
                                              highlight!,
                                            ),
                                          ),
                                          key: ChatlistKeys.roomName,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontWeight: hasUnread
                                                ? FontWeight.w600
                                                : FontWeight.normal,
                                            fontSize: 16,
                                          ),
                                        )
                                      : Text(
                                          displayName,
                                          key: ChatlistKeys.roomName,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontWeight: hasUnread
                                                ? FontWeight.w600
                                                : FontWeight.normal,
                                            fontSize: 16,
                                          ),
                                        ),
                                ),
                              )),
                            ),
                            if (disambiguator != null)
                              withSemanticsId(ChatlistIds.chatListItemDisambiguator, Padding(
                                key: ChatlistKeys.chatListItemDisambiguator,
                                // Right padding too: unlike the badges after it the
                                // tag is the last thing before the timestamp, and
                                // without it the two ran together
                                // (`!hub-barechat10:46 AM`).
                                padding: const EdgeInsets.only(
                                  left: 6,
                                  right: 6,
                                ),
                                child: ConstrainedBox(
                                  constraints: const BoxConstraints(
                                    maxWidth: 140,
                                  ),
                                  // The row's own label already says it (see
                                  // `label:` above): out of the tree here, or it
                                  // would be announced twice.
                                  child: ExcludeSemantics(
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 6,
                                        vertical: 1,
                                      ),
                                      decoration: BoxDecoration(
                                        color: theme
                                            .colorScheme
                                            .surfaceContainerHigh,
                                        borderRadius: BorderRadius.circular(8),
                                      ),
                                      child: Text(
                                        disambiguator!,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 10,
                                          color: theme
                                              .colorScheme
                                              .onSurfaceVariant,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              )),
                            if (room.isSpace)
                              Padding(
                                padding: const EdgeInsets.only(left: 6),
                                child: Tooltip(
                                  message: l10n.chatListPartOfSpaceTooltip,
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 6,
                                      vertical: 1,
                                    ),
                                    decoration: BoxDecoration(
                                      color: theme
                                          .colorScheme
                                          .surfaceContainerHigh,
                                      borderRadius: BorderRadius.circular(8),
                                    ),
                                    child: Text(
                                      l10n.space,
                                      style: TextStyle(
                                        fontSize: 10,
                                        color:
                                            theme.colorScheme.onSurfaceVariant,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            if (folder != null && folder!.isNotEmpty)
                              Padding(
                                padding: const EdgeInsets.only(left: 6),
                                child: Tooltip(
                                  message: (maybeL10n(context)?.chatListItemInFolder(folder!) ?? 'In folder "$folder"'),
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 6,
                                      vertical: 1,
                                    ),
                                    decoration: BoxDecoration(
                                      color:
                                          theme.colorScheme.tertiaryContainer,
                                      borderRadius: BorderRadius.circular(8),
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(
                                          Icons.folder,
                                          size: 10,
                                          color: theme
                                              .colorScheme
                                              .onTertiaryContainer,
                                        ),
                                        const SizedBox(width: 2),
                                        Text(
                                          folder!,
                                          style: TextStyle(
                                            fontSize: 10,
                                            color: theme
                                                .colorScheme
                                                .onTertiaryContainer,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            if (room.joinRule == 'restricted' ||
                                room.joinRule == 'knock_restricted')
                              Padding(
                                padding: const EdgeInsets.only(left: 6),
                                child: Tooltip(
                                  message: l10n.requiresSpaceMembershipTooltip,
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 6,
                                      vertical: 1,
                                    ),
                                    decoration: BoxDecoration(
                                      color:
                                          theme.colorScheme.secondaryContainer,
                                      borderRadius: BorderRadius.circular(8),
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(
                                          Icons.shield_outlined,
                                          size: 10,
                                          color: theme
                                              .colorScheme
                                              .onSecondaryContainer,
                                        ),
                                        const SizedBox(width: 2),
                                        Text(
                                          l10n.chatListRestrictedBadge,
                                          style: TextStyle(
                                            fontSize: 10,
                                            color: theme
                                                .colorScheme
                                                .onSecondaryContainer,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            if (room.isDirectChat)
                              const Padding(
                                padding: EdgeInsets.only(left: 6),
                                child: Text(
                                  '1:1',
                                  style: TextStyle(
                                    fontSize: 10,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            if (room.isEncrypted)
                              Padding(
                                padding: const EdgeInsets.only(right: 4),
                                // REQ-PLAT-025: every sibling badge in this row
                                // (Favourite, Direct message, Muted, Restricted,
                                // Invite, Mentioned) has a Tooltip — this one
                                // didn't, leaving VoiceOver with no way to
                                // announce that the room is encrypted.
                                child: Tooltip(
                                  message: l10n.encrypted,
                                  child: Icon(
                                    Icons.lock_outline,
                                    size: 14,
                                    color: theme.colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              ),
                            if (room.isFavourite)
                              Padding(
                                padding: const EdgeInsets.only(right: 4),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Tooltip(
                                      message: l10n.chatListFavouriteTooltip,
                                      child: Icon(
                                        Icons.star,
                                        size: 14,
                                        color: BCPalette.of(context).amberHi,
                                      ),
                                    ),
                                    const SizedBox(width: 2),
                                    Text(
                                      l10n.chatListFavouriteTooltip,
                                      style: TextStyle(
                                        fontSize: 10,
                                        color:
                                            theme.colorScheme.onSurfaceVariant,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            if (isInvite)
                              Padding(
                                padding: const EdgeInsets.only(left: 6),
                                child: Tooltip(
                                  message: l10n.chatListPendingInvitesTooltip,
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 6,
                                      vertical: 1,
                                    ),
                                    decoration: BoxDecoration(
                                      color: theme.colorScheme.tertiary,
                                      borderRadius: BorderRadius.circular(8),
                                    ),
                                    child: Text(
                                      l10n.chatListInviteBadge.toUpperCase(),
                                      style: TextStyle(
                                        fontSize: 10,
                                        color: theme.colorScheme.onTertiary,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            if (isKnock) // FC #152: show knocking state
                              Padding(
                                padding: const EdgeInsets.only(left: 6),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 1,
                                  ),
                                  decoration: BoxDecoration(
                                    color: theme.colorScheme.secondaryContainer,
                                    borderRadius: BorderRadius.circular(8),
                                  ),
                                  child: Text(
                                    l10n.chatListPendingBadge,
                                    style: TextStyle(
                                      fontSize: 10,
                                      color: theme
                                          .colorScheme
                                          .onSecondaryContainer,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              ),
                            if (room.isDirectChat) ...[
                              const SizedBox(width: 6),
                              Tooltip(
                                message: l10n.chatViewDirectMessage,
                                child: const Icon(
                                  Icons.person_outline,
                                  size: 14,
                                ),
                              ),
                            ],
                            if (room.isMuted) ...[
                              const SizedBox(width: 6),
                              Tooltip(
                                message: l10n.chatListMutedTooltip,
                                child: Icon(
                                  Icons.notifications_off,
                                  size: 14,
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                              ),
                              const SizedBox(width: 2),
                              Text(
                                l10n.chatListMutedBadge,
                                style: TextStyle(
                                  fontSize: 10,
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ],
                            // REQ-ROOM-030/REQ-FIND-009: same badge pattern as
                            // isMuted above — visible mainly from the dedicated
                            // "Archived" filter/search results, since every
                            // other filter already hides an archived room.
                            if (room.isArchived) ...[
                              const SizedBox(width: 6),
                              Tooltip(
                                message: l10n.chatListArchivedTooltip,
                                child: Icon(
                                  Icons.archive_outlined,
                                  size: 14,
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                              ),
                              const SizedBox(width: 2),
                              Text(
                                l10n.chatListArchivedBadge,
                                style: TextStyle(
                                  fontSize: 10,
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ],
                            if (mention) ...[
                              const SizedBox(width: 6),
                              Tooltip(
                                message: l10n.chatListMentionedTooltip,
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 1,
                                  ),
                                  decoration: BoxDecoration(
                                    color: BCPalette.of(context).acc.withValues(alpha: 0.15),
                                    borderRadius: BorderRadius.circular(8),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        Icons.alternate_email,
                                        size: 12,
                                        color: BCPalette.of(context).acc,
                                      ),
                                      const SizedBox(width: 2),
                                      Text(
                                        l10n.mention,
                                        style: TextStyle(
                                          fontSize: 10,
                                          fontWeight: FontWeight.w600,
                                          color: BCPalette.of(context).acc,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ],
                            if (lastEvent != null &&
                                lastEvent.originServerTs > 0)
                              Tooltip(
                                message: l10n.chatListLastActivityTimeTooltip,
                                child: Text(
                                  // REQ-L10N-003/REQ-SMALL-003: locale-aware
                                  // instead of a hardcoded 24h clock.
                                  formatTimestamp(
                                    lastEvent.originServerTs,
                                    Localizations.localeOf(context),
                                  ),
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: theme.colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        if (isInvite)
                          Row(
                            children: [
                              if (onAccept != null)
                                Semantics(
                                  // The row is ONE explicit node and its
                                  // action opens the invite info: a wrapper
                                  // without a container of its own merges
                                  // into the row (or the badge beside it),
                                  // and the merged node comes before this
                                  // button with the accept name on it. The
                                  // accept name then belongs to a node whose
                                  // tap is not accept. Own node, and the
                                  // button's node is dropped, so the row's
                                  // tree has exactly one accept button.
                                  container: true,
                                  button: true,
                                  label: l10n.accept,
                                  excludeSemantics: true,
                                  onTap: onAccept,
                                  child: SizedBox(
                                    height: 28,
                                    child: FilledButton.tonal(
                                      onPressed: onAccept,
                                      style: FilledButton.styleFrom(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 12,
                                        ),
                                      ),
                                      child: Text(
                                        l10n.accept,
                                        style: const TextStyle(fontSize: 12),
                                      ),
                                    ),
                                  ),
                                ),
                              if (onDecline != null) const SizedBox(width: 8),
                              if (onDecline != null)
                                SizedBox(
                                  height: 28,
                                  child: OutlinedButton(
                                    onPressed: onDecline,
                                    style: OutlinedButton.styleFrom(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 12,
                                      ),
                                    ),
                                    child: Text(
                                      l10n.decline,
                                      style: const TextStyle(fontSize: 12),
                                    ),
                                  ),
                                ),
                            ],
                          )
                        else
                          Row(
                            children: [
                              if (mediaIcon != null)
                                Padding(
                                  padding: const EdgeInsets.only(right: 4),
                                  child: Icon(
                                    mediaIcon,
                                    size: 13,
                                    color: theme.colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              if (room.isMuted)
                                Padding(
                                  padding: const EdgeInsets.only(right: 4),
                                  child: Tooltip(
                                    message: l10n.chatListMutedTooltip,
                                    child: Icon(
                                      Icons.notifications_off,
                                      size: 12,
                                      color: BCPalette.of(context).slate,
                                    ),
                                  ),
                                ),
                              if (room.typingUserIds.isNotEmpty)
                                Padding(
                                  padding: const EdgeInsets.only(right: 2),
                                  child: Tooltip(
                                    message: l10n.chatListSomeoneTypingTooltip,
                                    child: Text(
                                      '⋯',
                                      style: TextStyle(
                                        fontSize: 14,
                                        fontWeight: FontWeight.w700,
                                        color: theme.colorScheme.primary,
                                      ),
                                    ),
                                  ),
                                ),
                              Flexible(
                                child: Semantics(
                                  container: true,
                                  explicitChildNodes: true,
                                  identifier: ChatlistIds.roomPreview,
                                  child: Text(
                                  previewText,
                                  key: ChatlistKeys.roomPreview,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 14,
                                    color: theme.colorScheme.onSurfaceVariant,
                                  ),
                                ),
                                ),
                              ),
                              if (effectiveNotificationCount > 0) ...[
                                Padding(
                                  padding: const EdgeInsets.only(left: 8),
                                  child: Tooltip(
                                    message: notificationCountOverride != null
                                        ? (maybeL10n(context)?.chatListUnreadInSpaceTooltip ?? 'Includes unread messages from rooms in this space')
                                        : (maybeL10n(context)?.chatListUnreadMessagesTooltip ?? 'Unread messages'),
                                    child: Text(
                                      effectiveNotificationCount == 1
                                          ? (maybeL10n(context)?.chatListUnreadCount(1) ?? '1 unread')
                                          : (maybeL10n(context)?.chatListUnreadCount(effectiveNotificationCount) ?? '$effectiveNotificationCount unread'),
                                      style: TextStyle(
                                        fontSize: 11,
                                        color:
                                            theme.colorScheme.onSurfaceVariant,
                                      ),
                                    ),
                                  ),
                                ),
                                Padding(
                                  padding: const EdgeInsets.only(left: 4),
                                  child: _UnreadBadge(
                                    count: effectiveNotificationCount,
                                    highlight: room.highlightCount > 0,
                                  ),
                                ),
                              ],
                              if (manuallyUnread &&
                                  effectiveNotificationCount == 0)
                                Padding(
                                  padding: const EdgeInsets.only(left: 8),
                                  // REQ-PLAT-025: unlike the count badge above
                                  // (_UnreadBadge, which has its own Tooltip),
                                  // this dot carried no label at all — a
                                  // VoiceOver user had no way to learn this
                                  // room was manually marked unread.
                                  child: Tooltip(
                                    message: l10n.chatListMarkedUnreadTooltip,
                                    child: Container(
                                      width: 8,
                                      height: 8,
                                      decoration: BoxDecoration(
                                        color: theme.colorScheme.primary,
                                        shape: BoxShape.circle,
                                      ),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  List<TextSpan> _highlightedName(String name, String query) {
    final lowerName = name.toLowerCase();
    final lowerQuery = query.toLowerCase();
    if (lowerQuery.isEmpty || !lowerName.contains(lowerQuery)) {
      return [TextSpan(text: name)];
    }
    final spans = <TextSpan>[];
    var start = 0;
    while (true) {
      final index = lowerName.indexOf(lowerQuery, start);
      if (index == -1) break;
      if (index > start) {
        spans.add(TextSpan(text: name.substring(start, index)));
      }
      spans.add(
        TextSpan(
          text: name.substring(index, index + query.length),
          style: const TextStyle(
            fontWeight: FontWeight.bold,
            decoration: TextDecoration.underline,
          ),
        ),
      );
      start = index + query.length;
    }
    if (start < name.length) {
      spans.add(TextSpan(text: name.substring(start)));
    }
    return spans;
  }
}

class _UnreadBadge extends StatelessWidget {
  final int count;
  final bool highlight;
  const _UnreadBadge({required this.count, this.highlight = false});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final label = count == 1 ? '1 unread message' : '$count unread messages';
    // REQ-THEME-022: on a large desktop monitor (the same `isColumnMode`
    // width signal themes.dart already uses to grow the AppBar for wide
    // layouts, lib/config/themes.dart:22-23,115), a fixed 12px badge reads
    // disproportionately small — scale it up modestly there. Mobile/narrow
    // layouts (isColumnMode false) are completely unaffected: same 12px/6,2
    // as before.
    final wide = FluffyThemes.isColumnMode(context);
    return Tooltip(
      message: label,
      child: Container(
        padding: EdgeInsets.symmetric(
          horizontal: wide ? 8 : 6,
          vertical: wide ? 3 : 2,
        ),
        decoration: BoxDecoration(
          color: highlight
              ? theme.colorScheme.error
              : theme.colorScheme.primary,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Text(
          count > 99 ? '99+' : count.toString(),
          style: TextStyle(
            color: theme.colorScheme.onPrimary,
            fontSize: wide ? 14 : 12,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }
}
