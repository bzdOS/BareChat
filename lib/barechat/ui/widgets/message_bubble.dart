// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_MESSAGE_BUBBLE
/// purpose: Message bubble widget with reactions, status, read marker, and context menu.
/// Extracted from chat_view.dart to reduce file size.
// END_MESSAGE_BUBBLE
import 'dart:async';
import 'dart:convert';

import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/ui/widgets/bubble_shape.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/features/encrypted_media.dart';
import 'package:barechat/barechat/features/image_download.dart';
import 'package:barechat/barechat/features/long_press_timeout.dart';
import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:barechat/barechat/generated/settings.g.dart';
import 'package:barechat/barechat/ui/chat_controller.dart'
    show kMediaEditMsgTypes;
import 'package:barechat/barechat/ui/utils.dart';
import 'package:barechat/barechat/ui/widgets/bc_avatar.dart';
import 'package:barechat/barechat/ui/widgets/bc_hover_tip.dart';
import 'package:barechat/barechat/ui/widgets/bc_long_press.dart';
import 'package:barechat/barechat/ui/widgets/poll_view.dart';
import 'package:barechat/barechat/ui/widgets/url_preview.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/barechat/ui/maybe_l10n.dart';
import 'package:flutter/gestures.dart' show kLongPressTimeout;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
// Prefixed: intl exports its own TextDirection, which would otherwise
// collide with dart:ui/material's TextDirection (already used unqualified
// throughout this file for RTL/LTR text rendering).
import 'package:barechat/barechat/ui/generated/keys.g.dart' show ChatIds, ChatKeys;
import 'package:barechat/barechat/features/video_note.dart' show isVideoNoteContent;
import 'package:barechat/barechat/ui/widgets/video_note_bubble.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:barechat/barechat/ui/widgets/bubble/audio_parts.dart';
import 'package:barechat/barechat/ui/widgets/bubble/audio_player.dart';
import 'package:barechat/barechat/ui/widgets/bubble/avatar_ring.dart';
import 'package:barechat/barechat/ui/widgets/bubble/body_style.dart';
import 'package:barechat/barechat/ui/widgets/bubble/edit_history.dart';
import 'package:barechat/barechat/ui/widgets/bubble/facts.dart';
import 'package:barechat/barechat/ui/widgets/bubble/file_parts.dart';
import 'package:barechat/barechat/ui/widgets/bubble/format.dart';
import 'package:barechat/barechat/ui/widgets/bubble/gestures.dart';
import 'package:barechat/barechat/ui/widgets/bubble/image_content.dart';
import 'package:barechat/barechat/ui/widgets/bubble/image_parts.dart';
import 'package:barechat/barechat/ui/widgets/bubble/info_sheet.dart';
import 'package:barechat/barechat/ui/widgets/bubble/inputs.dart';
import 'package:barechat/barechat/ui/widgets/bubble/link_cards.dart';
import 'package:barechat/barechat/ui/widgets/bubble/location_content.dart';
import 'package:barechat/barechat/ui/widgets/bubble/permalink.dart';
import 'package:barechat/barechat/ui/widgets/bubble/reactions.dart';
import 'package:barechat/barechat/ui/widgets/bubble/reply_quote.dart';
import 'package:barechat/barechat/ui/widgets/bubble/sender.dart';
import 'package:barechat/barechat/ui/widgets/bubble/status_icon.dart';
import 'package:barechat/barechat/ui/widgets/bubble/system_bodies.dart';
import 'package:barechat/barechat/ui/widgets/bubble/text_spans.dart';
import 'package:barechat/barechat/ui/widgets/bubble/text_widgets.dart';
import 'package:barechat/barechat/ui/widgets/bubble/time_hit.dart';
import 'package:barechat/barechat/ui/widgets/bubble/video_content.dart';
import 'package:barechat/barechat/ui/widgets/bubble/video_parts.dart';
import 'package:barechat/barechat/ui/widgets/bubble/video_platform.dart';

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
    super.deliveryState = BCDeliveryState.sent,
    super.highlighted = false,
    super.canRedactOthers = false,
    super.isPinned = false,
    super.isDirectRoom = false,
    super.customEmoji = const {},
  });

  @override
  Widget build(BuildContext context) {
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
    // then. `relativeTime`/`discordStyleTimestamp` below fall back to the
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
        : relativeTime(time, locale, l10n);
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
    final imageContent = isImage && (imageUrl != null || imageFile != null)
        ? stickerSemantics(
            l10n,
            fileTooltip(
            event.messageType == 'm.sticker' ? stickerNameOf() : imageAltText(),
            ImageContent(
              maxWidth: event.messageType == 'm.sticker'
                  ? stickerMaxExtent
                  : null,
              imageUrl: imageUrl,
              imageFile: imageFile,
              jobId: event.id,
              eventId: event.id,
              autoLoad: autoLoadImage,
              displayBody: displayBody,
              mimeType: mimeType,
              // REQ-MEDIA-044: this is the actual on-screen caption row
              // under the image — gated by 'showCaptions' (the tooltip a
              // few lines above is hover/long-press accessibility text, not
              // a displayed caption, so it isn't gated the same way).
              alt: event.messageType == 'm.sticker' || !showCaptions
                  ? null
                  : imageAltText(),
              imageCount: imageCount,
              size: event.content?['info']?['size'] is num
                  ? event.content?['info']?['size'] as num
                  : null,
              info: event.content?['info'],
              onFullscreen: () => context.push(
                '/bc/image',
                extra: {
                  'url': imageUrl,
                  'file': imageFile,
                  'hero': 'img-${event.id}',
                  'filename': event.body,
                },
              ),
              // REQ-CHAT-026: no `hero` tag — the double-tap-to-zoom entry
              // opens already zoomed in, and animating a Hero transition
              // into a view that's simultaneously animating its own zoom
              // reads as janky; the plain fade/slide MaterialPage
              // transition is enough for this less-common entry point.
              onDoubleTapZoom: () => context.push(
                '/bc/image',
                extra: {
                  'url': imageUrl,
                  'file': imageFile,
                  'filename': event.body,
                  'zoom': true,
                },
              ),
            ),
          ),
          )
        : null;
    final videoContent = event.messageType == 'm.video' &&
            isVideoNoteContent(event.content)
        ? VideoNoteBubble(
            videoUrl: videoFileOf() == null
                ? resolveMxc(event.content?['url']?.toString() ?? '')
                : null,
            videoFile: videoFileOf(),
            jobId: event.id,
            thumbnailUrl: videoThumbnailUrl(),
            thumbnailFile: videoThumbnailFile(),
            durationSeconds: videoDurationSeconds(event),
          )
        : event.messageType == 'm.video'
        ? VideoContent(
            thumbnailUrl: videoThumbnailUrl(),
            thumbnailFile: videoThumbnailFile(),
            jobId: '${event.id}:thumb',
            aspectRatio: videoAspectRatio(),
            durationSeconds: videoDurationSeconds(event),
            onTap: () => openVideoFullscreen(context),
            name: imageAltText(),
            autoLoad: autoLoadImage,
          )
        : null;

    // The sender's avatar sits BESIDE the bubble (first message of a run).
    final Widget avatarWidget = Padding(
      // REQ-L10N-002: direction-aware — this gap sits
      // between the avatar and the sender name that
      // follows it in reading order, so it needs to move
      // with the ambient Directionality (Row's own child
      // order already mirrors for free) rather than always
      // being a physical-right gap.
      padding: const EdgeInsetsDirectional.only(end: 2),
      child: SizedBox(
        width: 48,
        height: 48,
        child: Tooltip(
          // FC: discoverability hint for the existing
          // view-profile tap on the sender avatar. Only shown
          // when a profile callback is wired up, so the hint is
          // never misleading.
          // REQ-PLAT-025: the small "new" dot drawn over this
          // avatar (isNew, below) had no semantic label of its
          // own — folding its meaning into this Tooltip's
          // existing message (rather than nesting a second
          // Tooltip around just the dot) is the accessible
          // fix, since VoiceOver reads this whole tappable
          // avatar as one merged element regardless.
          message: avatarSemanticsLabel(
            onViewProfile,
            isNew,
            l10n,
          ),
          // REQ-THEME-019: was a bare GestureDetector —
          // reachable by mouse/touch only, invisible to
          // keyboard focus traversal despite being the only
          // way to open a sender's profile. Same fix as
          // theme_settings.dart's swatches: Material + InkWell
          // is focusable and Enter/Space-activatable by
          // default. The avatar's own letter-fallback Text is
          // excluded from semantics so it doesn't duplicate
          // into this Semantics node's label (same reasoning
          // as image_filter_editor.dart's filter chips); the
          // presence dot keeps its own nested Tooltip label
          // since that's independent, not-always-present info.
          child: AvatarFocusRing(
            semanticsButton: onViewProfile != null,
            semanticsLabel: avatarSemanticsLabel(
              onViewProfile,
              isNew,
              l10n,
            ),
            // REQ-THEME-019 (focus visibility, WCAG 2.1 SC
            // 2.4.7): was a plain Material/InkWell here.
            // Verified empirically (test/barechat/
            // focus_visibility_test.dart) that Tab-focusing
            // this InkWell repainted zero pixels within its
            // own bounds — this avatar's own content (border
            // ring + badges below) is fully opaque and
            // exactly fills the InkWell's ink-clip circle,
            // and Flutter's Material paints ink features
            // (splashes/hover/focus highlights) *underneath*
            // its child, not on top (see
            // `_RenderInkFeatures.paint` in the Flutter SDK's
            // material.dart: ink features paint first, then
            // `super.paint` paints the child) — so no
            // `focusColor` choice could ever make the
            // default highlight visible here, unlike the
            // color-only fixes elsewhere for this same
            // requirement. `AvatarFocusRing` below paints an
            // explicit ring driven by `InkWell`'s own
            // `onFocusChange` instead.
              onTap: () => onViewProfile?.call(),
              ringColor: theme.colorScheme.primary,
              // The 48dp box keeps the tap target; the visible circle sits
              // at its bottom, raised 8dp so it stays level with the footer
              // line (chat_open_ux_test bubble 10), instead of floating
              // mid-height of the whole bubble.
              child: Align(
                alignment: AlignmentDirectional.bottomStart,
                child: Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Stack(
                clipBehavior: Clip.none,
                children: [
                  ExcludeSemantics(
                    child: Container(
                      padding: const EdgeInsets.all(1),
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: senderColor(event.senderId, BCPalette.of(context)),
                          width: 2,
                        ),
                      ),
                      child: BCAvatar(
                        radius: 8,
                        avatarUrl: senderAvatarUrl,
                        name: avatarInitialName(event.senderName, event.senderId),
                        resolveMxc: resolveMxc,
                      ),
                    ),
                  ),
                  if (isNew)
                    Positioned(
                      top: -2,
                      right: -2,
                      child: Container(
                        width: 8,
                        height: 8,
                        decoration: BoxDecoration(
                          color: theme.colorScheme.primary,
                          shape: BoxShape.circle,
                        ),
                      ),
                    ),
                  // REQ-CHAT-060: sender presence dot (online/
                  // away/offline), bottom-right of the avatar so
                  // it doesn't collide with the top-right "new
                  // message" dot above.
                  if (presenceColor(senderPresence, BCPalette.of(context)) != null)
                    Positioned(
                      bottom: -1,
                      right: -1,
                      child: Tooltip(
                        message: presenceLabel(senderPresence, maybeL10n(context)),
                        child: Container(
                          width: 8,
                          height: 8,
                          decoration: BoxDecoration(
                            color: presenceColor(
                              senderPresence,
                              BCPalette.of(context),
                            ),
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
              ),
          ),
        ),
      ),
    );

    final bubble = Padding(
      padding: EdgeInsets.symmetric(
        horizontal: 6,
        vertical: grouped ? 0 : 1,
      ), // FC #241
      child: Column(
        crossAxisAlignment: outgoing
            ? CrossAxisAlignment.end
            : CrossAxisAlignment.start,
        children: [
          if (!grouped && !outgoing)
            Padding(
              // REQ-L10N-002: direction-aware (was physical `left`/`right`
              // tied to `outgoing`) — matches this Column's own
              // `crossAxisAlignment: outgoing ? end : start` above it, so
              // the inset from the screen edge lands on the correct side
              // once Directionality is RTL, not just in LTR.
              padding: EdgeInsetsDirectional.only(
                start: 0,
                end: outgoing ? 12 : 0,
                bottom: 2,
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                          child: withTooltipBoundary(Tooltip(
                            // FC: the header name is a hover target for the
                            // full Matrix ID; long-pressing it copies the ID
                            // to the clipboard (same gesture the reply-quote
                            // sender name uses), so the hint says so.
                            // REQ-THEME-019: NOT converted this pass — an
                            // onLongPress-only GestureDetector, same as the
                            // reply-quote sender name below. InkWell's
                            // keyboard Enter/Space activation only ever
                            // calls `onTap`, never `onLongPress`, so a naive
                            // GestureDetector->InkWell swap here would make
                            // this Tab-focusable but non-activatable via
                            // keyboard — worse than the status quo. Wiring
                            // `onTap` to the same copy action would fix
                            // that, but would also mean a plain tap here —
                            // inside the swipe-to-reply/tap-to-select
                            // gesture region — stops falling through to the
                            // ancestor's tap handling, a real behavior
                            // change too risky to make without deeper
                            // testing. See REQ-THEME-019.
                            excludeFromSemantics: true,
                            message:
                                l10n?.messageBubbleCopySenderIdTooltip(
                                  event.senderId ?? '',
                                ) ??
                                '${event.senderId ?? ''} — long-press to copy sender ID',
                            child: GestureDetector(
                              // Long-press-only shortcut, not an accessibility
                              // tap target (it is ~17 dp tall and the visual is
                              // kept as is). The same "Copy sender ID" action
                              // is in the message menu, which is reachable by
                              // screen reader and keyboard.
                              excludeFromSemantics: true,
                              onLongPress: () {
                                bcHapticFeedback(); // REQ-PLAT-020
                                final id = event.senderId;
                                if (id == null || id.isEmpty) return;
                                Clipboard.setData(ClipboardData(text: id));
                                ScaffoldMessenger.of(context)
                                  ..hideCurrentSnackBar()
                                  ..showSnackBar(
                                    SnackBar(
                                      content: Text(
                                        l10n?.chatViewSenderIdCopiedMessage ??
                                            'Sender ID copied',
                                      ),
                                      duration: Duration(seconds: 2),
                                    ),
                                  );
                              },
                              // REQ-CHAT-038: no maxLines/ellipsis here — a
                              // very long or Unicode-heavy display name
                              // wraps onto another line (the enclosing Row
                              // has no fixed height, so this can't clip)
                              // rather than being cut off with "…", per the
                              // requirement's "display in full without
                              // overflow".
                              // the long-press target was 17dp
                              // high (Material asks 48). Same gesture, taller
                              // hit area; the name stays vertically centred.
                              child: ConstrainedBox(
                                key: const ValueKey('bubble_sender_chip'),
                                constraints: const BoxConstraints(minHeight: 48),
                                child: Align(
                                  alignment: AlignmentDirectional.centerStart,
                                  widthFactor: 1,
                                  child: Text(
                                // REQ-MISC-010: a local nickname override
                                // (if the viewer set one for this sender)
                                // takes priority, then the room-member display
                                // name, then the localpart.
                                resolveNickname(
                                  event.senderId,
                                  AppState().nicknames,
                                  (senderDisplayName != null &&
                                          senderDisplayName!.isNotEmpty)
                                      ? senderDisplayName!
                                      : shortSenderId(event.senderId ?? ''),
                                ),
                                style: TextStyle(
                                  fontSize: 12,
                                  color: color,
                                  fontWeight: FontWeight.w600,
                                ),
                                  ),
                                ),
                              ),
                            ),
                          )),
                        ),
                  if (bridgeName != null)
                    Padding(
                      // REQ-L10N-002: direction-aware — same reasoning as
                      // the "(redacted)" tag above.
                      padding: const EdgeInsetsDirectional.only(start: 6),
                      child: Tooltip(
                        message:
                            l10n?.chatViewRelayedThroughBridgeTooltip(
                              bridgeName,
                            ) ??
                            'This message was relayed through the $bridgeName bridge',
                        child: Text(
                          l10n?.chatViewViaBridgeLabel(bridgeName) ??
                              'via $bridgeName',
                          style: TextStyle(
                            fontSize: 11,
                            fontStyle: FontStyle.italic,
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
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
                  : () => _showMenu(context),
              onSecondaryTapDown: onMessageTap != null
                  ? null
                  : (d) => _showMenuAt(context, d.globalPosition),
              // FC #3314: double-tap to react (still the default). REQ-CHAT-042:
              // when the opt-in "Double-tap to edit instead of react" setting is
              // on, double-tap instead triggers the same Edit entry point the
              // long-press menu's own outgoing-only Edit item calls
              // (onEdit — see _showMenu/_showMenuAt above) — kept outgoing-only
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
                        foregroundDecoration: selected
                            ? BoxDecoration(
                                border: Border.all(
                                  color: theme.colorScheme.primary,
                                  width: 2,
                                ),
                                borderRadius: BorderRadius.circular(radius),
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
                                    : BCPalette.of(context).accSoft)
                              : highlighted
                              ? theme.colorScheme.primary.withValues(
                                  alpha: 0.18,
                                )
                              : BCPalette.of(context).sur,
                          borderRadius: bubbleCorners(
                            outgoing: outgoing,
                            radius: radius,
                          ),
                          border: isNew
                              ? Border(
                                  bottom: BorderSide(
                                    color: theme.colorScheme.primary,
                                    width: 2,
                                  ),
                                )
                              : outgoing &&
                                    event.status == BCEventStatus.sending
                              ? Border.all(
                                  color: theme.colorScheme.onPrimary.withValues(
                                    alpha: 0.5,
                                  ),
                                  width: 1,
                                )
                              : outgoing
                              ? null
                              // Design system 0.9: incoming bubbles sit on
                              // the surface with a 1px hairline border.
                              : Border.all(
                                  color: BCPalette.of(context).bd,
                                  width: 1,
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
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                if (isForwarded)
                                  Padding(
                                    padding: const EdgeInsets.only(bottom: 4),
                                    child: Tooltip(
                                      message:
                                          l10n?.chatViewForwardedTooltip ??
                                          'This message was forwarded',
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Icon(
                                            Icons.forward,
                                            size: 11,
                                            color: forwardedTagColor(theme),
                                          ),
                                          const SizedBox(width: 3),
                                          Text(
                                            l10n?.chatViewForwardedLabel ??
                                                'Forwarded',
                                            style: TextStyle(
                                              fontSize: 11,
                                              color: forwardedTagColor(theme),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                if (!isRedacted &&
                                    event.threadRoot != null &&
                                    lookupEvent != null)
                                  ...replyQuote(theme, context),
                                if (isRedacted)
                                  redactedBody(theme, l10n)
                                else if (isDecryptFailure)
                                  decryptFailureBody(theme, context)
                                else if (isUnsupported)
                                  unsupportedBody(theme, context)
                                // An encrypted room's attachment carries its URL inside
                                // content.file, not content.url -- the shape our own client
                                // sends (see BareChatBackend.uploadMediaForRoom). The gate
                                // used to test only imageUrl, so every image in an encrypted
                                // room missed this branch and fell through to the text one
                                // below, printing the filename. This now matches the
                                // condition imageContent is already built with a few lines up,
                                // and the leaf it hands to (BCMediaImage) already takes either
                                // source and decrypts the encrypted one.
                                else if (isImage &&
                                    (imageUrl != null || imageFile != null))
                                  // FC #2029: readable text under dark images, FC #2754: constrain caption
                                  // Long-press image to save
                                  event.messageType == 'm.sticker'
                                      ? Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            BCHoverTip(
                                              semanticsTooltip: true,
                                              message:
                                                  l10n?.chatViewStickerTapToViewTooltip ??
                                                  'Sticker — tap to view',
                                              child: imageContent!,
                                            ),
                                            const SizedBox(height: 2),
                                            stickerCaption(theme, context),
                                          ],
                                        )
                                      : imageContent!
                                // An event that says it is an image but carries no source at
                                // all -- neither content.url nor content.file -- used to fall
                                // through to the text branch below, which printed event.body.
                                // For an image that body is the FILENAME, so the row read as
                                // a message whose text happened to be "photo.png": the type was
                                // recognised and the picture simply was not drawn, with nothing
                                // on screen saying why. The filename is deliberately NOT shown
                                // here -- printing it is the defect, and a name without a source
                                // identifies nothing the user can act on.
                                else if (isImage &&
                                    imageUrl == null &&
                                    imageFile == null)
                                  imageWithoutSourceBody(theme, context)
                                else if (event.messageType == 'm.file')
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
                                      onTap: openFileAttachment,
                                      child: InkWell(
                                        onTap: openFileAttachment,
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
                                                                start: 6,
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
                                                                        4,
                                                                    vertical: 1,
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
                                                                  fontSize: 10,
                                                                  fontFamily:
                                                                      'monospace',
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
                                                        fontSize: 11,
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
                                                          fontSize: 11,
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
                                  )
                                else if (event.messageType == 'm.audio')
                                  Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      audioCaption(theme, context),
                                      if (isDefaultVoiceBody)
                                        Padding(
                                          padding: const EdgeInsets.only(
                                            bottom: 4,
                                          ),
                                          child: Wrap(
                                            crossAxisAlignment: WrapCrossAlignment.center,
                                            children: [
                                              Tooltip(
                                                message:
                                                    l10n?.voiceMessage ??
                                                    'Voice message',
                                                child: Icon(
                                                  Icons.mic,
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
                                                  fontSize: 11,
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
                                                      fontSize: 11,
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
                                                    fontSize: 11,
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
                                        file: event.content?['file'] is Map
                                            ? Map<String, dynamic>.from(
                                                event.content!['file'] as Map,
                                              )
                                            : null,
                                        jobId: event.id,
                                        duration: audioDuration(event),
                                        durationSeconds: audioDurationSeconds(
                                          event,
                                        ),
                                        meta: fileMeta,
                                        outgoing: outgoing,
                                        sizeText: fileSizeText,
                                      ),
                                    ],
                                  )
                                else if (event.messageType == 'm.video')
                                  Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      videoContent!,
                                      // The file name, as the image bubble
                                      // draws its alt line; not for notes.
                                      if (!isVideoNoteContent(event.content) &&
                                          imageAltText() != null) ...[
                                        const SizedBox(height: 2),
                                        Padding(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 8,
                                          ),
                                          child: Text(
                                            imageAltText()!,
                                            style: TextStyle(
                                              fontSize: 11,
                                              color: theme
                                                  .colorScheme
                                                  .onSurfaceVariant,
                                            ),
                                          ),
                                        ),
                                      ],
                                      if (fileMeta.isNotEmpty) ...[
                                        const SizedBox(height: 2),
                                        Text(
                                          fileMeta,
                                          style: TextStyle(
                                            fontSize: 11,
                                            color: outgoing
                                                ? theme.colorScheme.onPrimary
                                                      .withValues(alpha: 0.7)
                                                : theme
                                                      .colorScheme
                                                      .onSurfaceVariant,
                                          ),
                                        ),
                                      ],
                                    ],
                                  )
                                else if (event.messageType == 'm.location')
                                  LocationContent(
                                    geoUri:
                                        event.content?['geo_uri']?.toString() ??
                                        '',
                                    label:
                                        event.content?['label']?.toString() ??
                                        event
                                            .content?['org.matrix.msc3488.location']?['label']
                                            ?.toString() ??
                                        '',
                                    uncertainty: event
                                        .content?['org.matrix.msc3488.location']?['uncertainty'],
                                    outgoing: outgoing,
                                    // REQ-CHAT-046/REQ-MISC-006: opens the real in-app
                                    // map (lib/barechat/ui/widgets/location_map_view.dart)
                                    // instead of always launching an external
                                    // OpenStreetMap browser tab — 'Open in Maps' (the
                                    // navigation IconButton inside LocationContent
                                    // itself, plus the long-press context menu's own
                                    // entry below) remains as the explicit "still open
                                    // externally" action.
                                    onTap: () => context.push(
                                      '/bc/map',
                                      extra: {
                                        'geoUri':
                                            event.content?['geo_uri']
                                                ?.toString() ??
                                            '',
                                        'live': false,
                                      },
                                    ),
                                  )
                                // REQ-CHAT-011: `m.emote` renders as "* Alice waves" in
                                // italics — the sender name is added purely for display
                                // (never stored in the body), so re-editing the message
                                // never feeds a literal leading "*" back through markdown
                                // parsing. Checked ahead of the generic hasFormatted/
                                // displaySpans/else branches below so an emote with a
                                // formatted_body (e.g. from markdown) still gets emote
                                // styling instead of plain formatted-message rendering.
                                else if (event.messageType == 'm.emote')
                                  codeBody(
                                    Tooltip(
                                      message:
                                          l10n?.chatViewEmoteMessageTooltip ??
                                          'Emote message (/me)',
                                      child: RichText(
                                        text: TextSpan(
                                          children: [
                                            TextSpan(
                                              text:
                                                  '* ${shortSenderId(event.senderId ?? '')} ',
                                              style: TextStyle(
                                                fontWeight: FontWeight.w600,
                                                fontStyle: FontStyle.italic,
                                                color: outgoing
                                                    ? theme
                                                          .colorScheme
                                                          .onPrimary
                                                    : theme
                                                          .colorScheme
                                                          .onSurface,
                                              ),
                                            ),
                                            ...linkifyWithEmoji(
                                              displayBody,
                                              bodyStyle(
                                                theme,
                                                displayBody,
                                              ).copyWith(
                                                fontStyle: FontStyle.italic,
                                              ),
                                              context,
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  )
                                // REQ-CHAT-011: `m.notice` (bot/automated messages) is
                                // visually distinguished from a normal message with a
                                // tinted background, accent border and bot icon, rather
                                // than falling into the "Unsupported message type"
                                // placeholder or rendering identically to plain text.
                                else if (event.messageType == 'm.notice')
                                  Tooltip(
                                    message:
                                        l10n?.chatViewNoticeMessageTooltip ??
                                        'Automated notice message',
                                    child: hasFormatted
                                        ? RichText(
                                            text: TextSpan(
                                              children: parseHtmlToStyled(
                                                event.formattedBody!,
                                                bodyStyle(
                                                  theme,
                                                  displayBody,
                                                ).copyWith(
                                                  color: outgoing
                                                      ? null
                                                      : theme
                                                            .colorScheme
                                                            .onSurfaceVariant,
                                                ),
                                                imageSpan: htmlImageSpan,
                                                linkColor: BCPalette.of(
                                                  context,
                                                ).blue,
                                              ),
                                            ),
                                          )
                                        : ExpandableText(
                                            text: displayBody,
                                            maxLines:
                                                AppState().doubleOf(
                                                      SettingKeys
                                                          .previewLines,
                                                    ) ==
                                                    0
                                                ? 8
                                                : AppState()
                                                      .doubleOf(SettingKeys.previewLines)
                                                      .round(),
                                            textDirection:
                                                isRtlText(displayBody)
                                                ? TextDirection.rtl
                                                : null,
                                            style: bodyStyle(
                                              theme,
                                              displayBody,
                                            ).copyWith(
                                              color: outgoing
                                                  ? null
                                                  : theme
                                                        .colorScheme
                                                        .onSurfaceVariant,
                                            ),
                                          ),
                                  )
                                else if (event.body != null &&
                                    event.body!.isNotEmpty &&
                                    isImage)
                                  Text(
                                    event.body!,
                                    style: TextStyle(
                                      fontSize: 13,
                                      color: outgoing
                                          ? theme.colorScheme.onPrimary
                                          : theme.colorScheme.onSurface,
                                    ),
                                  )
                                else if (hasFormatted)
                                  codeBody(
                                    Tooltip(
                                      message:
                                          l10n?.chatViewFormattedMessageTooltip ??
                                          'Formatted message — long-press to copy',
                                      child: RichText(
                                        text: TextSpan(
                                          children: parseHtmlToStyled(
                                            event.formattedBody!,
                                            TextStyle(
                                              color: outgoing
                                                  ? theme.colorScheme.onPrimary
                                                  : theme.colorScheme.onSurface,
                                            ),
                                            imageSpan: htmlImageSpan,
                                          ),
                                        ),
                                      ),
                                    ),
                                  )
                                else if (displaySpans != null &&
                                    displaySpans.any(
                                      (s) => s.style?.fontFamily == 'monospace',
                                    ))
                                  codeBody(
                                    RichText(
                                      text: TextSpan(
                                        children: displaySpans,
                                        style: TextStyle(
                                          color: outgoing
                                              ? theme.colorScheme.onPrimary
                                              : theme.colorScheme.onSurface,
                                        ),
                                      ),
                                    ),
                                  )
                                // REQ-CHAT-046/REQ-MISC-006: the `m.beacon_info`
                                // announcement itself — renders "live"/"ended" computed
                                // straight from THIS event's own `live`/`ts`/`timeout`
                                // fields (MSC3489's own liveness formula: `live && ts +
                                // timeout > now`, mirroring ruma's `BeaconInfoEventContent
                                // ::is_live()`), not a static pin. This is what makes a
                                // recipient's timeline visibly distinguish an active
                                // share from the one-shot `m.location` pin, without
                                // needing an in-app map.
                                else if (beaconInfoEventTypes.contains(
                                  event.eventType,
                                ))
                                  BeaconInfoContent(
                                    senderName:
                                        event.senderName ??
                                        shortSenderId(event.senderId ?? ''),
                                    live: event.content?['live'] == true,
                                    tsMs:
                                        (event.content?['org.matrix.msc3488.ts']
                                                as num?)
                                            ?.toInt() ??
                                        event.originServerTs,
                                    timeoutMs:
                                        (event.content?['timeout'] as num?)
                                            ?.toInt() ??
                                        0,
                                    outgoing: outgoing,
                                  )
                                // REQ-CHAT-046/REQ-MISC-006: one `m.beacon` position
                                // update — same OSM-backed rendering as the one-shot
                                // `m.location` pin ([LocationContent]), plus a "LIVE"
                                // tag so it doesn't read as just another static pin.
                                else if (beaconEventTypes.contains(
                                  event.eventType,
                                ))
                                  Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Padding(
                                        padding: const EdgeInsets.only(
                                          bottom: 2,
                                        ),
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Icon(
                                              Icons.circle,
                                              size: 8,
                                              color: outgoing
                                                  ? theme.colorScheme.onPrimary
                                                  : BCPalette.of(context).red,
                                            ),
                                            const SizedBox(width: 4),
                                            Text(
                                              l10n?.chatViewLiveLocationBadge ??
                                                  'LIVE LOCATION',
                                              style: TextStyle(
                                                fontSize: 10,
                                                fontWeight: FontWeight.bold,
                                                letterSpacing: 0.5,
                                                color: outgoing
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
                                          ],
                                        ),
                                      ),
                                      LocationContent(
                                        // REQ-CHAT-046/REQ-MISC-006: an `m.beacon`'s
                                        // location sub-object is ruma's `LocationContent`
                                        // (see ruma-events-0.34's location.rs), whose geo
                                        // URI field serializes as `uri` — NOT `geo_uri`
                                        // like the top-level `m.location` msgtype's own
                                        // content uses. Caught live: a first pass here
                                        // read `geo_uri` (matching the wrong sibling
                                        // convention) and the E2E check's own read-back
                                        // of a real server-stored `m.beacon` event
                                        // (tool/e2e_server_check.dart) failed on exactly
                                        // this field name before this fix.
                                        geoUri:
                                            event
                                                .content?['org.matrix.msc3488.location']?['uri']
                                                ?.toString() ??
                                            '',
                                        outgoing: outgoing,
                                        // REQ-CHAT-046/REQ-MISC-006: opens the in-app
                                        // map in live mode, wired to a real
                                        // [beaconPositionStream] (see routes.dart's
                                        // '/bc/map' handler) filtered to THIS beacon's
                                        // own `m.beacon_info` via its `m.relates_to`
                                        // reference — so the marker keeps moving as
                                        // further `m.beacon` updates for the same share
                                        // arrive while the map is open, not just a
                                        // snapshot of wherever the tapped bubble was.
                                        onTap: () => context.push(
                                          '/bc/map',
                                          extra: {
                                            'geoUri':
                                                event
                                                    .content?['org.matrix.msc3488.location']?['uri']
                                                    ?.toString() ??
                                                '',
                                            'label':
                                                event.senderName ??
                                                shortSenderId(
                                                  event.senderId ?? '',
                                                ),
                                            'live': true,
                                            'roomId': roomId,
                                            'beaconInfoEventId': event
                                                .content?['m.relates_to']?['event_id']
                                                ?.toString(),
                                          },
                                        ),
                                      ),
                                    ],
                                  )
                                else if (event.eventType == 'm.poll.start')
                                  Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Padding(
                                        padding: const EdgeInsets.only(
                                          bottom: 4,
                                        ),
                                        child: Text(
                                          (maybeL10n(context)?.messagePollBy(shortSenderId(event.senderId ?? '')) ?? 'Poll by ${shortSenderId(event.senderId ?? '')}'),
                                          style: TextStyle(
                                            fontSize: 11,
                                            color: outgoing
                                                ? theme.colorScheme.onPrimary
                                                      .withValues(alpha: 0.7)
                                                : theme
                                                      .colorScheme
                                                      .onSurfaceVariant,
                                          ),
                                        ),
                                      ),
                                      BCPollView(
                                        content: event.content ?? {},
                                        onVote: (a) => onPollVote?.call(a),
                                      ),
                                    ],
                                  )
                                else if (hasSpoilers)
                                  codeBody(
                                    RichText(
                                      text: TextSpan(
                                        children: revealableSpoilerSpans(
                                          displayBody,
                                          TextStyle(
                                            color: outgoing
                                                ? theme.colorScheme.onPrimary
                                                : theme.colorScheme.onSurface,
                                          ),
                                        ),
                                      ),
                                    ),
                                  )
                                else if (searchHighlight != null &&
                                    searchHighlight!.isNotEmpty &&
                                    displayBody.toLowerCase().contains(
                                      searchHighlight!.toLowerCase(),
                                    ))
                                  codeBody(
                                    Row(
                                      mainAxisSize: MainAxisSize.min,
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Flexible(
                                          child: Tooltip(
                                            message:
                                                l10n?.chatViewSearchMatchTooltip ??
                                                'Search match',
                                            child: RichText(
                                              text: TextSpan(
                                                children: highlightSpans(
                                                  displayBody,
                                                  searchHighlight!,
                                                  bodyStyle(
                                                    theme,
                                                    displayBody,
                                                  ),
                                                  BCPalette.of(context),
                                                  theme.brightness,
                                                ),
                                              ),
                                            ),
                                          ),
                                        ),
                                        if (searchMatches > 1)
                                          Padding(
                                            // REQ-L10N-002: direction-aware — separates
                                            // this tag from the matched text that
                                            // precedes it in reading order.
                                            padding:
                                                const EdgeInsetsDirectional.only(
                                                  start: 6,
                                                ),
                                            child: Text(
                                              (maybeL10n(context)?.messageSearchMatches(searchMatches) ?? '$searchMatches matches'),
                                              style: TextStyle(
                                                fontSize: 10,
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
                                          ),
                                      ],
                                    ),
                                  )
                                // REQ-EMOJI-006/REQ-EMOJI-019: the `hasCustomEmojiMatch`
                                // half of this gate is what actually routes a message
                                // containing only a `:shortcode:` custom emoji (no
                                // URL/mention otherwise) into the spans-based renderer
                                // at all — previously such a body fell straight to the
                                // plain-text `else` below, so a `:shortcode:` never had
                                // anywhere in the render tree to become anything but
                                // literal text, no matter what a room's pack contained.
                                else if (linkRegExp.hasMatch(displayBody) ||
                                    hasCustomEmojiMatch(
                                      displayBody,
                                      customEmoji,
                                    ))
                                  codeBody(
                                    RichText(
                                      text: TextSpan(
                                        children: linkifyWithEmoji(
                                          displayBody,
                                          bodyStyle(theme, displayBody),
                                          context,
                                        ),
                                      ),
                                    ),
                                  )
                                else
                                  codeBody(
                                    bodyStatsHint(
                                      l10n,
                                      emojiOnlyTooltip(
                                        onlyEmoji,
                                        l10n,
                                        onlyEmoji
                                            // FC: emoji-only bodies are plain text, so render
                                            // them selectable (with the large sticker-like font
                                            // and tooltip kept intact).
                                            ? SelectableText(
                                                displayBody,
                                                textDirection:
                                                    isRtlText(displayBody)
                                                    ? TextDirection.rtl
                                                    : null, // FC #63/#3302
                                                style: bodyStyle(
                                                  theme,
                                                  displayBody,
                                                ),
                                              )
                                            : Semantics(
                                                // Screen-reader hint only: no hover
                                                // Tooltip over the body text (it
                                                // covered the bubble under a resting
                                                // mouse). The copy itself is the
                                                // "Copy reply" menu action.
                                                hint:
                                                    l10n?.chatViewCopyPlainTextTooltip ??
                                                    'Copy plain text',
                                                child: ExpandableText(
                                                  text: displayBody,
                                                  maxLines:
                                                      AppState().doubleOf(
                                                            SettingKeys.previewLines,
                                                          ) ==
                                                          0
                                                      ? 8
                                                      : AppState()
                                                            .doubleOf(
                                                              SettingKeys.previewLines,
                                                            )
                                                            .round(),
                                                  textDirection:
                                                      isRtlText(displayBody)
                                                      ? TextDirection.rtl
                                                      : null, // FC #63/#3302
                                                  style: bodyStyle(
                                                    theme,
                                                    displayBody,
                                                  ),
                                                ),
                                              ),
                                      ),
                                    ),
                                  ),
                                if (reactions.isNotEmpty && !event.redacted)
                                  Padding(
                                    padding: const EdgeInsets.only(top: 4),
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Wrap(
                                          spacing: 4,
                                          runSpacing: 2,
                                          children: buildReactionChips(
                                            context,
                                            theme,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                // REQ-CHAT-058: "N replies" opens the thread view;
                                // shown for any root that already has thread replies
                                // grouped/indicated right here in the main timeline.
                                if (threadReplyCount > 0 &&
                                    onOpenThread != null)
                                  Padding(
                                    padding: const EdgeInsets.only(top: 4),
                                    child: Semantics(
                                      button: true,
                                      label:
                                          (l10n?.countReplies(
                                                threadReplyCount,
                                              ) ??
                                              '$threadReplyCount replies') +
                                          (threadUnreadCount > 0 && l10n != null
                                              ? ', ${l10n.threadSummaryUnread(threadUnreadCount)}'
                                              : ''),
                                      child: InkWell(
                                        onTap: onOpenThread,
                                        borderRadius: BorderRadius.circular(8),
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Icon(
                                              Icons.forum_outlined,
                                              size: 13,
                                              color: outgoing
                                                  ? theme.colorScheme.onPrimary
                                                        .withValues(alpha: 0.85)
                                                  : theme.colorScheme.primary,
                                            ),
                                            const SizedBox(width: 4),
                                            Flexible(
                                              child: Text(
                                              (l10n?.countReplies(
                                                        threadReplyCount,
                                                      ) ??
                                                      (threadReplyCount == 1
                                                          ? '1 reply'
                                                          : '$threadReplyCount replies')) +
                                                  (threadLastReply == null
                                                      ? ''
                                                      : ' \u00b7 ${fullTimestamp(DateTime.fromMillisecondsSinceEpoch(threadLastReply!.originServerTs).toLocal(), locale)}') +
                                                  (threadLastReply == null ||
                                                          (threadLastReply!
                                                                      .body ??
                                                                  '')
                                                              .isEmpty
                                                      ? ''
                                                      : ' \u00b7 ${threadLastReplySenderName ?? threadLastReply!.senderName ?? threadLastReply!.senderId ?? ''}: ${threadLastReply!.body!.split('\n').first}'),
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                fontSize: 11,
                                                fontWeight: FontWeight.w600,
                                                color: outgoing
                                                    ? theme
                                                          .colorScheme
                                                          .onPrimary
                                                          .withValues(
                                                            alpha: 0.85,
                                                          )
                                                    : theme.colorScheme.primary,
                                              ),
                                            ),
                                            ),
                                            if (threadUnreadCount > 0 && l10n != null)
                                              Container(
                                                margin: const EdgeInsets.only(
                                                  left: 6,
                                                ),
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                      horizontal: 6,
                                                      vertical: 1,
                                                    ),
                                                decoration: BoxDecoration(
                                                  color: theme
                                                      .colorScheme
                                                      .primary,
                                                  borderRadius:
                                                      BorderRadius.circular(8),
                                                ),
                                                child: Text(
                                                  l10n.threadSummaryUnread(
                                                    threadUnreadCount,
                                                  ),
                                                  style: TextStyle(
                                                    fontSize: 10,
                                                    color: theme
                                                        .colorScheme
                                                        .onPrimary,
                                                  ),
                                                ),
                                              ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                                if (!isRedacted)
                                Padding(
                                  // B5: the footer row (timestamp + status
                                  // icons) of a media bubble is inset the
                                  // same way as the caption texts below the
                                  // image, so it doesn't hug the bubble's
                                  // left/right edge at the old 2px padding.
                                  padding: EdgeInsets.only(
                                    top: 2,
                                    left: isImage ? 8 : 0,
                                    right: isImage ? 8 : 0,
                                  ),
                                  child: Wrap(
                                    // A Row overflowed on narrow screens (lock + caption + time + status);
                                    // Wrap breaks the footer onto a second line instead.
                                    crossAxisAlignment:
                                        WrapCrossAlignment.center,
                                    children: [
                                      if (!outgoing && onlyEmoji) ...[
                                        Text(
                                          l10n?.chatViewDoubleTapToReactHint ??
                                              'Double-tap to react',
                                          style: TextStyle(
                                            fontSize: 10,
                                            color: theme
                                                .colorScheme
                                                .onSurfaceVariant
                                                .withValues(alpha: 0.6),
                                          ),
                                        ),
                                        const SizedBox(width: 4),
                                      ],
                                      if (mentionsMe) ...[
                                        const SizedBox(width: 4),
                                        Tooltip(
                                          message:
                                              l10n?.chatViewMentionsYouTooltip ??
                                              'This message mentions you',
                                          child: Container(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 6,
                                              vertical: 1,
                                            ),
                                            decoration: BoxDecoration(
                                              color: theme.colorScheme.primary
                                                  .withValues(alpha: 0.12),
                                              borderRadius:
                                                  BorderRadius.circular(8),
                                            ),
                                            child: Row(
                                              mainAxisSize: MainAxisSize.min,
                                              children: [
                                                Icon(
                                                  Icons.alternate_email,
                                                  size: 10,
                                                  color:
                                                      theme.colorScheme.primary,
                                                ),
                                                const SizedBox(width: 2),
                                                Flexible(
                                                  child: Text(
                                                    l10n?.chatViewMentionsYouLabel ??
                                                        'mentions you',
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                    style: TextStyle(
                                                      fontSize: 10,
                                                      fontWeight: FontWeight.w600,
                                                      color: theme
                                                          .colorScheme
                                                          .primary,
                                                    ),
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                        ),
                                      ],
                                      if (isPinned) ...[
                                        const SizedBox(width: 4),
                                        Tooltip(
                                          message:
                                              l10n?.chatViewPinnedInRoomTooltip ??
                                              'This message is pinned in the room',
                                          child: Container(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 6,
                                              vertical: 1,
                                            ),
                                            decoration: BoxDecoration(
                                              color: theme.colorScheme.primary
                                                  .withValues(alpha: 0.12),
                                              borderRadius:
                                                  BorderRadius.circular(8),
                                            ),
                                            child: Row(
                                              mainAxisSize: MainAxisSize.min,
                                              children: [
                                                Icon(
                                                  Icons.push_pin,
                                                  size: 10,
                                                  color:
                                                      theme.colorScheme.primary,
                                                ),
                                                const SizedBox(width: 2),
                                                Flexible(
                                                  child: Text(
                                                    l10n?.chatViewPinned ??
                                                        'Pinned',
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                    style: TextStyle(
                                                      fontSize: 10,
                                                      fontWeight: FontWeight.w600,
                                                      color: theme
                                                          .colorScheme
                                                          .primary,
                                                    ),
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                        ),
                                      ],
                                      // REQ-THEME-019: was a bare GestureDetector —
                                      // reachable by mouse/touch only, invisible to
                                      // keyboard focus traversal despite being the only
                                      // way to reveal the full send time + message id.
                                      // Material + InkWell is focusable and Enter/Space-
                                      // activatable by default; the Semantics label
                                      // reuses the exact same detail string as the
                                      // nested Tooltip's `message` (REQ-PLAT-025's
                                      // "fold meaning into one message" approach, same
                                      // file), and the visible Column is wrapped in
                                      // ExcludeSemantics so its own Text/Tooltip
                                      // contributions don't duplicate into this node's
                                      // label.
                                      // The 48dp tap box (REQ-THEME-037) keeps its
                                      // semantics rect but not its layout height: its
                                      // 16dp time line centred in 48dp left an empty
                                      // band above and below it, making the bubble
                                      // nearly twice as tall as needed. heightFactor
                                      // 1/3 lays the row out at the time line's own
                                      // height; the node still measures 48.
                                      Align(
                                        heightFactor: 1 / 3,
                                        widthFactor: 1,
                                        child: TimeHitAnchor(child: Semantics(
                                        button: true,
                                        // The raw event ID is deliberately not
                                        // part of the spoken label; it stays in
                                        // the visual hover tooltip below.
                                        label:
                                            (outgoing
                                                ? l10n?.chatViewSentTimestampDetailsLabel(
                                                    fullTimestamp(
                                                          fullTs,
                                                          locale,
                                                        ) +
                                                        editedSuffix,
                                                  )
                                                : l10n?.chatViewReceivedTimestampDetailsLabel(
                                                    fullTimestamp(
                                                          fullTs,
                                                          locale,
                                                        ) +
                                                        editedSuffix,
                                                  )) ??
                                            '${outgoing ? 'Sent' : 'Received'} ${fullTimestamp(fullTs, locale) + editedSuffix}',
                                        hint:
                                            l10n?.chatViewTimestampDetailsHint ??
                                            'Tap to view details',
                                        child: Material(
                                          type: MaterialType.transparency,
                                          child: InkWell(
                                            // The 48dp tap box must not paint a grey
                                            // hover rectangle inside the bubble.
                                            hoverColor: Color(0x00000000),
                                            onTap: () {
                                              final full = fullTs
                                                  .toString()
                                                  .substring(0, 16);
                                              final sender =
                                                  event.senderId != null
                                                  ? ' — ${shortSenderId(event.senderId!)}'
                                                  : '';
                                              ScaffoldMessenger.of(
                                                context,
                                              ).showSnackBar(
                                                SnackBar(
                                                  content: Text(
                                                    '$full$editedSuffix$sender${event.isEdited ? ' · View edits' : ''}',
                                                  ),
                                                  duration: const Duration(
                                                    seconds: 2,
                                                  ),
                                                ),
                                              );
                                            },
                                            // REQ-THEME-037: this node measured 108x24 --
                                            // the status line is one small row of text, so its
                                            // tap area was 24 tall, half the 48dp minimum.
                                            // The InkWell sizes itself to this child, so
                                            // padding the child out grows the tap area; the
                                            // text keeps its own size.
                                            child: ConstrainedBox(
                                              constraints: const BoxConstraints(
                                                minWidth: 48,
                                                minHeight: 48,
                                              ),
                                              child: ExcludeSemantics(
                                                child: Column(
                                                  mainAxisSize:
                                                      MainAxisSize.min,
                                                  // Centred in the 48dp tap box so the
                                                  // time sits on the status icon's line.
                                                  mainAxisAlignment:
                                                      MainAxisAlignment.center,
                                                  crossAxisAlignment:
                                                      CrossAxisAlignment.start,
                                                  children: [
                                                    BCHoverTip(
                                                      message:
                                                          (outgoing
                                                              ? l10n?.chatViewSentTimestampTooltip(
                                                                  fullTimestamp(
                                                                        fullTs,
                                                                        locale,
                                                                      ) +
                                                                      editedSuffix,
                                                                  event.id,
                                                                )
                                                              : l10n?.chatViewReceivedTimestampTooltip(
                                                                  fullTimestamp(
                                                                        fullTs,
                                                                        locale,
                                                                      ) +
                                                                      editedSuffix,
                                                                  event.id,
                                                                )) ??
                                                          '${outgoing ? 'Sent' : 'Received'} ${fullTimestamp(fullTs, locale) + editedSuffix}\nID: ${event.id}',
                                                      // REQ-CHAT-027: Opacity (not a conditional
                                                      // omission) so the layout footprint, the
                                                      // Tooltip's own hover region and the
                                                      // enclosing GestureDetector's tap-to-reveal
                                                      // snackbar all still work identically when
                                                      // hidden — only the paint is suppressed.
                                                      child: Opacity(
                                                        opacity:
                                                            alwaysShowTimestamp
                                                            ? 1
                                                            : 0,
                                                        child: withSemanticsId(ChatIds.bcTimestampText, Text(
                                                          timeStr,
                                                          // REQ-L10N-003/REQ-SMALL-003: stable key
                                                          // so tests can target this specific
                                                          // (locale-sensitive) label without a
                                                          // fragile text-content heuristic.
                                                          key: ChatKeys.bcTimestampText,
                                                          style: TextStyle(
                                                            fontSize: 11,
                                                            // REQ-THEME-037/B4: the footer caption
                                                            // paints straight onto the outgoing
                                                            // bubble's own `primary` fill, where
                                                            // `onSurfaceVariant` is all but
                                                            // invisible (measured ~1.45:1) — use
                                                            // the role meant for content on
                                                            // `primary` there. Incoming bubbles
                                                            // keep `onSurfaceVariant` (their fill
                                                            // is `surfaceContainerHighest`).
                                                            color: outgoing
                                                                ? theme
                                                                      .colorScheme
                                                                      .onPrimary
                                                                : theme
                                                                      .colorScheme
                                                                      .onSurfaceVariant,
                                                          ),
                                                        )),
                                                      ),
                                                    ),
                                                    if (selected)
                                                      Padding(
                                                        padding:
                                                            const EdgeInsets.only(
                                                              top: 1,
                                                            ),
                                                        child: Text(
                                                          l10n?.chatViewSelectedLabel ??
                                                              'Selected',
                                                          style: TextStyle(
                                                            fontSize: 9,
                                                            color: theme
                                                                .colorScheme
                                                                .onSurfaceVariant
                                                                .withValues(
                                                                  alpha: 0.7,
                                                                ),
                                                          ),
                                                        ),
                                                      ),
                                                  ],
                                                ),
                                              ),
                                            ),
                                          ),
                                        ),
                                        )),
                                      ),
                                      const SizedBox(width: 4),
                                      // Encryption indicator: small and quiet, on the
                                      // time's own line.
                                      if (encrypted) ...[
                                        Tooltip(
                                          message:
                                              l10n?.chatViewEncryptedTooltip ??
                                              'This message is encrypted end-to-end',
                                          child: Icon(
                                            Icons.lock_outline,
                                            size: 10,
                                            semanticLabel:
                                                l10n?.encrypted ?? 'Encrypted',
                                            // On an outgoing bubble the fill is
                                            // `primary`; content there uses `onPrimary`.
                                            color: outgoing
                                                ? theme.colorScheme.onPrimary
                                                : theme
                                                      .colorScheme
                                                      .onSurfaceVariant,
                                          ),
                                        ),
                                        const SizedBox(width: 4),
                                      ],
                                      // REQ-E2EE-010: visible countdown while a
                                      // self-destruct timer is armed on this message
                                      // and it hasn't expired yet — see
                                      // BCEvent.selfDestructContentKey for the
                                      // client-side convention behind it. Recomputes
                                      // live because ChatController's expiry ticker
                                      // calls notifyListeners() every second while any
                                      // loaded message carries a timer.
                                      if (selfDestructAt != null &&
                                          !event.isSelfDestructExpiredAt(
                                            DateTime.now(),
                                          )) ...[
                                        const SizedBox(width: 4),
                                        Tooltip(
                                          message:
                                              l10n?.chatViewDisappearsAtTooltip(
                                                fullTimestamp(
                                                  selfDestructAt,
                                                  locale,
                                                ),
                                              ) ??
                                              'Disappears at ${fullTimestamp(selfDestructAt, locale)} — '
                                                  'client-side timer, not a server-enforced guarantee',
                                          child: Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              Icon(
                                                Icons.timer_outlined,
                                                size: 11,
                                                color: theme.colorScheme.error
                                                    .withValues(alpha: 0.8),
                                              ),
                                              const SizedBox(width: 2),
                                              Flexible(
                                                child: Text(
                                                  BCMessageBubble.selfDestructCountdownLabel(
                                                    selfDestructAt,
                                                    DateTime.now(),
                                                  ),
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  style: TextStyle(
                                                    fontSize: 10,
                                                    color: theme.colorScheme.error
                                                        .withValues(alpha: 0.8),
                                                  ),
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ],
                                      if (event.isEdited) ...[
                                        const SizedBox(width: 4),
                                        Tooltip(
                                          message: editTimeTooltip != null
                                              ? (l10n?.chatViewEditedAtTooltip(
                                                      editTimeTooltip,
                                                    ) ??
                                                    'This message was edited at $editTimeTooltip')
                                              : (l10n?.chatViewEditedTooltip ??
                                                    'This message was edited'),
                                          child: Semantics(
                                            identifier: ChatIds.xEditHistoryOpen,
                                            child: InkWell(
                                            key: ChatKeys.xEditHistoryOpen,
                                            onTap: () => showEditHistoryDialog(context, event),
                                            child: Container(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 6,
                                              vertical: 1,
                                            ),
                                            decoration: BoxDecoration(
                                              color: theme
                                                  .colorScheme
                                                  .surfaceContainerHigh,
                                              borderRadius:
                                                  BorderRadius.circular(8),
                                            ),
                                            child: Text(
                                              l10n?.chatViewEditedTag ??
                                                  'edited',
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                fontSize: 10,
                                                color: theme
                                                    .colorScheme
                                                    .onSurfaceVariant,
                                              ),
                                            ),
                                          ))),
                                        ),
                                      ],
                                      if (searchHighlight != null &&
                                          searchHighlight!.isNotEmpty) ...[
                                        const SizedBox(width: 4),
                                        // The visible Text below already states this
                                        // badge's meaning, so no Tooltip is needed on
                                        // top of it (a Tooltip repeating a visible
                                        // label is redundant, not additive).
                                        Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 6,
                                            vertical: 1,
                                          ),
                                          decoration: BoxDecoration(
                                            color: theme
                                                .colorScheme
                                                .surfaceContainerHigh,
                                            borderRadius: BorderRadius.circular(
                                              8,
                                            ),
                                          ),
                                          child: Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              Icon(
                                                Icons.search,
                                                size: 10,
                                                color: theme
                                                    .colorScheme
                                                    .onSurfaceVariant,
                                              ),
                                              const SizedBox(width: 2),
                                              Flexible(
                                                child: Text(
                                                  l10n?.chatViewSearchResultBadge ??
                                                      'Search result',
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  style: TextStyle(
                                                    fontSize: 10,
                                                    color: theme
                                                        .colorScheme
                                                        .onSurfaceVariant,
                                                  ),
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ],
                                      if (!outgoing && event.isRemoteDeleted) ...[
                                        const SizedBox(width: 4),
                                        Tooltip(
                                          message:
                                              l10n?.chatViewDeletedBySenderLabel ??
                                              'The sender deleted this on their side',
                                          child: Icon(
                                            Icons.close,
                                            size: 12,
                                            semanticLabel:
                                                l10n?.chatViewDeletedBySenderLabel ??
                                                'The sender deleted this on their side',
                                            color: theme.colorScheme.error,
                                          ),
                                        ),
                                      ],
                                      if (outgoing) ...[
                                        const SizedBox(width: 4),
                                        withTooltipBoundary(Tooltip(
                                          message:
                                              l10n?.chatViewSendStatusTooltip ??
                                              'Send status',
                                          // REQ-THEME-019: was a bare GestureDetector —
                                          // see the timestamp fix above for the full
                                          // rationale.
                                          child:
                                              event.status ==
                                                      BCEventStatus.error &&
                                                  onRetry != null
                                              ? Semantics(
                                                  button: true,
                                                  identifier: ChatIds.messageRetry,
                                                  label:
                                                      l10n?.chatViewNotSentTapToRetry ??
                                                      'Not sent — tap to retry',
                                                  child: Material(
                                                    type: MaterialType
                                                        .transparency,
                                                    child: InkWell(
                                                      onTap: onRetry,
                                                      child: ExcludeSemantics(
                                                        child: Tooltip(
                                                          message:
                                                              l10n?.chatViewNotSentTapToRetry ??
                                                              'Not sent — tap to retry',
                                                          child: StatusIcon(
                                                            event.status,
                                                            color: theme.colorScheme.onPrimary,
                                                            delivery: deliveryState,
                                                            deleted: event.isRemoteDeleted,
                                                          ),
                                                        ),
                                                      ),
                                                    ),
                                                  ),
                                                )
                                              : StatusIcon(event.status, color: theme.colorScheme.onPrimary, delivery: deliveryState, deleted: event.isRemoteDeleted),
                                        )),
                                        if (event.status ==
                                            BCEventStatus.sending) ...[
                                          const SizedBox(width: 3),
                                          Tooltip(
                                            message:
                                                l10n?.chatViewSendingMessageTooltip ??
                                                'Sending this message...',
                                            child: Text(
                                              l10n?.chatViewSendingLabel ??
                                                  'Sending...',
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                fontSize: 9,
                                                color: theme
                                                    .colorScheme
                                                    .onSurfaceVariant
                                                    .withValues(alpha: 0.6),
                                              ),
                                            ),
                                          ),
                                        ],
                                        if (event.status ==
                                                BCEventStatus.error &&
                                            onRetry != null) ...[
                                          const SizedBox(width: 3),
                                          // Visible Text already states this, so no
                                          // Tooltip on top of it (would just repeat
                                          // the same words).
                                          Text(
                                            l10n?.chatViewNotSentTapToRetry ??
                                                'Not sent — tap to retry',
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              fontSize: 9,
                                              color: theme.colorScheme.error
                                                  .withValues(alpha: 0.9),
                                            ),
                                          ),
                                        ],
                                        // REQ-CHAT-064/065: distinct from "Not sent —
                                        // tap to retry" (BCEventStatus.error) on
                                        // purpose — this message hasn't been given up
                                        // on, it's durably queued and will keep being
                                        // retried automatically once the network is
                                        // back, so no retry affordance is offered here.
                                        if (event.status ==
                                            BCEventStatus.queued) ...[
                                          const SizedBox(width: 3),
                                          Semantics(
                                            container: true,
                                            tooltip:
                                                l10n?.chatViewWaitingToSendTooltip ??
                                                'Waiting for a connection — will send automatically',
                                            child: Tooltip(
                                              message:
                                                  l10n?.chatViewWaitingToSendTooltip ??
                                                  'Waiting for a connection — will send automatically',
                                              excludeFromSemantics: true,
                                              child: Text(
                                                l10n?.chatViewWaitingToSend ??
                                                    'Waiting to send…',
                                                overflow: TextOverflow.ellipsis,
                                                style: TextStyle(
                                                  fontSize: 9,
                                                  color: theme
                                                      .colorScheme
                                                      .onSurfaceVariant
                                                      .withValues(alpha: 0.6),
                                                ),
                                              ),
                                            ),
                                          ),
                                        ],
                                        // START_CANCEL_UPLOAD_CONTROL
                                        // purpose: A small X on an own attachment bubble that is still uploading or queued.
                                        // intent: Tapping it takes the send back before it reaches the room (the core
                                        //   removes it from the send queue); see ChatController.cancelUpload.
                                        if (onCancelUpload != null &&
                                            (event.status == BCEventStatus.sending ||
                                                event.status == BCEventStatus.queued)) ...[
                                          const SizedBox(width: 3),
                                          Semantics(
                                            container: true,
                                            child: withSemanticsIdAndTooltip(
                                              ChatIds.cancelUpload,
                                              l10n?.chatViewCancelUpload ?? 'Cancel upload',
                                              Material(
                                                type: MaterialType.transparency,
                                                child: InkResponse(
                                                  key: ChatKeys.cancelUpload,
                                                  onTap: onCancelUpload,
                                                  radius: 14,
                                                  child: Padding(
                                                    padding: const EdgeInsets.all(3),
                                                    child: Icon(
                                                      Icons.close,
                                                      size: 14,
                                                      semanticLabel: l10n?.chatViewCancelUpload ?? 'Cancel upload',
                                                      color: theme.colorScheme.onSurfaceVariant,
                                                    ),
                                                  ),
                                                ),
                                              ),
                                            ),
                                          ),
                                        ],
                                        // END_CANCEL_UPLOAD_CONTROL
                                      ],
                                    ],
                                  ),
                                ),
                              ],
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
                            padding: const EdgeInsets.all(1),
                            child: Icon(
                              Icons.check_circle,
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
          // Previews on: REQ-CHAT-056 — one card per link that has OG data so
          // far, so a message with several links no longer collapses to at
          // most one preview overall.
          //
          // The two cases below used to be one `if (linkPreviewsOn) … else …`
          // wrapping the `for`, which read as intended but did not parse that
          // way: Dart binds a dangling `else` to the nearest `if`, so the
          // `else` attached to `if (pair.og != null)` inside the loop instead.
          // The collapsed hint was therefore unreachable in the very case it
          // exists for (previews off) and could only appear with previews ON,
          // for a link still missing OG data — and even then only when some
          // other link in the same message already had data, since the outer
          // guard required `previewPairs.any((p) => p.og != null)`. Splitting
          // them into two independent, fully-guarded elements says what was
          // meant and cannot rebind.
          if (!isImage && linkPreviewsOn)
            for (final pair in previewPairs)
              if (pair.og != null)
                withContainerSemanticsId(ChatIds.urlPreviewStack, Stack(
                  key: ChatKeys.urlPreviewStack(pair.url),
                  children: [
                    BCUrlPreview(
                      data: pair.og!,
                      resolvedImage: pair.og!.image != null
                          ? resolveMxc(pair.og!.image!)
                          : null,
                    ),
                    Positioned(
                      top: 9,
                      right: 40,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 110),
                        child: Text(
                          l10n?.chatViewSwipeToHideHint ?? 'Swipe to hide',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 10,
                            color: theme.colorScheme.onSurfaceVariant
                                .withValues(alpha: 0.7),
                          ),
                        ),
                      ),
                    ),
                  ],
                )),
          // Previews off: one muted "Show preview · domain" row for the first
          // link, which reveals that single link on demand.
          if (!isImage && !linkPreviewsOn && previewUrl != null)
            CollapsedLinkHint(
              url: previewUrl,
              domain: hostOf(previewUrl),
              ogData: ogData,
              resolvedImage: ogData?.image != null
                  ? resolveMxc(ogData!.image!)
                  : null,
              outgoing: outgoing,
            ),
        ],
      ),
    );

    // Incoming: avatar beside the bubble; later messages of the same run keep
    // the bubble column aligned with a blank slot of the same width.
    Widget result = outgoing
        ? bubble
        : Padding(
            padding: const EdgeInsetsDirectional.only(start: 10),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                grouped ? const SizedBox(width: 50) : avatarWidget,
                Flexible(child: bubble),
              ],
            ),
          );
    if (outgoing && event.status == BCEventStatus.error && onRetry != null) {
      result = Tooltip(
        message:
            l10n?.chatViewTapToRetrySendingTooltip ?? 'Tap to retry sending',
        child: result,
      );
    }
    if (onSelectableTap != null) {
      result = Tooltip(
        message: l10n?.chatViewTapToSelectTextTooltip ?? 'Tap to select text',
        triggerMode: TooltipTriggerMode.longPress,
        child: result,
      );
    }
    if (selected) {
      result = Tooltip(
        message: l10n?.chatViewSelectToCopyTooltip ?? 'Select to copy',
        child: result,
      );
    }
    if (isNew && !highlighted) {
      result = Tooltip(
        message: l10n?.chatViewNewMessageTooltip ?? 'New message',
        child: result,
      );
    }
    if (event.threadRoot != null) {
      result = Tooltip(
        message: event.threadRoot == event.id
            ? (l10n?.chatViewThreadStartTooltip ??
                  'This message is the start of a thread')
            : (l10n?.chatViewThreadPartTooltip ??
                  'This message is part of a thread'),
        child: result,
      );
    }
    final wrapped = searchHighlight == null || searchHighlight!.isEmpty
        ? result
        : Tooltip(
            message: searchMatches > 1
                ? (maybeL10n(context)?.messageSearchMatchedWithCountTooltip(searchHighlight!, searchMatches) ?? 'Matched search: $searchHighlight ($searchMatches matches)')
                : (maybeL10n(context)?.messageSearchMatchedTooltip(searchHighlight!) ?? 'Matched search: $searchHighlight'),
            triggerMode: TooltipTriggerMode.longPress,
            child: result,
          );
    return Focus(
      canRequestFocus: false,
      onKeyEvent: (node, event) {
        if (event is KeyDownEvent &&
            event.logicalKey == LogicalKeyboardKey.keyM &&
            HardwareKeyboard.instance.isControlPressed) {
          _showMenu(context);
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: Semantics(
        identifier: ChatIds.messageBubble,
        container: true,
        child: wrapped,
      ),
    );
  }

  void _showMenu(BuildContext context) {
    // Deferred-loading-safe lookup, same reasoning as build()'s own
    // comment: this file's tests deliberately omit
    // `L10n.localizationsDelegates` from most of their MaterialApp harnesses
    // (see bubbleOf's own comment) to avoid stalling every bare-`pump()`
    // test behind an unresolved async delegate load, so `L10n.of(context)`
    // (force-unwrap) would throw here in the common case, not just on a
    // literal first frame.
    final l10n = Localizations.of<L10n>(context, L10n);
    if (event.status == BCEventStatus.error && onRetry != null) {
      // REQ-MISC-004 (FC #756): this used to be "Retry send" only, with an
      // early `return` that never reached the regular Delete tile further
      // down in this same method — on mobile (long-press is the only path
      // here; onTap also routes error events straight to onRetry, see the
      // GestureDetector above) that left no way at all to delete a failed
      // message, only retry it. A failed-send event is always outgoing
      // (it's this device's own unsent message), so Delete belongs here
      // unconditionally, same as the desktop right-click menu already does
      // for `outgoing` events (see _showMenuAt below).
      showModalBottomSheet(
        context: context,
        builder: (ctx) => SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: const Icon(Icons.refresh),
                title: Text(l10n?.chatViewRetrySendAction ?? 'Retry send'),
                onTap: () {
                  Navigator.pop(ctx);
                  onRetry?.call();
                },
              ),
              Tooltip(
                message:
                    l10n?.chatViewDeleteMessageTooltip ??
                    'Delete this message — this cannot be undone',
                child: ListTile(
                  leading: const Icon(Icons.delete_outline),
                  title: Text(l10n?.delete ?? 'Delete'),
                  onTap: () {
                    Navigator.pop(ctx);
                    onDelete();
                  },
                ),
              ),
            ],
          ),
        ),
      );
      return;
    }
    final displayText =
        event.formattedBody != null && event.formattedBody!.isNotEmpty
        ? stripHtml(event.formattedBody!)
        : (event.body ?? '');
    final formattedBody = event.formattedBody ?? '';
    final hasCodeBlock =
        displayText.contains('```') ||
        formattedBody.contains('<code>') ||
        formattedBody.contains('<pre>');
    final locationLabel =
        event.content?['org.matrix.msc3488.location']?['label']?.toString() ??
        event.content?['label']?.toString() ??
        '';
    // REQ-CHAT-046/REQ-MISC-006: the geo URI this menu's location actions
    // (Copy geo URI/coordinates/location URL, "Open in Maps") operate on —
    // a top-level `geo_uri` for the pre-existing `m.location` msgtype, or
    // ruma's nested `org.matrix.msc3488.location.uri` for an `m.beacon`
    // position update (see the beacon-rendering comment above for why
    // that's a different field name, not just a different path).
    final menuGeoUri = event.messageType == 'm.location'
        ? (event.content?['geo_uri']?.toString() ?? '')
        : (event.content?['org.matrix.msc3488.location']?['uri']?.toString() ??
              '');
    final mimeType = fileMimeType(event);
    showModalBottomSheet(
      context: context,
      // The action list is long and grows as more message types add
      // actions, so the default 9/16-of-the-screen cap clipped it: the
      // items past the cap were unreachable rather than merely scrolled.
      // Measured at 1372px over on a default test surface, and this sheet
      // only got longer. Scrollable now, with the cap kept as a bound so
      // the sheet still fills a short screen top to bottom when it must.
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(ctx).height * 0.9,
          ),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
                  child: Tooltip(
                    message:
                        l10n?.chatViewMessageTypeTooltip(messageTypeLabel(ctx)) ??
                        'Message type: ${messageTypeLabel(ctx)}',
                    child: Text(
                      '${messageTypeLabel(ctx)} · ${fullTimestamp(DateTime.fromMillisecondsSinceEpoch(event.originServerTs).toLocal(), Localizations.localeOf(ctx))}',
                      style: TextStyle(
                        fontSize: 11,
                        color: Theme.of(ctx).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 2, 16, 0),
                  child: Text(
                    l10n?.chatViewLongPressElsewhereHint ??
                        'Long-press elsewhere to select text',
                    style: TextStyle(
                      fontSize: 10,
                      color: Theme.of(ctx).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(0, 8, 0, 8),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Padding(
                        padding: const EdgeInsets.only(bottom: 4),
                        child: Text(
                          l10n?.chatViewQuickReactionsLabel ??
                              'Quick reactions',
                          style: TextStyle(
                            fontSize: 11,
                            color: Theme.of(ctx).colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                        // REQ-THEME-019: each was a bare GestureDetector —
                        // reachable by mouse/touch only, invisible to keyboard
                        // focus traversal. Material + InkWell is focusable and
                        // Enter/Space-activatable by default.
                        children:
                            quickReactions
                                .map<Widget>(
                                  (emoji) => Semantics(
                                    identifier: ChatIds.quickReaction,
                                    button: true,
                                    label:
                                        l10n?.chatViewReactWithLabel(emoji) ??
                                        'React with $emoji',
                                    child: Material(
                                      type: MaterialType.transparency,
                                      shape: const CircleBorder(),
                                      child: InkWell(
                                        customBorder: const CircleBorder(),
                                        onTap: () {
                                          Navigator.pop(ctx);
                                          toggleReaction(context, emoji);
                                        },
                                        child: ExcludeSemantics(
                                          child: Text(
                                            emoji,
                                            style: const TextStyle(
                                              fontSize: 28,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                )
                                .toList()
                              ..add(
                                Tooltip(
                                  message:
                                      l10n?.chatViewMoreReactionsTooltip ??
                                      'More reactions',
                                  child: Semantics(
                                    button: true,
                                    label:
                                        l10n?.chatViewMoreReactionsTooltip ??
                                        'More reactions',
                                    child: Material(
                                      type: MaterialType.transparency,
                                      shape: const CircleBorder(),
                                      child: InkWell(
                                        customBorder: const CircleBorder(),
                                        onTap: () {
                                          Navigator.pop(ctx);
                                          showReactionPicker(context);
                                        },
                                        child: const ExcludeSemantics(
                                          child: Icon(Icons.add, size: 24),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Text(
                    Localizations.of<L10n>(context, L10n)?.messageBubbleFontSizeLabel(fontSizeLabel()) ??
                        'Font: ${fontSizeLabel()}',
                    style: TextStyle(
                      fontSize: 11,
                      color: Theme.of(ctx).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
                const Divider(height: 1),
                Tooltip(
                  message:
                      l10n?.chatViewReactPickerTooltip ??
                      'Opens the reaction picker — pick an emoji to add or remove a reaction',
                  child: ListTile(
                    leading: const Icon(Icons.emoji_emotions),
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
                    leading: const Icon(Icons.reply),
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
                      leading: const Icon(Icons.forum_outlined),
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
                    leading: const Icon(Icons.checklist),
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
                    leading: const Icon(Icons.reply),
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
                    leading: const Icon(Icons.link),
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
                  leading: const Icon(Icons.tag),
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
                  leading: const Icon(Icons.schedule),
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
                // REQ-CHAT-013: sent time + per-recipient read receipts, not
                // just the single send timestamp the header/tooltip already show.
                Tooltip(
                  message:
                      l10n?.chatViewMessageInfoTooltip ??
                      'When this message was sent and who has read it',
                  child: ListTile(
                    leading: const Icon(Icons.info_outline),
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
                  leading: const Icon(Icons.copy),
                  title: Text(l10n?.copy ?? 'Copy'),
                  onTap: () {
                    Clipboard.setData(ClipboardData(text: event.body ?? ''));
                    Navigator.pop(ctx);
                  },
                ),
                ListTile(
                  leading: const Icon(Icons.copy),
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
                    leading: const Icon(Icons.text_fields),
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
                    leading: const Icon(Icons.copy_all),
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
                    leading: const Icon(Icons.text_snippet),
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
                      leading: const Icon(Icons.code),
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
                    leading: const Icon(Icons.code),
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
                    leading: const Icon(Icons.code),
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
                    leading: const Icon(Icons.code),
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
                if (event.messageType == 'm.image')
                  ListTile(
                    leading: const Icon(Icons.link),
                    title: Text(
                      l10n?.chatViewCopyImageUrlAction ?? 'Copy image URL',
                    ),
                    onTap: () {
                      Clipboard.setData(
                        ClipboardData(
                          text: resolveMxc(
                            event.content?['url']?.toString() ?? '',
                          ),
                        ),
                      );
                      Navigator.pop(ctx);
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(
                            l10n?.chatViewImageUrlCopiedMessage ??
                                'Image URL copied',
                          ),
                          duration: Duration(seconds: 2),
                        ),
                      );
                    },
                  ),
                if (event.messageType == 'm.image' &&
                    event.body != null &&
                    event.body!.isNotEmpty &&
                    !isUrl(event.body!))
                  Tooltip(
                    message:
                        l10n?.chatViewCopyAltTextTooltip ??
                        'Copy the image description',
                    child: ListTile(
                      leading: const Icon(Icons.notes),
                      title: Text(
                        l10n?.chatViewCopyAltTextAction ?? 'Copy alt text',
                      ),
                      onTap: () {
                        Clipboard.setData(ClipboardData(text: event.body!));
                        Navigator.pop(ctx);
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text(
                              l10n?.chatViewAltTextCopiedMessage ??
                                  'Alt text copied',
                            ),
                            duration: Duration(seconds: 2),
                          ),
                        );
                      },
                    ),
                  ),
                if (event.messageType == 'm.sticker')
                  Tooltip(
                    message:
                        l10n?.chatViewCopyStickerUrlTooltip ??
                        'Copy the sticker image URL',
                    child: ListTile(
                      leading: const Icon(Icons.image),
                      title: Text(
                        l10n?.chatViewCopyStickerUrlAction ??
                            'Copy sticker URL',
                      ),
                      onTap: () {
                        Clipboard.setData(
                          ClipboardData(
                            text: resolveMxc(
                              event.content?['url']?.toString() ?? '',
                            ),
                          ),
                        );
                        Navigator.pop(ctx);
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text(
                              l10n?.chatViewStickerUrlCopiedMessage ??
                                  'Sticker URL copied',
                            ),
                            duration: Duration(seconds: 2),
                          ),
                        );
                      },
                    ),
                  ),
                if (event.messageType == 'm.sticker')
                  Tooltip(
                    message:
                        l10n?.chatViewSaveStickerTooltip ??
                        'Save this sticker to your personal collection for quick reuse',
                    child: ListTile(
                      leading: const Icon(Icons.bookmark_add_outlined),
                      title: Text(
                        l10n?.chatViewSaveStickerAction ?? 'Save sticker',
                      ),
                      onTap: () async {
                        final url = resolveMxc(
                          event.content?['url']?.toString() ?? '',
                        );
                        Navigator.pop(ctx);
                        if (url.isEmpty) return;
                        final alreadySaved = AppState().savedStickers.contains(
                          url,
                        );
                        await AppState().addSavedSticker(url);
                        if (!context.mounted) return;
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text(
                              alreadySaved
                                  ? (l10n?.messageStickerAlreadySaved ?? 'Already in your saved stickers')
                                  : (l10n?.messageStickerSaved ?? 'Sticker saved'),
                            ),
                            duration: const Duration(seconds: 2),
                          ),
                        );
                      },
                    ),
                  ),
                if (event.messageType == 'm.sticker' &&
                    event.body != null &&
                    event.body!.isNotEmpty &&
                    !isUrl(event.body!))
                  ListTile(
                    leading: const Icon(Icons.notes),
                    title: Text(
                      l10n?.chatViewCopyStickerAltAction ?? 'Copy sticker alt',
                    ),
                    onTap: () {
                      Clipboard.setData(ClipboardData(text: event.body!));
                      Navigator.pop(ctx);
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(
                            l10n?.chatViewStickerAltCopiedMessage ??
                                'Sticker alt copied',
                          ),
                          duration: Duration(seconds: 2),
                        ),
                      );
                    },
                  ),
                if (event.messageType == 'm.audio')
                  ListTile(
                    leading: const Icon(Icons.link),
                    title: Text(
                      l10n?.chatViewCopyAudioUrlAction ?? 'Copy audio URL',
                    ),
                    onTap: () {
                      Clipboard.setData(
                        ClipboardData(
                          text: resolveMxc(
                            event.content?['url']?.toString() ?? '',
                          ),
                        ),
                      );
                      Navigator.pop(ctx);
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(
                            l10n?.chatViewAudioUrlCopiedMessage ??
                                'Audio URL copied',
                          ),
                          duration: Duration(seconds: 2),
                        ),
                      );
                    },
                  ),
                if (event.messageType == 'm.video')
                  ListTile(
                    leading: const Icon(Icons.link),
                    title: Text(
                      l10n?.chatViewCopyVideoUrlAction ?? 'Copy video URL',
                    ),
                    onTap: () {
                      Clipboard.setData(
                        ClipboardData(
                          text: resolveMxc(
                            event.content?['url']?.toString() ?? '',
                          ),
                        ),
                      );
                      Navigator.pop(ctx);
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(
                            l10n?.chatViewVideoUrlCopiedMessage ??
                                'Video URL copied',
                          ),
                          duration: Duration(seconds: 2),
                        ),
                      );
                    },
                  ),
                if (event.messageType == 'm.video')
                  Tooltip(
                    message:
                        l10n?.chatViewDownloadVideoTooltip ??
                        'Downloads and saves the video to your device — the saved path is shown in the confirmation',
                    child: ListTile(
                      leading: const Icon(Icons.download),
                      title: Text(
                        l10n?.chatViewDownloadVideoAction ?? 'Download video',
                      ),
                      onTap: () async {
                        Navigator.pop(ctx);
                        // REQ-MEDIA-013: write the video to device storage from
                        // within the app (matching the "Save image"/"Save file"
                        // actions) instead of only handing the URL off to the
                        // OS/browser via launchUrl.
                        try {
                          final String path;
                          final file = event.content?['file'];
                          if (file is Map) {
                            final decryptedPath =
                                await EncryptedMediaCache.resolve(
                                  event.id,
                                  file.cast<String, dynamic>(),
                                );
                            if (decryptedPath == null)
                              throw Exception('decrypt failed');
                            path = await saveLocalFileToDisk(
                              decryptedPath,
                              extensionHint: '.mp4',
                              suggestedName: event.body,
                            );
                          } else {
                            final url = resolveMxc(
                              event.content?['url']?.toString() ?? '',
                            );
                            path = await saveImageToDisk(url);
                          }
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(content: Text(Localizations.of<L10n>(context, L10n)?.imagePreviewSavedTo(path) ?? 'Saved to $path')),
                            );
                          }
                        } catch (e) {
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(content: Text(Localizations.of<L10n>(context, L10n)?.messageBubbleSaveFailed('$e') ?? 'Failed to save: $e')),
                            );
                          }
                        }
                      },
                    ),
                  ),
                // REQ-CHAT-046/REQ-MISC-006: this block used to be gated on
                // `m.location` alone — extended to `m.beacon` position updates
                // too (their geo URI lives at a different content path, ruma's
                // nested `org.matrix.msc3488.location.uri` rather than a
                // top-level `geo_uri` key; see [menuGeoUri] and
                // message_bubble.dart's own beacon-rendering comment for why).
                if (event.messageType == 'm.location' ||
                    beaconEventTypes.contains(event.eventType)) ...[
                  Tooltip(
                    message:
                        l10n?.chatViewCopyGeoUriTooltip ?? 'Copy the geo link',
                    child: ListTile(
                      leading: const Icon(Icons.my_location),
                      title: Text(
                        l10n?.chatViewCopyGeoUriAction ?? 'Copy geo URI',
                      ),
                      onTap: () {
                        Clipboard.setData(ClipboardData(text: menuGeoUri));
                        Navigator.pop(ctx);
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text(
                              l10n?.chatViewGeoUriCopiedMessage ??
                                  'Geo URI copied',
                            ),
                            duration: Duration(seconds: 2),
                          ),
                        );
                      },
                    ),
                  ),
                  ListTile(
                    leading: const Icon(Icons.my_location),
                    title: Text(
                      l10n?.chatViewCopyCoordinatesAction ?? 'Copy coordinates',
                    ),
                    onTap: () {
                      Clipboard.setData(ClipboardData(text: menuGeoUri));
                      Navigator.pop(ctx);
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(
                            l10n?.chatViewCoordinatesCopiedMessage ??
                                'Coordinates copied',
                          ),
                          duration: Duration(seconds: 2),
                        ),
                      );
                    },
                  ),
                  if (locationLabel.isNotEmpty)
                    ListTile(
                      leading: const Icon(Icons.label_outline),
                      title: Text(
                        l10n?.chatViewCopyLocationLabelAction ??
                            'Copy location label',
                      ),
                      onTap: () {
                        Clipboard.setData(ClipboardData(text: locationLabel));
                        Navigator.pop(ctx);
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text(
                              l10n?.chatViewLocationLabelCopiedMessage ??
                                  'Location label copied',
                            ),
                            duration: Duration(seconds: 2),
                          ),
                        );
                      },
                    ),
                  Tooltip(
                    message:
                        l10n?.chatViewCopyLocationUrlTooltip ??
                        'Copy the map link',
                    child: ListTile(
                      leading: const Icon(Icons.link),
                      title: Text(
                        l10n?.chatViewCopyLocationUrlAction ??
                            'Copy location URL',
                      ),
                      onTap: () {
                        Clipboard.setData(
                          ClipboardData(text: osmUrl(menuGeoUri)),
                        );
                        Navigator.pop(ctx);
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text(
                              l10n?.chatViewLocationUrlCopiedMessage ??
                                  'Location URL copied',
                            ),
                            duration: Duration(seconds: 2),
                          ),
                        );
                      },
                    ),
                  ),
                  // REQ-CHAT-046/REQ-MISC-006: the primary way to view a
                  // location is now tapping the bubble itself (opens the
                  // in-app map — see LocationContent's `onTap`); this stays
                  // as the explicit "still open externally too" action, same
                  // as this app already offers for other media (e.g. a
                  // video's fallback external-player launch).
                  ListTile(
                    leading: const Icon(Icons.map),
                    title: Text(l10n?.openInMaps ?? 'Open in Maps'),
                    onTap: () {
                      Navigator.pop(ctx);
                      openOsm(menuGeoUri);
                    },
                  ),
                ],
                ListTile(
                  leading: const Icon(Icons.person),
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
                    leading: const Icon(Icons.format_quote),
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
                            '> [${event.body ?? 'File'}](${resolveMxc(event.content?['url']?.toString() ?? '')})';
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
                      leading: const Icon(Icons.alternate_email),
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
                      leading: const Icon(Icons.person),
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
                      leading: const Icon(Icons.alternate_email_outlined),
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
                    leading: const Icon(Icons.dns),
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
                    leading: const Icon(Icons.translate),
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
                    leading: const Icon(Icons.lock_outline),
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
                      leading: const Icon(Icons.flag),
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
                    leading: const Icon(Icons.code),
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
                    leading: const Icon(Icons.push_pin),
                    title: Text(l10n?.chatViewPinUnpinItem ?? 'Pin/Unpin'),
                    onTap: () {
                      Navigator.pop(ctx);
                      onPin?.call();
                    },
                  ),
                ),
                if (event.messageType == 'm.file') ...[
                  // Visible ListTile title already states this, so no Tooltip
                  // on top of it (would just repeat the same words).
                  ListTile(
                    leading: const Icon(Icons.link),
                    title: Text(
                      l10n?.chatViewCopyFileUrlAction ?? 'Copy file URL',
                    ),
                    onTap: () {
                      Clipboard.setData(
                        ClipboardData(
                          text: resolveMxc(
                            event.content?['url']?.toString() ?? '',
                          ),
                        ),
                      );
                      Navigator.pop(ctx);
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(
                            l10n?.chatViewFileUrlCopied ?? 'File URL copied',
                          ),
                          duration: const Duration(seconds: 2),
                        ),
                      );
                    },
                  ),
                  ListTile(
                    leading: const Icon(Icons.open_in_new),
                    title: Text(l10n?.open ?? 'Open'),
                    onTap: () async {
                      Navigator.pop(ctx);
                      final file = event.content?['file'];
                      if (file is Map) {
                        final path = await EncryptedMediaCache.resolve(
                          event.id,
                          file.cast<String, dynamic>(),
                        );
                        if (path != null) await launchUrl(Uri.file(path));
                        return;
                      }
                      final url = resolveMxc(
                        event.content?['url']?.toString() ?? '',
                      );
                      if (await canLaunchUrl(Uri.parse(url)))
                        await launchUrl(Uri.parse(url));
                    },
                  ),
                  Tooltip(
                    message:
                        l10n?.chatViewSaveFileTooltip ??
                        'Downloads and saves the file to your device — the saved path is shown in the confirmation',
                    child: ListTile(
                      leading: const Icon(Icons.download),
                      title: Text(l10n?.saveFile ?? 'Save file'),
                      onTap: () async {
                        Navigator.pop(ctx);
                        try {
                          final String path;
                          final file = event.content?['file'];
                          if (file is Map) {
                            final decryptedPath =
                                await EncryptedMediaCache.resolve(
                                  event.id,
                                  file.cast<String, dynamic>(),
                                );
                            if (decryptedPath == null)
                              throw Exception('decrypt failed');
                            path = await saveLocalFileToDisk(
                              decryptedPath,
                              suggestedName: event.body,
                            );
                          } else {
                            final url = resolveMxc(
                              event.content?['url']?.toString() ?? '',
                            );
                            path = await saveImageToDisk(url);
                          }
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(content: Text(Localizations.of<L10n>(context, L10n)?.imagePreviewSavedTo(path) ?? 'Saved to $path')),
                            );
                          }
                        } catch (e) {
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(content: Text(Localizations.of<L10n>(context, L10n)?.messageBubbleSaveFailed('$e') ?? 'Failed to save: $e')),
                            );
                          }
                        }
                      },
                    ),
                  ),
                  if (mimeType.isNotEmpty)
                    ListTile(
                      leading: const Icon(Icons.info),
                      title: Text(
                        l10n?.chatViewCopyMimeTypeAction ?? 'Copy MIME type',
                      ),
                      onTap: () {
                        Clipboard.setData(ClipboardData(text: mimeType));
                        Navigator.pop(ctx);
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text(
                              l10n?.chatViewMimeTypeCopiedMessage ??
                                  'MIME type copied',
                            ),
                            duration: Duration(seconds: 2),
                          ),
                        );
                      },
                    ),
                ],
                Tooltip(
                  message:
                      l10n?.chatViewForwardTooltip ?? 'Forward this message',
                  child: ListTile(
                    leading: const Icon(Icons.forward),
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
                        leading: const Icon(Icons.edit),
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
                    leading: const Icon(Icons.visibility_off_outlined),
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
                        leading: const Icon(Icons.delete_outline),
                        title: Text(l10n?.delete ?? 'Delete'),
                        onTap: () {
                          Navigator.pop(ctx);
                          onDelete();
                        },
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// Desktop right-click context menu at the cursor (FC #2870).
  Future<void> _showMenuAt(BuildContext context, Offset position) async {
    final l10n = Localizations.of<L10n>(context, L10n);
    final entries = <PopupMenuEntry<String>>[
      PopupMenuItem(
        value: 'reply',
        child: ListTile(
          leading: Icon(Icons.reply),
          title: Text(l10n?.reply ?? 'Reply'),
          dense: true,
        ),
      ),
      PopupMenuItem(
        value: 'react',
        child: ListTile(
          leading: Icon(Icons.emoji_emotions_outlined),
          title: Text(l10n?.chatViewReactAction ?? 'React'),
          dense: true,
        ),
      ),
      PopupMenuItem(
        value: 'replyprivate',
        child: ListTile(
          leading: Icon(Icons.lock_outline),
          title: Text(l10n?.chatViewReplyPrivatelyTooltip ?? 'Reply privately'),
          dense: true,
        ),
      ),
      PopupMenuItem(
        value: 'copy',
        child: ListTile(
          leading: Icon(Icons.copy),
          title: Text(l10n?.copy ?? 'Copy'),
          dense: true,
        ),
      ),
      if (event.senderId != null)
        PopupMenuItem(
          value: 'copymention',
          child: ListTile(
            leading: Icon(Icons.alternate_email),
            title: Text(l10n?.memberListCopyMention ?? 'Copy mention'),
            dense: true,
          ),
        ),
      if ((event.senderName ?? event.senderId) != null)
        PopupMenuItem(
          value: 'copysender',
          child: ListTile(
            leading: Icon(Icons.person),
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
            leading: Icon(Icons.alternate_email_outlined),
            title: Text(l10n?.chatViewCopySenderIdAction ?? 'Copy sender ID'),
            dense: true,
          ),
        ),
      if (event.messageType == 'm.file')
        PopupMenuItem(
          value: 'open',
          child: ListTile(
            leading: Icon(Icons.open_in_new),
            title: Text(l10n?.open ?? 'Open'),
            dense: true,
          ),
        ),
      if (isImage || event.messageType == 'm.image')
        PopupMenuItem(
          value: 'copyurl',
          child: ListTile(
            leading: Icon(Icons.copy),
            title: Text(l10n?.chatViewCopyImageUrlAction ?? 'Copy image URL'),
            dense: true,
          ),
        ),
      PopupMenuItem(
        value: 'permalink',
        child: ListTile(
          leading: Icon(Icons.link),
          title: Text(l10n?.chatViewPermalinkAction ?? 'Permalink'),
          dense: true,
        ),
      ),
      PopupMenuItem(
        value: 'profile',
        child: ListTile(
          leading: Icon(Icons.person),
          title: Text(l10n?.chatViewViewProfileAction ?? 'View profile'),
          dense: true,
        ),
      ),
      PopupMenuItem(
        value: 'pin',
        child: ListTile(
          leading: Icon(Icons.push_pin),
          title: Text(l10n?.chatViewPinUnpinItem ?? 'Pin/Unpin'),
          dense: true,
        ),
      ),
      PopupMenuItem(
        value: 'source',
        child: ListTile(
          leading: Icon(Icons.code),
          title: Text(l10n?.chatViewViewSourceAction ?? 'View source'),
          dense: true,
        ),
      ),
      PopupMenuItem(
        value: 'forward',
        child: ListTile(
          leading: Icon(Icons.forward),
          title: Text(l10n?.forward ?? 'Forward'),
          dense: true,
        ),
      ),
      if (outgoing)
        PopupMenuItem(
          value: 'edit',
          // REQ-MEDIA-044: same "Edit caption" vs "Edit" split as the
          // mobile long-press sheet (_showMenu above) — a media message's
          // edit only ever changes its caption, never the attachment.
          child: ListTile(
            leading: const Icon(Icons.edit),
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
            leading: const Icon(Icons.visibility_off_outlined),
            title: Text(l10n?.chatViewHideForMeAction ?? 'Delete for me'),
            dense: true,
          ),
        ),
      if (outgoing || canRedactOthers)
        PopupMenuItem(
          value: 'delete',
          child: ListTile(
            leading: Icon(Icons.delete_outline),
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
