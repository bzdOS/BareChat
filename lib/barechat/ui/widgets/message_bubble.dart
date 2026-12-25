// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_MESSAGE_BUBBLE

import 'package:barechat/barechat/ui/widgets/bubble/service_line.dart';
import 'package:barechat/barechat/ui/widgets/bubble/footer_column.dart';
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/ui/widgets/bubble_shape.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/features/long_press_timeout.dart';
import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:barechat/barechat/generated/settings.g.dart';
import 'package:barechat/barechat/ui/utils.dart';
import 'package:barechat/barechat/ui/widgets/bc_long_press.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/gestures.dart' show kLongPressTimeout;
import 'package:flutter/material.dart';
// Prefixed: intl exports its own TextDirection, which would otherwise
// collide with dart:ui/material's TextDirection (already used unqualified
// throughout this file for RTL/LTR text rendering).
import 'package:barechat/barechat/ui/widgets/bubble/body.dart';
import 'package:barechat/barechat/ui/widgets/bubble/body_style.dart';
import 'package:barechat/barechat/ui/widgets/bubble/context_menu.dart';
import 'package:barechat/barechat/ui/widgets/bubble/facts.dart';
import 'package:barechat/barechat/ui/widgets/bubble/file_parts.dart';
import 'package:barechat/barechat/ui/widgets/bubble/footer.dart';
import 'package:barechat/barechat/ui/widgets/bubble/format.dart';
import 'package:barechat/barechat/ui/widgets/bubble/gestures.dart';
import 'package:barechat/barechat/ui/widgets/bubble/image_parts.dart';
import 'package:barechat/barechat/ui/widgets/bubble/inputs.dart';
import 'package:barechat/barechat/ui/widgets/bubble/link_previews.dart';
import 'package:barechat/barechat/ui/widgets/bubble/menu_sheet.dart';
import 'package:barechat/barechat/ui/widgets/bubble/reactions.dart';
import 'package:barechat/barechat/ui/widgets/bubble/sender.dart';
import 'package:barechat/barechat/ui/widgets/bubble/text_spans.dart';
import 'package:barechat/barechat/ui/widgets/bubble/thread_summary.dart';
import 'package:barechat/barechat/ui/widgets/bubble/time_hit.dart';
import 'package:barechat/barechat/ui/widgets/bubble/video_parts.dart';
import 'package:barechat/barechat/ui/widgets/bubble/video_platform.dart';
import 'package:barechat/barechat/ui/widgets/bubble/wrappers.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';

export 'package:barechat/barechat/ui/widgets/bubble/permalink.dart';
export 'package:barechat/barechat/ui/widgets/bubble/audio_player.dart' show AudioSeekTimeoutException;
export 'package:barechat/barechat/ui/widgets/bubble/read_marker.dart';
export 'package:barechat/barechat/ui/widgets/bubble/edit_history.dart';

class BCMessageBubble extends BCMessageBubbleInputs {
  const BCMessageBubble({
    super.key,
    required super.event,
    required super.roomId,
    required super.outgoing,
    super.autoLoadImage = true,
    super.showCaptions = true,
    super.grouped = false,
    super.senderAvatarUrl,
    super.senderDisplayName,
    super.memberNames = const {},
    super.senderPresence,
    required super.reactions,
    super.isImage = false,
    super.imageUrl,
    super.imageFile,
    super.ogDataList = const [],
    required super.onReact,
    required super.onDelete,
    super.onHideForMe,
    super.onReply,
    super.onReplyPrivate,
    super.onEdit,
    super.onTranslate,
    super.onForward,
    super.onMessageTap,
    super.onHoverSelect,
    super.onSelectableTap,
    super.onRetry,
    super.onCancelUpload,
    super.onReport,
    super.onViewProfile,
    super.searchHighlight,
    super.onPollVote,
    super.selected = false,
    super.lookupEvent,
    super.onReplyTap,
    super.onJumpToEvent,
    super.stickerMaxExtent,
    super.onPin,
    super.onOpenThread,
    super.onStartSelection,
    super.threadReplyCount = 0,
    super.threadLastReply,
    super.threadUnreadCount = 0,
    super.threadLastReplySenderName,
    required super.resolveMxc,
    super.isNew = false,
    super.encrypted = false,
    super.notEncrypted = false,
    super.deliveryState = BCDeliveryState.sent,
    super.highlighted = false,
    super.canRedactOthers = false,
    super.isPinned = false,
    super.isDirectRoom = false,
    super.customEmoji = const {},
  });

  @override
  Widget build(BuildContext context) {
    if (event.isServiceEvent) return BCServiceLine(event: event);
    if (!outgoing) return _buildBubble(context);
    // Design system 0.9: an outgoing bubble is filled with the soft accent,
    // so everything inside that used to be drawn in `onPrimary` (white on the
    // solid accent) is drawn in the design's ink instead.
    final base = Theme.of(context);
    return Theme(
      data: base.copyWith(
        colorScheme: base.colorScheme.copyWith(
          onPrimary: BCPalette.of(context).ink,
        ),
      ),
      child: Builder(builder: _buildBubble),
    );
  }
  Widget _buildBubble(BuildContext context) {
    final theme = Theme.of(context);
    final time = event.timestamp;
    // REQ-L10N-003/REQ-SMALL-003: the current locale, used below so
    // absolute timestamps go through intl's DateFormat (locale-correct
    // month names, day/month order, 12h/24h clock convention) instead of a
    // single hardcoded English format. `l10n` drives the relative-time/
    // "Today"/"Yesterday" *wording* below, a separate concern from
    // `locale`'s date/time *formatting*. Deliberately the nullable
    // `Localizations.of<L10n>` lookup, NOT `L10n.of(context)`: this
    // generated `L10n` class uses deferred loading (l10n.yaml's
    // `use-deferred-loading: true`, shared by every locale including
    // English — see lib/l10n/l10n.dart's `deferred as` imports), so on a
    // freshly-mounted widget tree the delegate hasn't resolved yet on the
    // very first frame; `L10n.of` force-unwraps and would throw exactly
    // then. `discordStyleTimestamp` below fall back to the
    // same hardcoded English literals this code always used whenever
    // `l10n` is null (no delegate registered at all, e.g. most of this
    // file's own widget tests — or one registered but not yet resolved),
    // so nothing here regresses; once a real `L10n.localizationsDelegates`
    // resolves (as it already does app-wide in production, and as the
    // REQ-L10N-003/REQ-SMALL-003 locale-aware tests below explicitly wait
    // for via `pumpAndSettle`), the real translated wording takes over.
    final locale = Localizations.localeOf(context);
    final l10n = Localizations.of<L10n>(context, L10n);
    // REQ-CHAT-045: 'discordTimestamps' switches the per-message timestamp
    // from the default relative style ('2m ago') to an absolute
    // 'Today at 3:45 PM' / 'MM/DD/YYYY 3:45 PM' style, per the user's
    // preferred format setting.
    final timeStr = time == null
        ? ''
        : AppState().boolOf(SettingKeys.discordTimestamps)
        ? discordStyleTimestamp(time, l10n, locale)
        : clockTime(time, locale);
    final fullTs = DateTime.fromMillisecondsSinceEpoch(
      event.originServerTs,
    ).toLocal();
    // REQ-CHAT-027 (FC #1590): "Always show timestamps" — true by default
    // (matches the always-visible behavior every install already had
    // before this setting existed), so turning it off is what actually
    // changes anything. When off, the short timeStr label below is hidden
    // (via Opacity, not removed — see its use for why) until revealed by
    // the very same Tooltip's hover/long-press, matching "not just on
    // hover" read the other way around: OFF really does mean "only on
    // hover" now, instead of doing nothing at all like before this fix.
    final alwaysShowTimestamp = AppState().boolOf(SettingKeys.showTimestamps);
    final editedSuffix = event.isEdited ? ' (edited)' : '';
    final editTimeTooltip = editTimeTooltipFor(locale);
    // REQ-E2EE-010: null unless this message carries a (client-side-only)
    // self-destruct timer — see BCEvent.selfDestructContentKey.
    final selfDestructAt = event.selfDestructAt;
    final hasFormatted =
        event.formattedBody != null && event.formattedBody!.isNotEmpty;
    final displayBody = hasFormatted
        ? stripHtml(event.formattedBody!)
        : event.body ?? '';
    final displaySpans = hasFormatted
        ? parseHtmlToSpans(event.formattedBody!)
        : null;
    final searchMatches = searchHighlight != null && searchHighlight!.isNotEmpty
        ? countOccurrences(displayBody, searchHighlight!)
        : 0;
    final onlyEmoji = isOnlyEmoji(displayBody);
    final linkPreviewsOn = AppState().boolOf(SettingKeys.linkPreviews);
    // REQ-CHAT-056: every http(s) link in the body, paired with its fetched
    // OGData when available (null while still loading/failed — same
    // "don't show a card until we actually have something" behavior the
    // single-link version had). previewUrl/ogData keep their old singular
    // meaning (the first link) for the linkPreviews-off collapsed-hint path
    // below, which still only ever shows one link's hint.
    final previewUrls = allUrls(displayBody);
    final previewPairs = previewUrls
        .map(
          (u) => (url: u, og: ogDataList.where((o) => o.url == u).firstOrNull),
        )
        .toList();
    final previewUrl = previewUrls.firstOrNull;
    final ogData = ogDataList.firstOrNull;
    final hasSpoilers = displayBody.contains('||');
    final radius = bubbleRadius();
    final color = outgoing
        ? theme.colorScheme.onSurfaceVariant
        : senderColor(event.senderId, BCPalette.of(context));
    // REQ-CHAT-038 (issue #2116): a DM's own header already identifies who
    // you're talking to, so the "via <bridge>" tag on every single message
    // is just noise there — only shown outside direct chats.
    final bridgeName = isDirectRoom ? null : bridgeNameOf(event);
    final fileMeta = fileMetaOf(event);
    final fileExt = extBadge(event.body);
    final mimeType = fileMimeType(event);
    final sizeInfo = event.content?['info']?['size'];
    final fileSizeText = sizeInfo is num ? formatSize(sizeInfo) : '';
    final fileIconColor =
        fileTypeColor(mimeType, event.body ?? '', BCPalette.of(context)) ??
        (outgoing ? theme.colorScheme.onPrimary : theme.colorScheme.primary);
    final isMediaFile = fileTypeColor(mimeType, event.body ?? '', BCPalette.of(context)) != null;
    final imageCount = imageCountOf(event);
    final imageContent = imageContentFor(context, l10n: l10n, displayBody: displayBody, mimeType: mimeType, imageCount: imageCount);
    final videoContent = videoContentFor(context);

    // The sender's avatar sits BESIDE the bubble (first message of a run).
    final avatarWidget = senderAvatar(context, theme: theme, l10n: l10n);

    final bubble = Padding(
      padding: EdgeInsets.symmetric(
        horizontal: BCTokens.space6,
        vertical: grouped ? 0 : 1,
      ), // FC #241
      child: Column(
        crossAxisAlignment: outgoing
            ? CrossAxisAlignment.end
            : CrossAxisAlignment.start,
        children: [
          if (!grouped && !outgoing)
            senderHeader(context, theme: theme, l10n: l10n, color: color, bridgeName: bridgeName),
          // REQ-CHAT-017: a deliberate left swipe opens the reply composer,
          // with a growing reply icon + the bubble sliding along as visual
          // feedback during the drag. Disabled during selection mode (when
          // onMessageTap is set) so it can't fight the tap-to-select gesture.
          SwipeToReplyGesture(
            onReply: onMessageTap == null ? onReply : null,
            child: BCLongPress(
              // REQ-PLAT-020: this is the canonical "long-press a message"
              // gesture — honors the system-configured long-press delay
              // (Android) and gates haptic feedback on the app's own toggle
              // (iPhone), instead of a hardcoded duration/always-vibrate.
              // One measured deviation: the SelectionArea wrapping the
              // message body joins the gesture arena deeper, so at an
              // equal wait its long-press-to-select recognizer wins and
              // the menu never opens (the failing delete runs hold no
              // menu nodes once the press lands on the body text). The
              // wait is capped just under Flutter's own kLongPressTimeout
              // — the arena win this depth can actually take; the system
              // delay is still honored whenever it is the shorter one.
              longPressDuration:
                  SystemLongPress.duration < kLongPressTimeout
                  ? SystemLongPress.duration
                  : kLongPressTimeout - const Duration(milliseconds: 1),
              //
              // REQ-THEME-037: this whole-bubble gesture region is its own,
              // separate SemanticsNode (BCLongPress's own Semantics wrapper,
              // not merged with the message content below it) and until now
              // carried no label at all — mirrors the exact three states the
              // onTap/onLongPress wiring below already distinguishes, so the
              // label always matches what activating this node actually does.
              semanticLabel: onMessageTap != null
                  ? (selected
                        ? (l10n?.chatViewDeselectMessageTooltip ??
                              'Deselect this message')
                        : (l10n?.chatViewSelectMessageTooltip ??
                              'Select this message'))
                  : (outgoing && event.status == BCEventStatus.error
                        ? (l10n?.chatViewNotSentTapToRetry ??
                              'Not sent — tap to retry')
                        // A text bubble has no label of its own: the message
                        // text and the sent/received line merge into this
                        // node, so it is named by what the message says. An
                        // image or sticker bubble does not merge, because its
                        // picture and its time line are actionable children
                        // that stay separate nodes; its node is named by the
                        // caption/file name instead. Never by the action,
                        // which would be read first, ahead of the content.
                        : ((isImage && (event.body?.trim().isNotEmpty ?? false))
                              ? event.body!.trim()
                              : null)),
              // Long-press / secondary-tap open the message menu from this
              // node; Ctrl+M reaches the same menu from a keyboard only. The
              // action is announced after the content, as a hint.
              semanticHint:
                  onMessageTap == null &&
                      !(outgoing && event.status == BCEventStatus.error)
                  ? (l10n?.chatViewMessageOptionsLabel ?? 'Message options')
                  : null,
              onTap: outgoing && event.status == BCEventStatus.error
                  ? (onRetry ?? onMessageTap)
                  : onMessageTap,
              onLongPress: onMessageTap != null
                  ? null
                  : () => showActionSheet(context),
              onSecondaryTapDown: onMessageTap != null
                  ? null
                  : (d) => showContextMenuAt(context, d.globalPosition),
              // FC #3314: double-tap to react (still the default). REQ-CHAT-042:
              // when the opt-in "Double-tap to edit instead of react" setting is
              // on, double-tap instead triggers the same Edit entry point the
              // long-press menu's own outgoing-only Edit item calls
              // (onEdit — see showActionSheet/showContextMenuAt above) — kept outgoing-only
              // here too, since editing someone else's message was never
              // offered in the menu either; double-tapping an incoming message
              // still just reacts even with the setting on.
              onDoubleTap: () {
                if (AppState().boolOf(SettingKeys.doubleTapToEdit) &&
                    outgoing &&
                    onEdit != null) {
                  onEdit!.call();
                } else {
                  toggleReaction(context, '👍');
                }
              },
              child: Opacity(
                opacity: outgoing && event.status == BCEventStatus.sending
                    ? 0.7
                    : 1.0,
                // REQ-CHAT-033: reveal a hover checkbox (desktop/mouse only —
                // see HoverSelectRegion) so a message can be selected without
                // first activating selection mode globally via the toolbar
                // toggle/keyboard shortcut. Only offered when not already in
                // selection mode (onMessageTap is how that's expressed here —
                // see BCMessageBubble.onMessageTap's use in chat_view.dart)
                // and when the caller actually wired one up.
                child: HoverSelectRegion(
                  onHoverSelect: onMessageTap == null ? onHoverSelect : null,
                  child: Stack(
                    clipBehavior: Clip.none,
                    children: [
                      Container(
                        // Drawn over the bubble, not around its content: the
                        // mark of a send under way takes no room, so delivery
                        // does not move anything.
                        foregroundDecoration: selected
                            ? BoxDecoration(
                                border: Border.all(
                                  color: theme.colorScheme.primary,
                                  width: 2,
                                ),
                                borderRadius: BorderRadius.circular(radius),
                              )
                            : outgoing && event.status == BCEventStatus.sending
                            ? BoxDecoration(
                                border: Border.all(
                                  color: theme.colorScheme.onPrimary.withValues(
                                    alpha: 0.5,
                                  ),
                                  width: 1,
                                ),
                                borderRadius: bubbleCorners(radius: radius),
                              )
                            : null,
                        constraints: BoxConstraints(
                          maxWidth: bubbleMaxWidth(context),
                        ),
                        padding: EdgeInsets.only(
                          left: isImage
                              ? 2
                              : (AppState().boolOf(SettingKeys.compactMode) ? 6 : 12),
                          right: isImage
                              ? 2
                              : (AppState().boolOf(SettingKeys.compactMode) ? 6 : 12),
                          top:
                              (isImage
                                  ? 2
                                  : (AppState().boolOf(SettingKeys.compactMode)
                                        ? 6
                                        : 12)) +
                              (onlyEmoji ? 4 : 0),
                          bottom:
                              (isImage
                                  ? 2
                                  : (AppState().boolOf(SettingKeys.compactMode)
                                        ? 6
                                        : 12)) +
                              (onlyEmoji ? 4 : 0),
                        ),
                        decoration: BoxDecoration(
                          // B5: media bubbles keep the standard fill instead
                          // of the old transparent background — a caption
                          // (filename/dimensions) and the timestamp footer
                          // under an image need a visible bubble surface to
                          // sit inside; transparent left them reading as
                          // text glued outside the bubble.
                          color: outgoing
                              ? (isUnsupported
                                    ? theme.colorScheme.surfaceContainerHighest
                                    : bubbleFill(BCPalette.of(context), outgoing: true))
                              : highlighted
                              ? theme.colorScheme.primary.withValues(
                                  alpha: 0.18,
                                )
                              : bubbleFill(BCPalette.of(context), outgoing: false),
                          borderRadius: bubbleCorners(radius: radius),
                          border: isNew
                              ? Border(
                                  bottom: BorderSide(
                                    color: theme.colorScheme.primary,
                                    width: 2,
                                  ),
                                )
                              : bubbleOutline(
                                  BCPalette.of(context),
                                  outgoing: outgoing,
                                ),
                          boxShadow: bubbleShadow,
                        ),
                        child: TimeHitSurface(child: SelectionArea(
                          // The app's own message panel handles right-click and
                          // long-press; on desktop the stock selection menu
                          // ("Select all") would open on top of it.
                          contextMenuBuilder: (ctx, state) => isDesktop
                              ? const SizedBox.shrink()
                              : AdaptiveTextSelectionToolbar.selectableRegion(
                                  selectableRegionState: state,
                                ),
                          child: constrainedBubble(
                            child: FooterColumn(
                              body: Column(
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  ...messageBody(context, theme: theme, l10n: l10n, hasFormatted: hasFormatted, displayBody: displayBody, displaySpans: displaySpans, searchMatches: searchMatches, onlyEmoji: onlyEmoji, hasSpoilers: hasSpoilers, fileMeta: fileMeta, fileExt: fileExt, mimeType: mimeType, fileSizeText: fileSizeText, fileIconColor: fileIconColor, isMediaFile: isMediaFile, imageContent: imageContent, videoContent: videoContent),
                                  ...reactionsSection(context, theme: theme),
                                  ...threadSection(theme: theme, locale: locale, l10n: l10n),
                                ],
                              ),
                              footer: isRedacted
                                  ? null
                                  : messageFooter(context, theme: theme, locale: locale, l10n: l10n, timeStr: timeStr, fullTs: fullTs, alwaysShowTimestamp: alwaysShowTimestamp, editedSuffix: editedSuffix, editTimeTooltip: editTimeTooltip, selfDestructAt: selfDestructAt, onlyEmoji: onlyEmoji),
                            ),
                          ),
                        )),
                      ),
                      if (selected)
                        Positioned(
                          top: -5,
                          right: -5,
                          child: Container(
                            decoration: BoxDecoration(
                              color: theme.colorScheme.surface,
                              shape: BoxShape.circle,
                              boxShadow: [
                                BoxShadow(
                                  // Fixed on purpose: a neutral black drop shadow.
                                  color: BCTokens.dark.scrim.withValues(
                                    alpha: 38 / 255,
                                  ),
                                  blurRadius: 3,
                                ),
                              ],
                            ),
                            padding: const EdgeInsets.all(BCTokens.space2),
                            child: BCIcon(
                              BCIcons.checkCircle,
                              size: 14,
                              color: theme.colorScheme.primary,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          ...linkPreviewSection(theme: theme, l10n: l10n, linkPreviewsOn: linkPreviewsOn, previewPairs: previewPairs, previewUrl: previewUrl, ogData: ogData),
        ],
      ),
    );

    return wrapRow(context, l10n: l10n, searchMatches: searchMatches, avatarWidget: avatarWidget, bubble: bubble);
  }


  /// The countdown text of a self-destruct timer.
  static String selfDestructCountdownLabel(DateTime expiresAt, DateTime now) =>
      selfDestructLabel(expiresAt, now);

  /// Whether this platform plays video inside the app.
  static bool get inAppVideoSupported => inAppVideoAvailable;

  /// REQ-MEDIA-009: a WebM video that the Apple backend cannot play.
  @visibleForTesting
  static bool shouldFallbackForWebm(bool appleBackend, BCEvent event) =>
      webmNeedsFallback(appleBackend, event);
}
