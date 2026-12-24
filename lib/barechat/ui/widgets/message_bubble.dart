// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_MESSAGE_BUBBLE
/// purpose: Message bubble widget with reactions, status, read marker, and context menu.
/// Extracted from chat_view.dart to reduce file size.
// END_MESSAGE_BUBBLE
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:barechat/barechat/features/dev_media_seek.dart';
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/ui/widgets/bubble_shape.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/features/encrypted_media.dart';
import 'package:barechat/barechat/features/image_download.dart';
import 'package:barechat/barechat/features/long_press_timeout.dart';
import 'package:barechat/barechat/features/motion_prefs.dart';
import 'package:barechat/barechat/features/video_thumbnailer.dart';
import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:barechat/barechat/generated/settings.g.dart';
import 'package:barechat/barechat/ui/chat_controller.dart'
    show kMediaEditMsgTypes;
import 'package:barechat/barechat/ui/utils.dart';
import 'package:barechat/barechat/ui/widgets/bc_avatar.dart';
import 'package:barechat/barechat/ui/widgets/bc_hover_tip.dart';
import 'package:barechat/barechat/ui/widgets/bc_long_press.dart';
import 'package:barechat/barechat/ui/widgets/emoji_picker.dart';
import 'package:barechat/barechat/ui/widgets/poll_view.dart';
import 'package:barechat/barechat/ui/widgets/url_preview.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/barechat/ui/maybe_l10n.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart' show kLongPressTimeout;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
// Prefixed: intl exports its own TextDirection, which would otherwise
// collide with dart:ui/material's TextDirection (already used unqualified
// throughout this file for RTL/LTR text rendering).
import 'package:intl/intl.dart' as intl;
import 'package:barechat/barechat/ui/generated/keys.g.dart' show ChatIds, ChatKeys;
import 'package:barechat/barechat/features/video_note.dart' show isVideoNoteContent;
import 'package:barechat/barechat/ui/widgets/video_note_bubble.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:barechat/barechat/ui/room_location.dart';

/// Build a matrix.to permalink for a room, or (when [eventId] is given) a
/// specific event inside it. REQ-ROOM-012: the room-only form (no event id)
/// is what the composer's `@`-autocomplete inserts when a room/space
/// suggestion is picked (chat_view.dart's `_acceptSuggestion`) — reusing
/// this same permalink convention rather than hand-rolling a second one.
String permalinkFor(String roomId, [String? eventId]) => eventId == null
    ? 'https://matrix.to/#/$roomId'
    : 'https://matrix.to/#/$roomId/$eventId';

/// Parses a matrix.to permalink into its room id and (if present) event
/// id, or null if [url] isn't one. Handles both `matrix.to/#/<roomId>` and
/// `matrix.to/#/<roomId>/<eventId>` — including a trailing `?via=<server>`
/// on the event id, which the permalink spec allows and which is not part
/// of the event id itself (stripped here, same as ruma/other Matrix
/// clients do when resolving one). A top-level, pure function — like
/// [permalinkFor] above — so it's directly unit-testable without a widget;
/// see test/barechat/permalink_test.dart.
({String roomId, String? eventId})? matrixToTarget(String url) {
  final uri = Uri.tryParse(url);
  if (uri == null ||
      uri.host != 'matrix.to' ||
      uri.path != '/' ||
      uri.fragment.isEmpty ||
      !uri.fragment.startsWith('/')) {
    return null;
  }
  final parts = uri.fragment.split('/');
  if (parts.length < 2 || parts[1].isEmpty) return null;
  String? eventId;
  if (parts.length > 2 && parts[2].isNotEmpty) {
    final stripped = parts[2].split('?').first;
    if (stripped.isNotEmpty) eventId = stripped;
  }
  return (roomId: parts[1], eventId: eventId);
}

/// REQ-CHAT-039: true exactly when a parsed matrix.to permalink ([parsed],
/// via [matrixToTarget]) names a specific event inside [currentRoomId] — the
/// room already on screen. [BCMessageBubble._openUrl] uses this to decide
/// whether to jump in place (via `onJumpToEvent`, re-armable so the exact
/// same link can be clicked again and still jump) instead of navigating via
/// `context.go()`, which only resets the *initial-open* jump's one-shot
/// state on a real room change — clicking the same permalink a second time
/// while already viewing that room would otherwise silently do nothing.
/// Pulled out as a pure function (unlike the rest of `_openUrl`, which needs
/// a live `BareChatBackend().rooms` membership check first) so this
/// decision is unit-testable without a live backend or room list.
bool permalinkTargetsCurrentRoomEvent(
  ({String roomId, String? eventId}) parsed,
  String currentRoomId,
) => parsed.roomId == currentRoomId && parsed.eventId != null;

class BCMessageBubble extends StatelessWidget {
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
  /// see [_HoverSelectRegion]) so a user isn't forced to activate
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

  const BCMessageBubble({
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
    this.deliveryState = BCDeliveryState.sent,
    this.highlighted = false,
    this.canRedactOthers = false,
    this.isPinned = false,
    this.isDirectRoom = false,
    this.customEmoji = const {},
  });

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
    // then. `_relativeTime`/`discordStyleTimestamp` below fall back to the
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
        : _relativeTime(time, locale, l10n);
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
    final editTimeTooltip = _editTimeTooltip(locale);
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
        ? _countOccurrences(displayBody, searchHighlight!)
        : 0;
    final onlyEmoji = _isOnlyEmoji(displayBody);
    final linkPreviewsOn = AppState().boolOf(SettingKeys.linkPreviews);
    // REQ-CHAT-056: every http(s) link in the body, paired with its fetched
    // OGData when available (null while still loading/failed — same
    // "don't show a card until we actually have something" behavior the
    // single-link version had). previewUrl/ogData keep their old singular
    // meaning (the first link) for the linkPreviews-off collapsed-hint path
    // below, which still only ever shows one link's hint.
    final previewUrls = _allUrls(displayBody);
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
        : _senderColor(event.senderId, BCPalette.of(context));
    // REQ-CHAT-038 (issue #2116): a DM's own header already identifies who
    // you're talking to, so the "via <bridge>" tag on every single message
    // is just noise there — only shown outside direct chats.
    final bridgeName = isDirectRoom ? null : _bridgeName(event);
    final fileMeta = _fileMeta(event);
    final fileExt = _extBadge(event.body);
    final mimeType = _fileMimeType(event);
    final sizeInfo = event.content?['info']?['size'];
    final fileSizeText = sizeInfo is num ? _formatSize(sizeInfo) : '';
    final fileIconColor =
        _fileTypeColor(mimeType, event.body ?? '', BCPalette.of(context)) ??
        (outgoing ? theme.colorScheme.onPrimary : theme.colorScheme.primary);
    final isMediaFile = _fileTypeColor(mimeType, event.body ?? '', BCPalette.of(context)) != null;
    final imageCount = _imageCount(event);
    final imageContent = isImage && (imageUrl != null || imageFile != null)
        ? _stickerSemantics(
            l10n,
            _fileTooltip(
            event.messageType == 'm.sticker' ? _stickerName() : _imageAltText(),
            _ImageContent(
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
                  : _imageAltText(),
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
            videoUrl: _videoFile() == null
                ? resolveMxc(event.content?['url']?.toString() ?? '')
                : null,
            videoFile: _videoFile(),
            jobId: event.id,
            thumbnailUrl: _videoThumbnailUrl(),
            thumbnailFile: _videoThumbnailFile(),
            durationSeconds: _videoDurationSeconds(event),
          )
        : event.messageType == 'm.video'
        ? _VideoContent(
            thumbnailUrl: _videoThumbnailUrl(),
            thumbnailFile: _videoThumbnailFile(),
            jobId: '${event.id}:thumb',
            aspectRatio: _videoAspectRatio(),
            durationSeconds: _videoDurationSeconds(event),
            onTap: () => _openVideoFullscreen(context),
            name: _imageAltText(),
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
          message: _avatarSemanticsLabel(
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
          child: _AvatarFocusRing(
            semanticsButton: onViewProfile != null,
            semanticsLabel: _avatarSemanticsLabel(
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
            // requirement. `_AvatarFocusRing` below paints an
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
                          color: _senderColor(event.senderId, BCPalette.of(context)),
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
          _SwipeToReplyGesture(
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
                  _toggleReaction(context, '👍');
                }
              },
              child: Opacity(
                opacity: outgoing && event.status == BCEventStatus.sending
                    ? 0.7
                    : 1.0,
                // REQ-CHAT-033: reveal a hover checkbox (desktop/mouse only —
                // see _HoverSelectRegion) so a message can be selected without
                // first activating selection mode globally via the toolbar
                // toggle/keyboard shortcut. Only offered when not already in
                // selection mode (onMessageTap is how that's expressed here —
                // see BCMessageBubble.onMessageTap's use in chat_view.dart)
                // and when the caller actually wired one up.
                child: _HoverSelectRegion(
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
                              ? (_isUnsupported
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
                        child: _TimeHitSurface(child: SelectionArea(
                          // The app's own message panel handles right-click and
                          // long-press; on desktop the stock selection menu
                          // ("Select all") would open on top of it.
                          contextMenuBuilder: (ctx, state) => _isDesktop
                              ? const SizedBox.shrink()
                              : AdaptiveTextSelectionToolbar.selectableRegion(
                                  selectableRegionState: state,
                                ),
                          child: _constrainedBubble(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                if (_isForwarded)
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
                                if (!_isRedacted &&
                                    event.threadRoot != null &&
                                    lookupEvent != null)
                                  ..._replyQuote(theme, context),
                                if (_isRedacted)
                                  _redactedBody(theme, l10n)
                                else if (_isDecryptFailure)
                                  _decryptFailureBody(theme, context)
                                else if (_isUnsupported)
                                  _unsupportedBody(theme, context)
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
                                            _stickerCaption(theme, context),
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
                                  _imageWithoutSourceBody(theme, context)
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
                                      _audioCaption(theme, context),
                                      if (_isDefaultVoiceBody)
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
                                              if (_audioDurationSeconds(
                                                    event,
                                                  ) !=
                                                  null) ...[
                                                const SizedBox(width: 4),
                                                withTooltipBoundary(Tooltip(
                                                  message:
                                                      l10n?.chatViewDurationTooltip ??
                                                      'Duration',
                                                  child: Text(
                                                    '· ${_audioDurationSeconds(event)}s',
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
                                      _AudioMessagePlayer(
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
                                        duration: _audioDuration(event),
                                        durationSeconds: _audioDurationSeconds(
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
                                          _imageAltText() != null) ...[
                                        const SizedBox(height: 2),
                                        Padding(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 8,
                                          ),
                                          child: Text(
                                            _imageAltText()!,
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
                                  _LocationContent(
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
                                    // navigation IconButton inside _LocationContent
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
                                  _codeBody(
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
                                            ..._linkifyWithEmoji(
                                              displayBody,
                                              _bodyStyle(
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
                                                _bodyStyle(
                                                  theme,
                                                  displayBody,
                                                ).copyWith(
                                                  color: outgoing
                                                      ? null
                                                      : theme
                                                            .colorScheme
                                                            .onSurfaceVariant,
                                                ),
                                                imageSpan: _htmlImageSpan,
                                                linkColor: BCPalette.of(
                                                  context,
                                                ).blue,
                                              ),
                                            ),
                                          )
                                        : _ExpandableText(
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
                                            style: _bodyStyle(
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
                                  _codeBody(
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
                                            imageSpan: _htmlImageSpan,
                                          ),
                                        ),
                                      ),
                                    ),
                                  )
                                else if (displaySpans != null &&
                                    displaySpans.any(
                                      (s) => s.style?.fontFamily == 'monospace',
                                    ))
                                  _codeBody(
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
                                else if (_beaconInfoEventTypes.contains(
                                  event.eventType,
                                ))
                                  _BeaconInfoContent(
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
                                // `m.location` pin ([_LocationContent]), plus a "LIVE"
                                // tag so it doesn't read as just another static pin.
                                else if (_beaconEventTypes.contains(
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
                                      _LocationContent(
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
                                  _codeBody(
                                    RichText(
                                      text: TextSpan(
                                        children: _revealableSpoilerSpans(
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
                                  _codeBody(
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
                                                children: _highlightSpans(
                                                  displayBody,
                                                  searchHighlight!,
                                                  _bodyStyle(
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
                                else if (_linkRegExp.hasMatch(displayBody) ||
                                    hasCustomEmojiMatch(
                                      displayBody,
                                      customEmoji,
                                    ))
                                  _codeBody(
                                    RichText(
                                      text: TextSpan(
                                        children: _linkifyWithEmoji(
                                          displayBody,
                                          _bodyStyle(theme, displayBody),
                                          context,
                                        ),
                                      ),
                                    ),
                                  )
                                else
                                  _codeBody(
                                    _bodyStatsHint(
                                      l10n,
                                      _emojiOnlyTooltip(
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
                                                style: _bodyStyle(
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
                                                child: _ExpandableText(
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
                                                  style: _bodyStyle(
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
                                          children: _buildReactionChips(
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
                                                      : ' \u00b7 ${_fullTimestamp(DateTime.fromMillisecondsSinceEpoch(threadLastReply!.originServerTs).toLocal(), locale)}') +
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
                                if (!_isRedacted)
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
                                      if (_mentionsMe) ...[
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
                                        child: _TimeHitAnchor(child: Semantics(
                                        button: true,
                                        // The raw event ID is deliberately not
                                        // part of the spoken label; it stays in
                                        // the visual hover tooltip below.
                                        label:
                                            (outgoing
                                                ? l10n?.chatViewSentTimestampDetailsLabel(
                                                    _fullTimestamp(
                                                          fullTs,
                                                          locale,
                                                        ) +
                                                        editedSuffix,
                                                  )
                                                : l10n?.chatViewReceivedTimestampDetailsLabel(
                                                    _fullTimestamp(
                                                          fullTs,
                                                          locale,
                                                        ) +
                                                        editedSuffix,
                                                  )) ??
                                            '${outgoing ? 'Sent' : 'Received'} ${_fullTimestamp(fullTs, locale) + editedSuffix}',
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
                                                                  _fullTimestamp(
                                                                        fullTs,
                                                                        locale,
                                                                      ) +
                                                                      editedSuffix,
                                                                  event.id,
                                                                )
                                                              : l10n?.chatViewReceivedTimestampTooltip(
                                                                  _fullTimestamp(
                                                                        fullTs,
                                                                        locale,
                                                                      ) +
                                                                      editedSuffix,
                                                                  event.id,
                                                                )) ??
                                                          '${outgoing ? 'Sent' : 'Received'} ${_fullTimestamp(fullTs, locale) + editedSuffix}\nID: ${event.id}',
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
                                                _fullTimestamp(
                                                  selfDestructAt,
                                                  locale,
                                                ),
                                              ) ??
                                              'Disappears at ${_fullTimestamp(selfDestructAt, locale)} — '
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
                                                          child: _StatusIcon(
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
                                              : _StatusIcon(event.status, color: theme.colorScheme.onPrimary, delivery: deliveryState, deleted: event.isRemoteDeleted),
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
            _CollapsedLinkHint(
              url: previewUrl,
              domain: _hostOf(previewUrl),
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

  /// True when this message should render as removed (redacted event).
  /// The core's `redacted` flag is the only source of truth for message
  /// content; the one extra clause is the `m.room.redaction` marker event
  /// itself. A body that merely reads "~redacted~" is ordinary text.
  bool get _isRedacted => event.redacted || event.isRedaction;

  /// Formatted edit time for the 'edited' chip tooltip, or null when the
  /// edit carries no timestamp. Matrix stores the replacement body under
  /// `content['m.new_content']`, which has no timestamp field, so this is
  /// normally null and the tooltip keeps its plain 'This message was edited'.
  String? _editTimeTooltip(Locale locale) {
    final newContent = event.content?['m.new_content'];
    final ts = newContent is Map ? newContent['timestamp'] : null;
    if (ts is! num || ts.toInt() <= 0) return null;
    return _fullTimestamp(
      DateTime.fromMillisecondsSinceEpoch(ts.toInt()),
      locale,
    );
  }

  /// Heuristic for a forwarded message: content carries an `m.forward`
  /// sentinel under `m.relates_to`, the legacy `io.element.forward` marker,
  /// or a `<tg-forward>` tag (REQ-CHAT-022, issues #655/#730) — the
  /// Telegram bridge's own convention for marking a forwarded message,
  /// embedded directly in `formatted_body` rather than as a relation.
  bool get _isForwarded {
    final content = event.content;
    if (content == null) return false;
    final relatesTo = content['m.relates_to'];
    if (relatesTo is Map && relatesTo['m.forward'] != null) return true;
    if (content.containsKey('io.element.forward') == true) return true;
    final formatted = event.formattedBody;
    return formatted != null && formatted.toLowerCase().contains('<tg-forward');
  }

  /// True when the message body contains the current user's full Matrix ID
  /// (e.g. '@alice:example.org') — i.e. this message mentions the logged-in
  /// user. Mentions inside the user's own outgoing messages are ignored, and
  /// the sender is never treated as mentioning themselves.
  bool get _mentionsMe {
    final myId = BareChatBackend().userId;
    if (myId == null || myId.isEmpty) return false;
    if (outgoing || event.senderId == myId) return false;
    final hasFormatted =
        event.formattedBody != null && event.formattedBody!.isNotEmpty;
    final body = hasFormatted
        ? stripHtml(event.formattedBody!)
        : (event.body ?? '');
    return body.contains(myId);
  }

  /// True when the message body carries a code block: markdown fences (```)
  /// or HTML <code>/<pre> in the formatted body.
  bool get _hasCodeBlock {
    final displayText =
        event.formattedBody != null && event.formattedBody!.isNotEmpty
        ? stripHtml(event.formattedBody!)
        : (event.body ?? '');
    final formattedBody = event.formattedBody ?? '';
    return displayText.contains('```') ||
        formattedBody.contains('<code>') ||
        formattedBody.contains('<pre>');
  }

  /// Wrap a code-block body in a subtle background container with a
  /// "Copy code" button beneath it; non-code bodies pass through unchanged.
  Widget _codeBody(Widget child) {
    if (!_hasCodeBlock) return child;
    return _CodeBlock(
      copyText: event.body ?? '',
      language: _codeLanguage(event.formattedBody ?? ''),
      child: child,
    );
  }

  /// Extract the language from a `<pre><code class="language-...">` block in
  /// the formatted body, or null when no known language is annotated.
  static String? _codeLanguage(String formattedBody) {
    final match = RegExp(
      "<code[^>]*\\bclass=[\"']language-([A-Za-z0-9_+-]+)",
    ).firstMatch(formattedBody);
    final lang = match?.group(1);
    if (lang == null || lang.isEmpty) return null;
    return lang;
  }

  /// Message `msgtype` values the bubble renders natively. Anything with an
  /// unknown msgtype and an unknown event type falls back to a muted
  /// "Unsupported message type" placeholder instead of the raw body.
  static const _knownMessageTypes = <String>{
    'm.text',
    'm.image',
    'm.file',
    'm.audio',
    'm.video',
    'm.location',
    'm.sticker',
    'm.emote',
    'm.notice',
  };

  /// Event types with dedicated rendering elsewhere (reactions/polls are
  /// handled outside the bubble, redactions before the message body).
  ///
  /// REQ-CHAT-046/REQ-MISC-006: MSC3489's live-location beacon pair. Both
  /// the still-unstable wire type ruma actually sends
  /// (`org.matrix.msc3672.*` — see the Rust doc comments on
  /// `barechat_start_location_beacon` et al. for why) and the eventually-
  /// stable `m.beacon*` alias are recognized, so this keeps working once
  /// MSC3489 (or whichever homeserver/client sends it) moves to the stable
  /// name without a client-side change.
  static const _knownEventTypes = <String>{
    'm.reaction',
    'm.poll.start',
    'm.room.redaction',
    'm.room.redacted',
    'org.matrix.msc3672.beacon_info',
    'm.beacon_info',
    'org.matrix.msc3672.beacon',
    'm.beacon',
  };

  static const _beaconInfoEventTypes = <String>{
    'org.matrix.msc3672.beacon_info',
    'm.beacon_info',
  };
  static const _beaconEventTypes = <String>{
    'org.matrix.msc3672.beacon',
    'm.beacon',
  };

  /// True when the event is an encrypted message that could not be decrypted
  /// — the SDK delivered the ciphertext but no usable key. Visually
  /// distinguishable from "Unsupported message type" so the user knows this
  /// is a security/keys issue, not a feature gap (REQ-E2EE, e2ee-keys).
  ///
  /// ux-finding: this used to require `body.contains('Unable to decrypt')` —
  /// the body convention of the upstream dart-matrix SDK, which this app's
  /// Rust core does not follow. `timeline_event_to_json`/
  /// `raw_timeline_to_json` (native/barechat_core/src/lib.rs) deliver an
  /// undecrypted event as its RAW form: `event_type` stays `m.room.encrypted`
  /// and the megolm content carries `ciphertext` — no `body`, no `msgtype`
  /// (both serialize to empty strings in BCEvent). A *successfully*
  /// decrypted event arrives with its INNER type (m.room.message etc.) and
  /// populated fields, so `m.room.encrypted` + empty msgtype/body here can
  /// only be a decrypt failure. The old body-sniffing kept as a belt-and-
  /// braces alternative trigger.
  bool get _isDecryptFailure {
    if (event.eventType != 'm.room.encrypted') return false;
    if (event.body?.contains('Unable to decrypt') == true) return true;
    final mt = event.messageType;
    final noMsgtype = mt == null || mt.isEmpty;
    final noBody = event.body == null || event.body!.isEmpty;
    return noMsgtype && noBody;
  }

  /// True when the event is neither a known msgtype nor a known event type —
  /// render a muted placeholder instead of the raw body.
  bool get _isUnsupported {
    if (_isDecryptFailure) return false;
    final mt = event.messageType;
    if (mt != null && mt.isNotEmpty && _knownMessageTypes.contains(mt)) {
      return false;
    }
    if (_knownEventTypes.contains(event.eventType)) return false;
    return true;
  }

  /// Muted placeholder for unsupported message types: a help icon and short
  /// text, with the raw event still reachable via 'View source'.
  /// Placeholder for an image event with no source at all. Shaped like the
  /// failed-to-load placeholder in image_preview.dart on purpose: a broken-image
  /// icon over one muted line, and no extra Semantics wrapper -- the visible Text
  /// is what names the row, exactly as it does there.
  ///
  /// It carries no filename. The filename is event.body for an image, and
  /// rendering it as message text is the defect this branch replaces -- so putting
  /// it back inside the placeholder would restore the same confusion wearing a
  /// different shape.
  Widget _imageWithoutSourceBody(ThemeData theme, BuildContext context) {
    final color = outgoing
        ? theme.colorScheme.onPrimary
        : theme.colorScheme.onSurfaceVariant;
    // Deferred-loading-safe lookup -- this runs from build() on the first frame,
    // before the locale delegate has resolved (see _unsupportedBody for why).
    final l10n = Localizations.of<L10n>(context, L10n);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(Icons.broken_image, size: 16, color: color),
        const SizedBox(width: 6),
        Flexible(
          child: Text(
            l10n?.chatViewImageNoSource ?? 'Image unavailable',
            style: TextStyle(fontSize: 13, color: color),
          ),
        ),
      ],
    );
  }

  Widget _unsupportedBody(ThemeData theme, BuildContext context) {
    final color = theme.colorScheme.onSurfaceVariant;
    // Deferred-loading-safe lookup — see build()'s own comment on why this
    // uses the nullable `Localizations.of<L10n>` rather than
    // `L10n.of(context)`: this method is reached from build() itself
    // (row 800-ish, `_unsupportedBody(theme, context)`), so it can run on
    // the very first frame before the locale delegate has resolved.
    final l10n = Localizations.of<L10n>(context, L10n);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // The visible Text right below already states this, so no Tooltip
        // on top of it (would just repeat the same words).
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.help_outline, size: 16, color: color),
            const SizedBox(width: 6),
            Text(
              l10n?.chatViewUnsupportedMessageType ??
                  'Unsupported message type',
              style: TextStyle(
                fontSize: _fontSize,
                fontStyle: FontStyle.italic,
                color: color,
              ),
            ),
          ],
        ),
        Padding(
          padding: const EdgeInsets.only(top: 2),
          child: Text(
            l10n?.chatViewUnsupportedMessageTypeDescription ??
                'This message type is not supported yet.',
            style: TextStyle(
              fontSize: 11,
              fontStyle: FontStyle.italic,
              color: color,
            ),
          ),
        ),
        // REQ-THEME-019: was a bare GestureDetector — reachable by mouse/
        // touch only, invisible to keyboard focus traversal. Material +
        // InkWell is focusable and Enter/Space-activatable by default; the
        // visible Text is excluded from semantics so it doesn't duplicate
        // into this Semantics node's label (same pattern as
        // image_filter_editor.dart's filter chips).
        Semantics(
          button: true,
          label: l10n?.chatViewViewSourceAction ?? 'View source',
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              onTap: () => _showSourceDialog(context),
              child: ExcludeSemantics(
                child: Text(
                  l10n?.chatViewViewSourceAction ?? 'View source',
                  style: TextStyle(
                    fontSize: 11,
                    decoration: TextDecoration.underline,
                    color: color,
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  /// Security-visibility placeholder for encrypted messages that could not be
  /// decrypted (REQ-E2EE, e2ee-keys). Distinct from _unsupportedBody: a
  /// lock icon + red-tinted text signals "keys problem" rather than "feature
  /// gap", and the description names the specific failure. The raw ciphertext
  /// is still reachable via 'View source'.
  Widget _decryptFailureBody(ThemeData theme, BuildContext context) {
    final color = outgoing
        ? theme.colorScheme.onPrimary
        : theme.colorScheme.error;
    final l10n = Localizations.of<L10n>(context, L10n);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.lock, size: 14, color: color),
            const SizedBox(width: 6),
            Text(
              l10n?.chatViewUnableToDecrypt ?? 'Unable to decrypt',
              style: TextStyle(
                fontSize: _fontSize,
                fontStyle: FontStyle.italic,
                color: color,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
        Padding(
          padding: const EdgeInsets.only(top: 2),
          child: Text(
            event.utdReason == 'waiting'
                ? (l10n?.chatViewUnableToDecryptWaitingDescription ??
                      'Waiting for the encryption key for this message. It may still arrive.')
                : (l10n?.chatViewUnableToDecryptDescription ??
                      'The encryption key for this message is not available on this device.'),
            style: TextStyle(
              fontSize: 11,
              fontStyle: FontStyle.italic,
              color: color,
            ),
          ),
        ),
        Semantics(
          button: true,
          label: l10n?.chatViewViewSourceAction ?? 'View source',
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              onTap: () => _showSourceDialog(context),
              child: ExcludeSemantics(
                child: Text(
                  l10n?.chatViewViewSourceAction ?? 'View source',
                  style: TextStyle(
                    fontSize: 11,
                    decoration: TextDecoration.underline,
                    color: color,
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  /// Muted italic "Message removed" placeholder with a delete icon.
  /// Wrapped in a Tooltip explaining that the message was removed.
  Widget _redactedBody(ThemeData theme, L10n? l10n) {
    final color = outgoing
        ? theme.colorScheme.onPrimary
        : theme.colorScheme.onSurfaceVariant;
    final reason = event.content?['reason'];
    final reasonText = reason is String && reason.trim().isNotEmpty
        ? reason.trim()
        : null;
    final message = reasonText != null
        ? (l10n?.chatViewRemovedWithReasonTooltip(reasonText) ??
              'This message was removed: $reasonText')
        : (l10n?.chatViewRemovedTooltip ?? 'This message was removed.');
    return Tooltip(
      message: message,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.delete_outline, size: 16, color: color),
          const SizedBox(width: 6),
          Text(
            l10n?.chatViewMessageRemovedLabel ?? 'Message removed',
            style: TextStyle(
              fontSize: _fontSize,
              fontStyle: FontStyle.italic,
              color: color,
            ),
          ),
        ],
      ),
    );
  }

  /// Global font size for messages (set via App Settings), read live from
  /// AppState on every use (default 14.5 — see requirements/settings.xml's
  /// `fontSize` setting). REQ-PLAT-037: this used to be a static field
  /// (`static double _fontSize = 14.5;`) that only ever changed via a
  /// `refreshFontSize()` method with zero call sites anywhere in lib/ — so
  /// message-bubble text was permanently frozen at the 14.5 default and
  /// never actually reflected a user's font-size slider change, not even
  /// after an app restart, while the context menu's "Font: N px" label
  /// ([_fontSizeLabel] below) *did* read AppState live and would show the
  /// new size — a real, user-visible inconsistency. Now reads live, exactly
  /// like [_fontSizeLabel] and every other per-build AppState().doubleOf/
  /// boolOf read in this file (e.g. `bubbleRadius` above).
  static double get _fontSize => AppState().doubleOf(SettingKeys.fontSize);

  /// '14' or '14.5' — the current message font size for the 'Font: N px'
  /// label in the context menu, read live from AppState (default 14).
  static String _fontSizeLabel() {
    final v = AppState().doubleOf(SettingKeys.fontSize);
    final size = v > 0 ? v : 14.0;
    return size == size.roundToDouble()
        ? size.round().toString()
        : size.toStringAsFixed(1);
  }

  /// Human-readable label for the message type, shown as a muted header in
  /// the long-press context menu.
  String _messageTypeLabel(BuildContext context) {
    final l10n = Localizations.of<L10n>(context, L10n);
    // REQ-CHAT-046/REQ-MISC-006: beacon events are their own top-level
    // event type, not an `m.room.message` msgtype (same shape as
    // `m.poll.start`), so they aren't reachable via the msgtype switch
    // below at all.
    if (_beaconInfoEventTypes.contains(event.eventType))
      return l10n?.chatViewTypeLiveLocationShare ?? 'Live location share';
    if (_beaconEventTypes.contains(event.eventType))
      return l10n?.chatViewTypeLiveLocationUpdate ?? 'Live location update';
    switch (event.messageType) {
      case 'm.text':
        return l10n?.chatViewTypeText ?? 'Text message';
      case 'm.emote':
        return l10n?.chatViewTypeEmote ?? 'Emote message';
      case 'm.notice':
        return l10n?.chatViewTypeNotice ?? 'Notice message';
      case 'm.image':
        return l10n?.chatViewTypeImage ?? 'Image';
      case 'm.file':
        return l10n?.chatViewTypeFile ?? 'File';
      case 'm.audio':
        return l10n?.voiceMessage ?? 'Voice message';
      case 'm.video':
        return l10n?.chatViewTypeVideo ?? 'Video';
      case 'm.location':
        return l10n?.location ?? 'Location';
      case 'm.sticker':
        return l10n?.stickerLabel ?? 'Sticker';
      default:
        return event.messageType ?? l10n?.chatViewTypeText ?? 'Text message';
    }
  }

  /// Wrap [child] in an explanatory Tooltip when [onlyEmoji] is true, so the
  /// large-emoji body also conveys its nature on hover/long-press.
  Widget _emojiOnlyTooltip(bool onlyEmoji, L10n? l10n, Widget child) {
    if (!onlyEmoji) return child;
    return Tooltip(
      message: l10n?.chatViewEmojiOnlyMessageTooltip ?? 'Emoji-only message',
      child: child,
    );
  }

  /// Localized 'N words · M characters' for a plain-text body, or null when
  /// the body is empty, emoji-only, a code block, or media. Used by
  /// [_bodyStatsHint]. Long bodies (>= 100 words) get a '~N min read'
  /// estimate at the standard 200 words/minute.
  String? _bodyStats(L10n? l10n) {
    final body = event.body;
    if (body == null || body.trim().isEmpty) return null;
    if (_hasCodeBlock ||
        _isOnlyEmoji(body) ||
        const {
          'm.image',
          'm.file',
          'm.audio',
          'm.video',
          'm.location',
          'm.sticker',
        }.contains(event.messageType)) {
      return null;
    }
    final words = body
        .trim()
        .split(RegExp(r'\s+'))
        .where((w) => w.isNotEmpty)
        .length;
    final chars = body.runes.length;
    if (l10n == null) {
      final readText = words >= 100
          ? ' · ~${(words / 200).ceil()} min read'
          : '';
      return '$words ${words == 1 ? 'word' : 'words'} · '
          '$chars ${chars == 1 ? 'character' : 'characters'}$readText';
    }
    return words >= 100
        ? l10n.chatViewBodyStatsReadHint(words, chars, (words / 200).ceil())
        : l10n.chatViewBodyStatsHint(words, chars);
  }

  /// Expose the word/character count to screen readers only. It is not a
  /// hover Tooltip: a Tooltip over the body covered the bubble under a
  /// resting mouse.
  Widget _bodyStatsHint(L10n? l10n, Widget child) {
    final stats = _bodyStats(l10n);
    if (stats == null) return child;
    return Semantics(hint: stats, child: child);
  }

  // REQ-CHAT-037: `geo:` and a bare email-address alternative sit before
  // the `@mention` alternative. Regex alternation with `.allMatches` always
  // resolves to the *earliest possible starting index* across every
  // alternative, so for "foo@example.com" the email alternative — which can
  // start matching at 'f' — wins over the `@mention` alternative, which can
  // only start at the '@' three characters later; the whole email is
  // consumed as one token and the embedded '@' is never re-scanned as a
  // mention. A real `@user:server` mention (no local-part chars before the
  // '@') is untouched, since the email alternative requires at least one
  // leading local-part character.
  static final _linkRegExp = RegExp(
    r'(https?://[^\s<>()]+|matrix\.to/#/[^\s]+|geo:[^\s<>()]+|'
    r'[\w][\w.+-]*@[\w-]+(?:\.[\w-]+)*\.[a-zA-Z]{2,}|'
    r'@[\w.=-]+(?::[^\s]+)?|#[\w.=-]+(?::[^\s]+)?)',
  );

  /// Every http(s) URL in [text], in order (REQ-CHAT-056: one preview card
  /// per link, not just the first; @mentions, #aliases, geo: URIs and email
  /// addresses are all skipped — none of them are fetchable web pages).
  /// `.firstOrNull` gives the single "first URL" behavior the
  /// linkPreviews-off collapsed hint still uses.
  static List<String> _allUrls(String text) {
    final urls = <String>[];
    for (final m in _linkRegExp.allMatches(text)) {
      final token = m.group(0)!;
      if (token.startsWith('http')) urls.add(token);
    }
    return urls;
  }

  /// Host (domain) of a URL token for the collapsed hint row, e.g.
  /// 'https://news.example.org/x' -> 'news.example.org'.
  static String _hostOf(String url) {
    final uri = Uri.tryParse(
      url.startsWith('matrix.to') ? 'https://$url' : url,
    );
    final host = uri?.host;
    if (host != null && host.isNotEmpty) return host;
    return url;
  }

  /// Small palette of distinguishable sender colors.
  /// Design-system 0.9 accent hues, so light, dark and OLED each get the
  /// variant tuned for their background.
  static List<Color> _senderPalette(BCPalette p) => <Color>[
    p.red,
    p.violet,
    p.blue,
    p.acc,
    p.amber,
    p.slate,
    p.amberHi,
    p.acc2,
  ];

  /// Deterministic color for a sender: same id maps to the same palette
  /// entry for the whole app session.
  static Color _senderColor(String? senderId, BCPalette palette) {
    final id = senderId ?? '';
    final colors = _senderPalette(palette);
    return colors[id.hashCode.abs() % colors.length];
  }

  /// Shared Tooltip message / Semantics label for the header avatar's
  /// tappable region: the sender's name/id, plus a "tap to view profile"
  /// hint only when [onViewProfile] is actually wired up (so the hint is
  /// never misleading), plus a "new message" suffix when [isNew]. Factored
  /// out so the Tooltip (mouse hover) and Semantics (screen reader/keyboard)
  /// labels for REQ-THEME-019's InkWell fix stay identical by construction.
  String _avatarSemanticsLabel(
    VoidCallback? onViewProfile,
    bool isNew,
    L10n? l10n,
  ) {
    final name = event.senderName ?? event.senderId ?? '';
    final base = onViewProfile != null
        ? (l10n?.chatViewAvatarTapToViewProfile(name) ??
              '$name — tap to view profile')
        : name;
    if (!isNew) return base;
    return l10n?.chatViewAvatarNewMessageLabel(base) ?? '$base — new message';
  }

  // presenceColor/presenceLabel (REQ-CHAT-060) moved to ui/utils.dart as
  // top-level functions so REQ-MISC-003's chat-list presence dot
  // (chat_list_item.dart) can share the exact same color/label mapping
  // instead of duplicating it — this class's own uses below now call
  // those directly.

  /// Muted color for the small "Forwarded" tag above the body.
  Color forwardedTagColor(ThemeData theme) => outgoing
      ? theme.colorScheme.onPrimary
      : theme.colorScheme.onSurfaceVariant;

  /// Bridge name for a bridged message sender, or null for normal users.
  /// See [bridgeNameFromUserId] (ui/utils.dart) for the id convention this
  /// detects — shared with story_visibility_settings.dart's bridge warning.
  static String? _bridgeName(BCEvent event) =>
      bridgeNameFromUserId(event.senderId);

  /// REQ-CHAT-036 (#1705/#2246/#1790/#2031/#270): render `||spoiler||`
  /// segments as tap-to-reveal spans. [parseSpoilers] (ui/utils.dart)
  /// already masks them (black-on-black, matching the requirement's
  /// "hidden" half) but returns plain [TextSpan]s with no `recognizer`, so
  /// nothing could ever reveal one — this is the "clickable to reveal"
  /// half that was missing. Scoped to just this one call site
  /// (message_bubble.dart's own body rendering) rather than changing
  /// [parseSpoilers] itself: that function is shared with
  /// story_composer.dart/story_viewer.dart, whose own spoiler handling
  /// (and story_viewer_test.dart's coverage of it) isn't part of this
  /// requirement and is left untouched.
  List<InlineSpan> _revealableSpoilerSpans(String text, TextStyle baseStyle) {
    final result = <InlineSpan>[];
    final pattern = RegExp(r'\|\|(.+?)\|\|');
    var lastEnd = 0;
    for (final match in pattern.allMatches(text)) {
      if (match.start > lastEnd) {
        result.add(
          TextSpan(
            text: text.substring(lastEnd, match.start),
            style: baseStyle,
          ),
        );
      }
      result.add(
        WidgetSpan(
          alignment: PlaceholderAlignment.baseline,
          baseline: TextBaseline.alphabetic,
          child: _SpoilerReveal(text: match.group(1)!, style: baseStyle),
        ),
      );
      lastEnd = match.end;
    }
    if (lastEnd < text.length) {
      result.add(TextSpan(text: text.substring(lastEnd), style: baseStyle));
    }
    return result;
  }

  List<InlineSpan> _linkify(String text, TextStyle base, BuildContext context) {
    final result = <InlineSpan>[];
    var pos = 0;
    for (final m in _linkRegExp.allMatches(text)) {
      if (m.start > pos)
        result.add(TextSpan(text: text.substring(pos, m.start), style: base));
      final token = m.group(0)!;
      result.add(_tappableSpan(token, base, context));
      pos = m.end;
    }
    if (pos < text.length)
      result.add(TextSpan(text: text.substring(pos), style: base));
    return result;
  }

  /// REQ-EMOJI-006/REQ-EMOJI-019: [_linkify] plus custom-emoji substitution
  /// — every plain-text run [_linkify] would otherwise leave untouched
  /// (URLs/mentions/aliases already became their own [WidgetSpan]s, and are
  /// deliberately NOT re-scanned for a `:shortcode:` inside them) is further
  /// expanded via [customEmojiSpans] (ui/utils.dart) for any known custom
  /// emoji it contains. Skips straight to plain [_linkify] when this room
  /// has no custom emoji at all — the overwhelmingly common case — so this
  /// never adds a real cost over the pre-existing behavior.
  List<InlineSpan> _linkifyWithEmoji(
    String text,
    TextStyle base,
    BuildContext context,
  ) {
    if (customEmoji.isEmpty) return _linkify(text, base, context);
    final spans = <InlineSpan>[];
    for (final piece in _linkify(text, base, context)) {
      if (piece is TextSpan && piece.children == null && piece.text != null) {
        spans.addAll(
          customEmojiSpans(
            piece.text!,
            customEmoji,
            piece.style ?? base,
            (shortcode, mxcUrl) =>
                _customEmojiImageSpan(shortcode, mxcUrl, piece.style ?? base),
          ),
        );
      } else {
        spans.add(piece);
      }
    }
    return spans;
  }

  /// The actual inline visual for one resolved `:shortcode:` match: a small
  /// image sized off the surrounding text's own font size (so it scales
  /// with the user's text-size setting like any other inline glyph would),
  /// resolved through the same [resolveMxc] every other image in this
  /// bubble already uses. Falls back to the literal `:shortcode:` text (not
  /// a broken-image icon) on a load failure — a failed fetch shouldn't make
  /// the message harder to read than before this feature existed.
  WidgetSpan _customEmojiImageSpan(
    String shortcode,
    String mxcUrl,
    TextStyle base,
  ) {
    final size = (base.fontSize ?? 14) * 1.4;
    return WidgetSpan(
      alignment: PlaceholderAlignment.middle,
      child: Tooltip(
        message: ':$shortcode:',
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 1),
          child: Image.network(
            resolveMxc(mxcUrl),
            width: size,
            height: size,
            fit: BoxFit.contain,
            errorBuilder: (_, _, _) => Text(':$shortcode:', style: base),
          ),
        ),
      ),
    );
  }

  /// Inline `<img src="mxc://...">` from a formatted_body, loaded through the
  /// same [resolveMxc] as custom emoji. Size comes from the tag's width/height
  /// (already clamped by parseHtmlToStyled) or a bounded default; a failed
  /// load falls back to the alt text.
  WidgetSpan _htmlImageSpan(
    String mxcUrl,
    String alt,
    double? width,
    double? height,
  ) {
    return WidgetSpan(
      alignment: PlaceholderAlignment.middle,
      child: ConstrainedBox(
        constraints: const BoxConstraints(
          maxWidth: kHtmlImageMaxExtent,
          maxHeight: kHtmlImageMaxExtent,
        ),
        child: Image.network(
          resolveMxc(mxcUrl),
          width: width,
          height: height,
          fit: BoxFit.contain,
          semanticLabel: alt.isEmpty ? null : alt,
          errorBuilder: (_, _, _) => Text(alt),
        ),
      ),
    );
  }

  /// Build a tappable span for a URL / @mention / #alias token. URLs open,
  /// mentions and aliases copy their text to the clipboard.
  WidgetSpan _tappableSpan(String token, TextStyle base, BuildContext context) {
    if (token.startsWith('@') || token.startsWith('#')) {
      // REQ-CHAT-010: render as a pill on a highlighted background (the
      // requirement's own verify step), not just bold/colored inline text.
      // On a colored (outgoing) bubble keep the onPrimary text/tint so it
      // stays readable; elsewhere use the theme primary accent.
      final theme = Theme.of(context);
      final onColored = base.color == theme.colorScheme.onPrimary;
      final pillFg = onColored ? base.color! : theme.colorScheme.primary;
      final pillBg = onColored
          ? theme.colorScheme.onPrimary.withValues(alpha: 0.18)
          : theme.colorScheme.primary.withValues(alpha: 0.14);
      return WidgetSpan(
        alignment: PlaceholderAlignment.baseline,
        baseline: TextBaseline.alphabetic,
        // REQ-THEME-019: was a bare GestureDetector — reachable by mouse/
        // touch only, invisible to keyboard focus traversal despite being
        // the only way to copy this mention/alias. Material + InkWell is
        // focusable and Enter/Space-activatable by default; the visible
        // Text is excluded from semantics so it doesn't duplicate into this
        // Semantics node's label.
        child: Semantics(
          button: true,
          label:
              Localizations.of<L10n>(context, L10n)?.chatViewCopyTokenLabel(token) ??
              'Copy $token',
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              borderRadius: BorderRadius.circular(10),
              onTap: () => _copyToken(context, token),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                decoration: BoxDecoration(
                  color: pillBg,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: ExcludeSemantics(
                  child: Text(
                    token,
                    style: base.copyWith(
                      color: pillFg,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }
    // REQ-CHAT-037: a `geo:` URI opens the map (via the same OpenStreetMap
    // link used for real m.location events); anything else that reached
    // here without an http(s)/matrix.to scheme is the bare-email
    // alternative, which opens the device's mail client via `mailto:`.
    final isGeo = token.startsWith('geo:');
    final isEmail =
        !isGeo && !token.startsWith('http') && !token.startsWith('matrix.to');
    final actionLabel = isGeo
        ? 'Open location: $token'
        : isEmail
        ? 'Email: $token'
        : 'Open link: $token';
    return WidgetSpan(
      alignment: PlaceholderAlignment.baseline,
      baseline: TextBaseline.alphabetic,
      // REQ-THEME-019: was a bare GestureDetector — reachable by mouse/
      // touch only, invisible to keyboard focus traversal despite being
      // the only way to open this link. Material + InkWell is focusable
      // and Enter/Space-activatable by default (which fires `onTap` — the
      // primary action; `onLongPress`'s "copy the raw token" shortcut stays
      // mouse/touch-only, same tradeoff sticker_manager.dart's tiles
      // already accepted for REQ-THEME-019). The visible Text is excluded
      // from semantics so it doesn't duplicate into this node's label.
      child: Semantics(
        button: true,
        label: actionLabel,
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            onTap: () {
              if (isGeo) {
                _openOsm(token);
              } else if (isEmail) {
                _openEmail(token);
              } else {
                _openUrl(context, token);
              }
            },
            onLongPress: () {
              bcHapticFeedback(); // REQ-PLAT-020
              _copyToken(context, token);
            },
            child: ExcludeSemantics(
              child: Text(
                token,
                style: base.copyWith(
                  color: BCPalette.of(context).blue,
                  decoration: TextDecoration.underline,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Open the device's mail client for a bare email address found in
  /// message text (REQ-CHAT-037).
  static Future<void> _openEmail(String email) async {
    final uri = Uri(scheme: 'mailto', path: email);
    if (await canLaunchUrl(uri)) await launchUrl(uri);
  }

  /// Copy a tapped mention/alias to the clipboard and confirm via SnackBar.
  void _copyToken(BuildContext context, String token) {
    Clipboard.setData(ClipboardData(text: token));
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            Localizations.of<L10n>(context, L10n)?.chatViewCopiedTokenMessage(token) ??
                'Copied $token',
          ),
          duration: const Duration(seconds: 2),
        ),
      );
  }

  /// Open a tapped link. matrix.to permalinks to a room the user already
  /// joined open in-app; everything else goes to the external browser.
  /// FC #2722: open matrix.to permalinks in-app.
  /// REQ-MISC-005 (FC #154): when the permalink also names a specific
  /// event, that's threaded through as `?event=<id>` so the room lands on
  /// (and highlights) that exact message instead of just opening the room
  /// — see BCChatView.initialEventId, read back out in
  /// lib/config/routes.dart's `:roomid` route.
  /// REQ-CHAT-039: a permalink naming an event in THIS room (the one
  /// already on screen) calls [onJumpToEvent] directly instead of
  /// navigating — `context.go()` to the room's own current route only
  /// resets the initial-open jump's one-shot state on a real room change,
  /// so clicking the exact same permalink again while already viewing this
  /// room would otherwise silently do nothing (see onJumpToEvent's own doc
  /// comment). A different room still navigates via context.go as before.
  Future<void> _openUrl(BuildContext context, String url) async {
    final target = url.startsWith('matrix.to') ? 'https://$url' : url;
    final parsed = matrixToTarget(target);
    if (parsed != null &&
        BareChatBackend().rooms.any((r) => r.id == parsed.roomId)) {
      final eventId = parsed.eventId;
      if (permalinkTargetsCurrentRoomEvent(parsed, roomId) &&
          onJumpToEvent != null) {
        onJumpToEvent!(eventId!);
        return;
      }
      context.go(
        roomLocation(
          parsed.roomId,
          suffix: eventId == null
              ? ''
              : '?event=${Uri.encodeQueryComponent(eventId)}',
        ),
      );
      return;
    }
    if (await canLaunchUrl(Uri.parse(target)))
      await launchUrl(Uri.parse(target));
  }

  static List<TextSpan> _highlightSpans(
    String text,
    String query,
    TextStyle base,
    BCPalette palette,
    Brightness brightness,
  ) {
    final result = <TextSpan>[];
    final lower = text.toLowerCase();
    final q = query.toLowerCase();
    var pos = 0;
    while (true) {
      final idx = lower.indexOf(q, pos);
      if (idx < 0) {
        result.add(TextSpan(text: text.substring(pos), style: base));
        break;
      }
      if (idx > pos)
        result.add(TextSpan(text: text.substring(pos, idx), style: base));
      result.add(
        TextSpan(
          text: text.substring(idx, idx + q.length),
          style: base.copyWith(
            backgroundColor: palette.amberHi.withValues(alpha: 0.7),
            // Dark ink on the amber highlight in light mode, the dark
            // surface in dark mode, so the match keeps its contrast.
            color: brightness == Brightness.dark ? palette.bg : palette.ink,
          ),
        ),
      );
      pos = idx + q.length;
    }
    return result;
  }

  static int _countOccurrences(String text, String query) {
    final lower = text.toLowerCase();
    final q = query.toLowerCase();
    if (q.isEmpty) return 0;
    var count = 0;
    var pos = 0;
    while (true) {
      final idx = lower.indexOf(q, pos);
      if (idx < 0) break;
      count++;
      pos = idx + q.length;
    }
    return count;
  }

  /// Fallback defaults for the "Quick reactions" row, used to backfill a
  /// new user's still-empty usage history — see [_quickReactions]
  /// (REQ-EMOJI-001).
  static const _quickReactionsFallback = ['👍', '❤️', '😂', '😮', '😢', '🙏'];

  /// REQ-EMOJI-001/REQ-EMOJI-019: the long-press "Quick reactions" row —
  /// leads with content-based suggestions for *this* message
  /// (`event.caption`/`event.body`), backfilled by how often this user has
  /// actually reacted with each emoji, not a fixed list.
  List<String> get _quickReactions => withContextualReactions(
    event.caption ?? event.body,
    AppState().frequentReactions(_quickReactionsFallback, take: 6),
    take: 6,
  );

  static Map<String, int> _aggregateReactions(List<BCEvent> reactions) {
    final counts = <String, int>{};
    for (final r in reactions) {
      final key = r.content?['m.relates_to']?['key']?.toString() ?? '?';
      counts[key] = (counts[key] ?? 0) + 1;
    }
    return counts;
  }

  static const int _maxVisibleReactions = 6;

  List<Widget> _buildReactionChips(BuildContext context, ThemeData theme) {
    final myId = BareChatBackend().userId;
    final aggregated = _aggregateReactions(reactions);
    final visible = aggregated.entries.take(_maxVisibleReactions).toList();
    final chips = <Widget>[
      for (final entry in visible)
        _reactionChip(
          context,
          theme,
          entry.key,
          entry.value,
          onReact,
          myId != null &&
              reactions.any(
                (r) =>
                    r.senderId == myId &&
                    r.content?['m.relates_to']?['key']?.toString() == entry.key,
              ),
        ),
    ];
    final hidden = aggregated.length - visible.length;
    if (hidden > 0) chips.add(_moreReactionChip(context, theme, hidden));
    final total = aggregated.values.fold(0, (a, b) => a + b);
    if (total > 3) {
      chips.add(_totalReactionChip(context, theme, total, aggregated.length));
    }
    return chips;
  }

  Widget _reactionChip(
    BuildContext context,
    ThemeData theme,
    String key,
    int count,
    void Function(String)? onReact,
    bool isMine,
  ) {
    final l10n = Localizations.of<L10n>(context, L10n);
    // one's own reaction is "You", never one's own name beside it
    final myId = BareChatBackend().userId;
    final others = [
      for (final r in reactions)
        if (r.senderId != myId) r,
    ];
    final rest = isMine
        ? _reactionTooltip(l10n, others, key, count - 1)
        : _reactionTooltip(l10n, reactions, key, count);
    final tooltip = !isMine
        ? rest
        : count <= 1
        ? (l10n?.messageBubbleReactionBy1(l10n.you, key) ?? 'You reacted $key')
        : (l10n?.messageBubbleReactionYouAnd(rest) ?? 'You and $rest');
    final chip = Container(
      constraints: const BoxConstraints(minWidth: 28),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: isMine
            ? theme.colorScheme.primary
            : theme.colorScheme.surfaceContainerHigh,
        border: isMine
            ? Border.all(color: theme.colorScheme.primary, width: 2)
            : null,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: Text(
              key,
              maxLines: 1,
              overflow: TextOverflow.visible,
              style: TextStyle(
                fontSize: key.length > 2 ? 11 : 13,
                fontFamily:
                    key.length > 2 &&
                        !key.contains(
                          RegExp(r'[\u{1F600}-\u{1F9FF}]', unicode: true),
                        )
                    ? 'monospace'
                    : null,
                color: isMine ? theme.colorScheme.onPrimary : null,
              ),
            ),
          ),
          if (count > 1 || isMine) ...[
            const SizedBox(width: 2),
            Text(
              count > 99 ? '99+' : '$count',
              style: TextStyle(
                fontSize: 10,
                color: isMine ? theme.colorScheme.onPrimary : null,
              ),
            ),
          ],
        ],
      ),
    );
    // FC #3314: the chip body toggles the reaction on tap, same as the
    // double-tap shortcut, whenever a reaction callback is wired up. A
    // long-press copies the emoji key so it can be reused elsewhere.
    // REQ-THEME-019: was a bare GestureDetector — reachable by mouse/touch
    // only, invisible to keyboard focus traversal. Material + InkWell is
    // focusable and Enter/Space-activatable by default (firing `onTap`, the
    // primary toggle action; the long-press copy shortcut stays mouse/
    // touch-only, same tradeoff as the link/mention spans above). `chip`'s
    // own emoji/count Text is excluded from semantics so it doesn't
    // duplicate into this node's label.
    final total = _aggregateReactions(
      reactions,
    ).values.fold<int>(0, (a, b) => a + b);
    final longPressCopy =
        l10n?.messageBubbleReactionLongPressCopy ?? 'long-press to copy';
    final fullLabel = onReact != null
        ? '$tooltip — ${l10n?.chatViewReactionsCount(total) ?? (total == 1 ? '1 reaction' : '$total reactions')} — ${l10n?.chatViewTapReactionToToggleHint ?? 'tap to toggle'} · $longPressCopy'
        : '$tooltip — $longPressCopy';
    final body = Semantics(
      identifier: ChatIds.reactionChip,
      button: true,
      label: fullLabel,
      selected: isMine,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: onReact != null ? () => _toggleReaction(context, key) : null,
          onLongPress: () {
            bcHapticFeedback(); // REQ-PLAT-020
            Clipboard.setData(ClipboardData(text: key));
            ScaffoldMessenger.of(context)
              ..hideCurrentSnackBar()
              ..showSnackBar(
                SnackBar(
                  content: Text(
                    l10n?.chatViewReactionCopiedMessage ?? 'Reaction copied',
                  ),
                  duration: Duration(seconds: 2),
                ),
              );
          },
          child: ExcludeSemantics(child: chip),
        ),
      ),
    );
    // BCHoverTip, not Tooltip: a Tooltip's own semantics merged the same
    // sentence into the enclosing bubble node as its `tooltip`, and its
    // overlay text became a second node while hovered, so a reader got the
    // toggle hint two or three times. The chip node above already carries it.
    return BCHoverTip(message: fullLabel, child: body);
  }

  Widget _moreReactionChip(BuildContext context, ThemeData theme, int hidden) {
    final l10n = Localizations.of<L10n>(context, L10n);
    // REQ-THEME-019: was a bare GestureDetector — see the reaction chip
    // above for the full rationale.
    return Tooltip(
      message: l10n?.chatViewShowAllReactionsTooltip ?? 'Show all reactions',
      child: Semantics(
        button: true,
        label:
            l10n?.chatViewShowAllReactionsLabel(hidden) ??
            'Show all reactions ($hidden more)',
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: () => _showReactionPicker(context),
            child: Container(
              constraints: const BoxConstraints(minWidth: 28),
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainerHigh,
                borderRadius: BorderRadius.circular(10),
              ),
              child: ExcludeSemantics(
                child: Text(
                  l10n?.messageBubbleReactionsMoreChip(hidden) ??
                      '+$hidden more',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 11),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _totalReactionChip(
    BuildContext context,
    ThemeData theme,
    int total,
    int distinct,
  ) {
    final l10n = Localizations.of<L10n>(context, L10n);
    final reactionLabel = total == 1 ? 'reaction' : 'reactions';
    final message = distinct == 1
        ? (l10n?.messageBubbleReactionsTotalOneEmoji(total) ??
              'This message has $total $reactionLabel on 1 emoji')
        : (l10n?.messageBubbleReactionsTotalManyEmoji(total, distinct) ??
              'This message has $total $reactionLabel across $distinct emoji');
    return Tooltip(
      message: message,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        decoration: BoxDecoration(
          color: theme.colorScheme.surfaceContainerHigh,
          borderRadius: BorderRadius.circular(10),
        ),
        child: Text(
          'Σ $total',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 10,
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ),
    );
  }

  /// Tooltip for a reaction chip: the sender for a single reaction, or
  /// 'reactor1, reactor2 and N others reacted `key`' when more reacted.
  static String _reactionTooltip(
    L10n? l10n,
    List<BCEvent> reactions,
    String key,
    int count,
  ) {
    final names = <String>[];
    for (final r in reactions) {
      if (r.content?['m.relates_to']?['key']?.toString() != key) continue;
      final sender = r.senderId;
      if (sender == null) continue;
      final name = shortSenderId(sender);
      if (!names.contains(name)) names.add(name);
      if (names.length >= 2) break;
    }
    if (count <= 1) {
      return names.isEmpty
          ? key
          : (l10n?.messageBubbleReactionBy1(names.first, key) ??
                '${names.first} reacted $key');
    }
    if (names.length < 2) {
      final name = names.isEmpty ? '' : names.first;
      return name.isEmpty
          ? key
          : (l10n?.messageBubbleReactionByCount(name, key, count) ??
                '$name reacted $key ×$count');
    }
    if (count == 2) {
      return l10n?.messageBubbleReactionBy2(names[0], names[1], key) ??
          '${names[0]} and ${names[1]} reacted $key';
    }
    final others = count - names.length;
    final plural = others == 1 ? 'other' : 'others';
    return l10n?.messageBubbleReactionByMany(names[0], names[1], others, key) ??
        '${names[0]}, ${names[1]} and $others $plural reacted $key';
  }

  static String _audioDuration(BCEvent event) {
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
  static int? _audioDurationSeconds(BCEvent event) {
    final info = event.content?['info'];
    if (info is Map && info['duration'] is num) {
      return (info['duration'] as num) ~/ 1000;
    }
    return null;
  }

  /// Default bodies/filenames voice message senders use when there is no
  /// meaningful audio caption (recordings, not named audio files).
  static const _defaultVoiceBodies = <String>{
    'voice message',
    'voice-message',
    'voice.m4a',
    'voice.ogg',
    'voice-message.ogg',
    'voice-message.m4a',
    'audio.ogg',
    'audio.m4a',
  };

  /// True when an m.audio event has an empty body or a default voice message
  /// body/filename, i.e. it is a recording rather than a named audio file.
  bool get _isDefaultVoiceBody {
    final body = event.body;
    if (body == null || body.trim().isEmpty) return true;
    return _defaultVoiceBodies.contains(body.trim().toLowerCase());
  }

  static String _extBadge(String? name) {
    if (name == null) return '';
    final dot = name.lastIndexOf('.');
    if (dot < 0 || dot == name.length - 1) return '';
    final ext = name.substring(dot + 1);
    if (ext.length > 6 || !RegExp(r'^[A-Za-z0-9]+$').hasMatch(ext)) return '';
    return ext.toUpperCase();
  }

  static String _formatSize(num? bytes) {
    if (bytes == null || bytes < 0) return '';
    final v = bytes.toDouble();
    if (v < 1024) return '${v.toStringAsFixed(0)} B';
    if (v < 1024 * 1024) {
      final kb = v / 1024;
      return '${kb.toStringAsFixed(kb >= 100 ? 0 : 1)} KB';
    }
    if (v < 1024 * 1024 * 1024) {
      final mb = v / (1024 * 1024);
      return '${mb.toStringAsFixed(mb >= 100 ? 0 : 1)} MB';
    }
    final gb = v / (1024 * 1024 * 1024);
    return '${gb.toStringAsFixed(gb >= 100 ? 0 : 1)} GB';
  }

  static String _fileMeta(BCEvent event) {
    final parts = <String>[];
    final ext = _extBadge(event.body);
    if (ext.isNotEmpty) parts.add(ext);
    final sizeInfo = event.content?['info']?['size'];
    if (sizeInfo is num) {
      final size = _formatSize(sizeInfo);
      if (size.isNotEmpty) parts.add(size);
    }
    return parts.join(' · ');
  }

  /// MIME type from the event's `info` block (e.g. 'application/pdf'),
  /// or empty string when absent.
  static String _fileMimeType(BCEvent event) {
    final mime = event.content?['info']?['mimetype'];
    if (mime is String && mime.isNotEmpty) return mime;
    return '';
  }

  /// Whether [text] is a content/fetch URL rather than a caption — used to
  /// decide if an m.image body is a meaningful alt-text description.
  static bool _isUrl(String text) =>
      text.startsWith('mxc://') ||
      text.startsWith('http://') ||
      text.startsWith('https://');

  /// File-icon color for the m.file row, keyed by MIME type or file
  /// extension: images → green, video → blue, audio → purple. When no MIME
  /// is available but the filename carries a common-doc extension, the
  /// extension derives the color (pdf → red, zip → amber, doc → blue).
  /// Returns null for unknown types so callers can fall back to a readable
  /// theme color.
  static Color? _fileTypeColor(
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

  /// OpenStreetMap URL for a Matrix geo-uri (e.g. 'geo:lat,lon'), or the
  /// OSM homepage when the uri can't be parsed.
  static String _osmUrl(String geoUri) {
    final match = RegExp(r'geo:([-0-9.]+),([-0-9.]+)').firstMatch(geoUri);
    if (match != null) {
      return 'https://www.openstreetmap.org/?mlat=${match.group(1)}&mlon=${match.group(2)}#map=15/${match.group(1)}/${match.group(2)}';
    }
    return 'https://www.openstreetmap.org/';
  }

  /// Open the OpenStreetMap page for a geo-uri in the external browser.
  static Future<void> _openOsm(String geoUri) async {
    final url = _osmUrl(geoUri);
    if (await canLaunchUrl(Uri.parse(url))) await launchUrl(Uri.parse(url));
  }

  /// Open the video content URL in the external browser. This is the
  /// fallback used on platforms with no `video_player` backend (Linux,
  /// Windows — see [inAppVideoSupported]); everywhere else the fullscreen
  /// in-app player is used instead (FC #667, #916, #979, #1809).
  ///
  /// For an encrypted video there is no plaintext URL to open — the OS's
  /// default player can't decrypt a `content.file` attachment — so this
  /// decrypts to a local temp file first (same EncryptedMediaCache path the
  /// in-app player uses) and opens that instead.
  Future<void> _openVideo() async {
    final videoFile = _videoFile();
    final uri = videoFile != null
        ? await EncryptedMediaCache.resolve(
            event.id,
            videoFile,
          ).then((path) => path != null ? Uri.file(path) : null)
        : Uri.parse(resolveMxc(event.content?['url']?.toString() ?? ''));
    if (uri != null && await canLaunchUrl(uri)) await launchUrl(uri);
  }

  /// Whether this platform has a working `video_player` backend. `video_player`
  /// ships native code for Android, iOS and macOS, plus an HTML backend for
  /// web; Linux and Windows have no federated implementation, so video there
  /// keeps the pre-existing external-launch behavior rather than throwing a
  /// MissingPluginException. Mirrors the identical check in
  /// [VoiceUseCase.isSupported] for the same reason.
  static bool get inAppVideoSupported =>
      kIsWeb || Platform.isAndroid || Platform.isIOS || Platform.isMacOS;

  /// REQ-MEDIA-009: true on the two platforms where `video_player` delegates
  /// to Apple's AVFoundation (iOS, macOS) — the one native backend among
  /// [inAppVideoSupported]'s platforms with no WebM (VP8/VP9-in-Matroska)
  /// decoder at all, unlike Android's ExoPlayer or Chromium's web backend.
  /// A plain getter (not gated behind `inAppVideoSupported`, so it stays
  /// correct if that check's platform list ever changes) used only to decide
  /// whether to skip the in-app player for a WebM video specifically.
  static bool get _appleVideoBackend =>
      !kIsWeb && (Platform.isIOS || Platform.isMacOS);

  /// Whether [event] is (or very likely is) a WebM-container video, from its
  /// declared MIME type or filename extension — the same two signals
  /// [_fileTypeColor] already uses for file-type icons.
  static bool _isWebmVideo(BCEvent event) {
    if (_fileMimeType(event) == 'video/webm') return true;
    return (event.body ?? '').toLowerCase().endsWith('.webm');
  }

  /// REQ-MEDIA-009: whether opening [event] should skip the in-app player
  /// and fall back to the external-launch path instead, given
  /// [appleBackend] (normally [_appleVideoBackend] — a parameter so this
  /// pure decision is unit-testable independent of the actual `Platform.is*`
  /// values, which are fixed by whatever OS the test happens to run on).
  /// AVFoundation has no native WebM decoder, so pushing the in-app player
  /// for a WebM video on iOS/macOS previously always hit
  /// `VideoPlayerController.initialize()`'s error path, showing a "Failed to
  /// load video" widget — exactly what this requirement's own `<verify>`
  /// says must not happen. Falling back to the external launch here (the
  /// same behavior Linux/Windows already have for every video, since
  /// `video_player` has no backend there at all) means the OS's own
  /// (possibly WebM-capable) default player gets a chance instead of a
  /// guaranteed in-app failure.
  @visibleForTesting
  static bool shouldFallbackForWebm(bool appleBackend, BCEvent event) =>
      appleBackend && _isWebmVideo(event);

  /// Resolved poster-frame URL for an `m.video` message (FC #518), or null
  /// when the sender didn't attach one (older client, or a platform without
  /// a thumbnail extractor).
  String? _videoThumbnailUrl() {
    final info = event.content?['info'];
    final thumb = info is Map ? info['thumbnail_url']?.toString() : null;
    if (thumb == null || thumb.isEmpty) return null;
    return resolveMxc(thumb);
  }

  /// Encrypted counterpart of [_videoThumbnailUrl] — `info.thumbnail_file`
  /// instead of `info.thumbnail_url` (see BCMessageBubble.imageFile's doc
  /// comment; same plain-vs-encrypted split, just for the poster frame).
  Map<String, dynamic>? _videoThumbnailFile() {
    final info = event.content?['info'];
    final file = info is Map ? info['thumbnail_file'] : null;
    return file is Map ? Map<String, dynamic>.from(file) : null;
  }

  /// The video's own encrypted-attachment file object (`content.file`), or
  /// null for a plain (or non-video) message.
  Map<String, dynamic>? _videoFile() {
    if (event.messageType != 'm.video') return null;
    final file = event.content?['file'];
    return file is Map ? Map<String, dynamic>.from(file) : null;
  }

  /// Aspect ratio for the video card/player: prefers the video's own
  /// `info.w`/`info.h`, falls back to the thumbnail's own dimensions, and
  /// finally to 16:9 so a message with no metadata still lays out sensibly
  /// (FC #1962).
  double _videoAspectRatio() {
    final info = event.content?['info'];
    if (info is Map) {
      final w = info['w'];
      final h = info['h'];
      if (w is num && h is num) return videoAspectRatioOf(w, h);
      final thumbInfo = info['thumbnail_info'];
      if (thumbInfo is Map) {
        final tw = thumbInfo['w'];
        final th = thumbInfo['h'];
        if (tw is num && th is num) return videoAspectRatioOf(tw, th);
      }
    }
    return videoAspectRatioOf(null, null);
  }

  /// Open the in-app fullscreen player when supported, otherwise fall back
  /// to the external launch used before this platform had one.
  void _openVideoFullscreen(BuildContext context) {
    if (!inAppVideoSupported ||
        shouldFallbackForWebm(_appleVideoBackend, event)) {
      _openVideo();
      return;
    }
    final videoFile = _videoFile();
    context.push(
      '/bc/video',
      extra: {
        if (videoFile == null)
          'url': resolveMxc(event.content?['url']?.toString() ?? ''),
        'file': videoFile,
        'jobId': event.id,
        'aspectRatio': _videoAspectRatio(),
      },
    );
  }

  /// Alt text for the image tooltip: the body when it is a real caption
  /// rather than a content/fetch URL, or null otherwise.
  String? _imageAltText() {
    final body = event.body;
    if (body == null || body.isEmpty || _isUrl(body)) return null;
    return body;
  }

  /// Best-effort count of image attachments on this message.
  ///
  /// Matrix has no multi-image standard, so a gallery only appears when a
  /// client attaches a list under `content['images']`. Otherwise we fall back
  /// to counting the primary `url` and any `info.thumbnail_url` as separate
  /// attachment slots, mirroring how [_ImageContent] renders them.
  static int _imageCount(BCEvent event) {
    final content = event.content;
    final images = content?['images'];
    if (images is List && images.isNotEmpty) return images.length;
    var count = 0;
    if (content?['url'] != null) count++;
    final info = content?['info'];
    if (info is Map && info['thumbnail_url'] != null) count++;
    return count;
  }

  /// Semantics label for a sticker's image node: the localized 'Sticker'
  /// word plus the sticker's name, so a screen reader can tell which sticker
  /// it is. Only semantics change; nothing drawn differs. Other message
  /// types pass through untouched.
  Widget _stickerSemantics(L10n? l10n, Widget child) {
    if (event.messageType != 'm.sticker') return child;
    return Semantics(
      label: [l10n?.stickerLabel ?? 'Sticker', ?_stickerName()].join(' '),
      child: child,
    );
  }

  /// Wrap [child] in a filename [Tooltip] when [body] is non-empty.
  Widget _fileTooltip(String? body, Widget child) {
    if (body == null || body.isEmpty) return child;
    return Tooltip(message: body, child: child);
  }

  /// Small muted chip labeling a sticker message, rendered below the sticker
  /// image. Mirrors the 'edited' chip style in the bubble footer.
  Widget _stickerCaption(ThemeData theme, BuildContext context) {
    final l10n = Localizations.of<L10n>(context, L10n);
    final stickerName = _stickerName();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        BCHoverTip(
          semanticsTooltip: true,
          message: l10n?.chatViewStickerMessageTooltip ?? 'Sticker message',
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
            decoration: BoxDecoration(
              color: theme.colorScheme.surfaceContainerHigh,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text(
              l10n?.stickerLabel ?? 'Sticker',
              style: TextStyle(
                fontSize: 10,
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ),
        if (stickerName != null)
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Tooltip(
              // FC: the sticker name is a hover target that copies the name to
              // the clipboard on tap — same gesture as the audio-filename
              // caption, so the hint says so and never misleads.
              message:
                  l10n?.chatViewStickerNameTapToCopyTooltip ??
                  'Sticker name — tap to copy',
              // REQ-THEME-019: was a bare GestureDetector — see the
              // timestamp fix above for the full rationale.
              child: Semantics(
                button: true,
                label:
                    l10n?.chatViewCopyStickerNameLabel(stickerName) ??
                    'Copy sticker name: $stickerName',
                child: Material(
                  type: MaterialType.transparency,
                  child: InkWell(
                    onTap: () {
                      Clipboard.setData(ClipboardData(text: stickerName));
                      ScaffoldMessenger.of(context)
                        ..hideCurrentSnackBar()
                        ..showSnackBar(
                          SnackBar(
                            content: Text(
                              l10n?.chatViewStickerNameCopiedMessage ??
                                  'Sticker name copied',
                            ),
                            duration: Duration(seconds: 2),
                          ),
                        );
                    },
                    child: ExcludeSemantics(
                      child: Text(
                        stickerName,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11,
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  /// The sticker name to show under the 'Sticker' chip, or null when the body
  /// is empty or just a default — i.e. the sticker's own content URL.
  String? _stickerName() {
    final body = event.body;
    if (body == null || body.isEmpty) return null;
    if (body.startsWith('mxc://') ||
        body.startsWith('http://') ||
        body.startsWith('https://')) {
      return null;
    }
    return body;
  }

  /// Seconds from the video `info.duration` (ms), or null when absent —
  /// used to append a '· Ns' label to the video caption.
  static int? _videoDurationSeconds(BCEvent event) {
    final info = event.content?['info'];
    if (info is Map && info['duration'] is num) {
      return (info['duration'] as num) ~/ 1000;
    }
    return null;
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
    final ext = _extBadge(body);
    final nameColor = outgoing
        ? theme.colorScheme.onPrimary
        : theme.colorScheme.onSurfaceVariant;
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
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
                        style: TextStyle(fontSize: 11, color: nameColor),
                      ),
                    ),
                    if (ext.isNotEmpty) ...[
                      const SizedBox(width: 4),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 4,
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
                            fontSize: 10,
                            fontFamily: 'monospace',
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

  /// REQ-E2EE-010: human "time left" label for the self-destruct countdown
  /// badge, e.g. '45s', '3m', '2h', '1d'. [now] is a parameter rather than
  /// reading `DateTime.now()` internally so this is unit-testable without a
  /// real clock. Public (no leading underscore) so it can be exercised
  /// directly from tests without going through a full widget pump.
  static String selfDestructCountdownLabel(DateTime expiresAt, DateTime now) {
    final remaining = expiresAt.difference(now);
    if (remaining.isNegative) return '0s';
    if (remaining.inSeconds < 60) return '${remaining.inSeconds}s';
    if (remaining.inMinutes < 60) return '${remaining.inMinutes}m';
    if (remaining.inHours < 24) return '${remaining.inHours}h';
    return '${remaining.inDays}d';
  }

  /// REQ-L10N-003/REQ-SMALL-003: relative "2m ago" style timestamp. The
  /// relative *wording* ('just now'/'m ago'/'h ago'/'d ago') goes through
  /// [l10n] (lib/l10n/intl_en.arb's `justNow`/`minutesAgo`/`hoursAgo`/
  /// `daysAgo` keys) instead of hardcoded English literals when available —
  /// see those ARB entries' `@`-metadata for the exact ICU plural forms.
  /// [l10n] is nullable (see its call site's doc comment: the generated
  /// `L10n` delegate is deferred-loaded, so it may genuinely not have
  /// resolved yet on a widget's very first frame) — the `??` fallback on
  /// each branch below is the exact same English literal this function
  /// always returned before this pass, so a null [l10n] is a no-op, not a
  /// regression. Once a message is more than a week old this falls back to
  /// an absolute day/month, which goes through [DateFormat] for [locale]
  /// instead of a hardcoded 'D/M' (e.g. that reads as day-then-month in
  /// most locales, but month-then-day in e.g. en_US).
  static String _relativeTime(DateTime dt, Locale locale, L10n? l10n) {
    final diff = DateTime.now().difference(dt);
    if (diff.inSeconds < 60) return l10n?.justNow ?? 'just now';
    if (diff.inMinutes < 60)
      return l10n?.minutesAgo(diff.inMinutes) ?? '${diff.inMinutes}m ago';
    if (diff.inHours < 24)
      return l10n?.hoursAgo(diff.inHours) ?? '${diff.inHours}h ago';
    if (diff.inDays < 7)
      return l10n?.daysAgo(diff.inDays) ?? '${diff.inDays}d ago';
    return intl.DateFormat.Md(locale.toString()).format(dt);
  }

  /// REQ-L10N-003/REQ-SMALL-003: full date/time for the timestamp tooltip,
  /// e.g. 'Aug 2, 2:30 PM' in en_US or a 24h '2 août, 14:30'-style rendering
  /// in fr_FR — via intl's [DateFormat] for [locale], which picks the
  /// locale-appropriate month name, day/month order, and 12h/24h clock
  /// convention, instead of the single hardcoded English/24h format this
  /// used to always produce regardless of the device's locale.
  static String _fullTimestamp(DateTime dt, Locale locale) {
    final tag = locale.toString();
    return '${intl.DateFormat.MMMd(tag).format(dt)}, ${intl.DateFormat.jm(tag).format(dt)}';
  }

  /// Inclusive Unicode ranges that count as emoji for the large-emoji
  /// rendering: pictographs, dingbats, misc symbols, arrows, keycaps and
  /// regional indicators, plus © ® ™ ℹ.
  static final List<(int, int)> _emojiRanges = [
    (0x00A9, 0x00AE),
    (0x203C, 0x2049),
    (0x2122, 0x2139),
    (0x2194, 0x21FF),
    (0x2300, 0x23FF),
    (0x24C2, 0x24C2),
    (0x25AA, 0x25AB),
    (0x25B6, 0x25C0),
    (0x25FB, 0x25FE),
    (0x2600, 0x27BF),
    (0x2934, 0x2935),
    (0x2B00, 0x2BFF),
    (0x3030, 0x303D),
    (0x3297, 0x3299),
    (0x1F000, 0x1FAFF),
  ];

  /// True when [text] is made up of only emoji (whitespace stripped), e.g.
  /// '👍', '❤️', '🇩🇪', or '😀 👍'. Falls back to false on empty text.
  static bool _isOnlyEmoji(String text) {
    final compact = text.trim().replaceAll(RegExp(r'\s'), '');
    if (compact.isEmpty) return false;
    return compact.runes.every(_isEmojiCodePoint);
  }

  /// True when a single Unicode code point is emoji or an emoji modifier
  /// (zero-width joiner, combining keycap, variation selector).
  static bool _isEmojiCodePoint(int r) {
    for (final (lo, hi) in _emojiRanges) {
      if (r >= lo && r <= hi) return true;
    }
    return r == 0x200D || r == 0x20E3 || (r >= 0xFE00 && r <= 0xFE0F);
  }

  /// Base style for the message body. Emoji-only messages render much
  /// larger (like a sticker) instead of at the normal text size.
  TextStyle _bodyStyle(ThemeData theme, String text) {
    final color = outgoing
        ? theme.colorScheme.onPrimary
        : theme.colorScheme.onSurface;
    if (_isOnlyEmoji(text)) {
      return TextStyle(fontSize: 28, height: 1.2, color: color);
    }
    return TextStyle(fontSize: _fontSize, height: 1.35, color: color);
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
    final mimeType = _fileMimeType(event);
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
                        l10n?.chatViewMessageTypeTooltip(_messageTypeLabel(ctx)) ??
                        'Message type: ${_messageTypeLabel(ctx)}',
                    child: Text(
                      '${_messageTypeLabel(ctx)} · ${_fullTimestamp(DateTime.fromMillisecondsSinceEpoch(event.originServerTs).toLocal(), Localizations.localeOf(ctx))}',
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
                            _quickReactions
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
                                          _toggleReaction(context, emoji);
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
                                          _showReactionPicker(context);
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
                    Localizations.of<L10n>(context, L10n)?.messageBubbleFontSizeLabel(_fontSizeLabel()) ??
                        'Font: ${_fontSizeLabel()}',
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
                      _showReactionPicker(context);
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
                        text: _fullTimestamp(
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
                            _MessageInfoSheet(roomId: roomId, event: event),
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
                    !_isUrl(event.body!))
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
                    !_isUrl(event.body!))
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
                    _beaconEventTypes.contains(event.eventType)) ...[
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
                          ClipboardData(text: _osmUrl(menuGeoUri)),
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
                  // in-app map — see _LocationContent's `onTap`); this stays
                  // as the explicit "still open externally too" action, same
                  // as this app already offers for other media (e.g. a
                  // video's fallback external-player launch).
                  ListTile(
                    leading: const Icon(Icons.map),
                    title: Text(l10n?.openInMaps ?? 'Open in Maps'),
                    onTap: () {
                      Navigator.pop(ctx);
                      _openOsm(menuGeoUri);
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
                      _showSourceDialog(context);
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
        _showReactionPicker(context);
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
        _showSourceDialog(context);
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

  /// Show the raw event JSON (full body included) so the content of an
  /// unsupported message stays inspectable ('View source').
  void _showSourceDialog(BuildContext context) {
    final l10n = Localizations.of<L10n>(context, L10n);
    final json = jsonEncode({
      'event_id': event.id,
      'sender': event.senderId,
      'type': event.eventType ?? event.messageType,
      'content': event.content ?? {},
      'origin_server_ts': event.originServerTs,
      'body': event.body,
    });
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Tooltip(
              message: l10n?.chatViewRawEventJsonTooltip ?? 'Raw event JSON',
              child: Icon(Icons.code, size: 20),
            ),
            SizedBox(width: 8),
            Text(l10n?.chatViewEventSourceLabel ?? 'Event source'),
          ],
        ),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SelectableText(
                'event_id: ${event.id}',
                style: const TextStyle(
                  fontFamily: 'monospace',
                  fontSize: 11,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 8),
              SelectableText(
                json,
                style: const TextStyle(fontFamily: 'monospace', fontSize: 11),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(l10n?.close ?? 'Close'),
          ),
          TextButton(
            onPressed: () {
              Clipboard.setData(ClipboardData(text: json));
              Navigator.pop(ctx);
            },
            child: Text(l10n?.copy ?? 'Copy'),
          ),
        ],
      ),
    );
  }

  void _toggleReaction(BuildContext context, String emoji) {
    final myId = BareChatBackend().userId;
    final alreadyReacted =
        myId != null &&
        reactions.any(
          (r) =>
              r.senderId == myId &&
              r.content?['m.relates_to']?['key']?.toString() == emoji,
        );
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            alreadyReacted
                ? (maybeL10n(context)?.messageReactionRemoved ?? 'Reaction removed')
                : (maybeL10n(context)?.messageReactionAdded ?? 'Reaction added'),
          ),
          duration: const Duration(seconds: 2),
        ),
      );
    onReact(emoji);
  }

  void _showReactionPicker(BuildContext context) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: BCEmojiPicker(
          reactionsOnly: true,
          // REQ-EMOJI-019: lets the picker's top row lead with suggestions
          // based on what this message actually says.
          reactingToBody: event.caption ?? event.body,
          onSelected: (emoji) {
            Navigator.pop(ctx);
            _toggleReaction(context, emoji);
          },
        ),
      ),
    );
  }

  /// A quoted preview of the message this event replies to (FC #2378).
  List<Widget> _replyQuote(ThemeData theme, BuildContext context) {
    final l10n = Localizations.of<L10n>(context, L10n);
    final original = lookupEvent?.call(event.threadRoot!);
    if (original == null) {
      // FC #3389: the quoted event isn't in the loaded timeline, so show a
      // subtle placeholder instead of an empty preview.
      final textColor = outgoing
          ? theme.colorScheme.onPrimary
          : theme.colorScheme.onSurface;
      return [
        Tooltip(
          message:
              l10n?.chatViewTapToJumpIfLoadedTooltip ?? 'Tap to jump if loaded',
          // REQ-CHAT-016: this used to be a dead end — the tooltip/label
          // promised "tap to load" but no tap handler existed at all. Wire
          // it to the same jump-to-original path the loaded case below
          // uses, so it's at least consistent (jumping succeeds once the
          // original scrolls into the already-loaded window; paging further
          // back to fetch a not-yet-loaded original is a separate, tracked
          // gap — see REQ-CHAT-039).
          child: InkWell(
            onTap: onReplyTap == null
                ? null
                : () => onReplyTap!(event.threadRoot!),
            child: Container(
              // REQ-L10N-002: deliberately left physical, unlike the
              // header/footer spacing fixed elsewhere in this file this
              // pass — this blockquote-style accent bar is a `Border`
              // (`BoxDecoration.border`), which doesn't mirror under
              // Directionality the way `EdgeInsetsDirectional` does, so
              // converting just this padding to `start`/`end` without also
              // switching the border itself to `BorderDirectional` would
              // strand the padding on the opposite side from the bar it's
              // meant to clear — a net regression, not a fix. Left as a
              // matched physical pair rather than a half-converted one;
              // out of this requirement's specific verify scope (the
              // per-message header/footer row), so not attempted this pass.
              padding: const EdgeInsets.only(left: 8),
              decoration: BoxDecoration(
                border: Border(
                  left: BorderSide(
                    color: textColor.withValues(alpha: 0.4),
                    width: 3,
                  ),
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: Text(
                      l10n?.chatViewOriginalMessageNotLoadedLabel ??
                          'Original message not loaded',
                      style: TextStyle(
                        fontSize: 12,
                        fontStyle: FontStyle.italic,
                        color: textColor.withValues(alpha: 0.6),
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    l10n?.chatViewTapToLoadLabel ?? 'Tap to load',
                    style: TextStyle(
                      fontSize: 11,
                      color: textColor.withValues(alpha: 0.45),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(height: 4),
      ];
    }
    final isMediaOriginal =
        original.messageType == 'm.file' ||
        original.messageType == 'm.video' ||
        original.messageType == 'm.audio';
    // REQ-CHAT-016/FC #276: a reply to a story used to fall into the plain
    // text branch below and show only its bare body (or nothing) — no hint
    // of what the original story actually was. Treat it like m.image for
    // thumbnail purposes (a story is a photo/video post with the same
    // `content.url`/`content.file` shape) so the quote shows real content.
    final isStoryOriginal = original.messageType == 'im.barechat.story';
    final body = original.redacted
        ? (l10n?.chatViewMessageRemovedLabel ?? 'Message removed')
        : isMediaOriginal
        ? _quoteMediaFilename(original)
        : isStoryOriginal
        ? (original.body != null && original.body!.isNotEmpty
              ? original.body!
              : (l10n?.composerStoryFallbackCaption ?? 'Story'))
        : original.formattedBody != null && original.formattedBody!.isNotEmpty
        ? stripHtml(original.formattedBody!)
        : (original.body ?? '');
    final quoteImageUrl =
        (original.messageType == 'm.image' || isStoryOriginal) &&
            original.content?['url'] != null
        ? resolveMxc(original.content?['url']?.toString() ?? '')
        : '';
    final quoteImageFile =
        (original.messageType == 'm.image' || isStoryOriginal) &&
            original.content?['file'] is Map
        ? Map<String, dynamic>.from(original.content!['file'] as Map)
        : null;
    var sender = displayNameFor(
      original.senderId,
      AppState().nicknames,
      memberNames,
    );
    if (outgoing &&
        original.senderId != null &&
        original.senderId == event.senderId) {
      sender = '$sender (you)';
    }
    final textColor = outgoing
        ? theme.colorScheme.onPrimary
        : theme.colorScheme.onSurface;
    // Non-image media (file/video/audio) quoted in a reply get a small
    // type-colored icon in place of the image thumbnail.
    final quoteMediaIcon = switch (original.messageType) {
      'm.file' => Icons.insert_drive_file,
      'm.video' => Icons.videocam,
      'm.audio' => Icons.music_note,
      _ => null,
    };
    // Color the quote-media icon by MIME/filename via [_fileTypeColor],
    // falling back to the type (video → blue, audio → purple), then muted.
    final quoteMediaColor =
        _fileTypeColor(
          original.content?['info']?['mimetype']?.toString() ?? '',
          original.body ?? '',
          BCPalette.of(context),
        ) ??
        switch (original.messageType) {
          'm.video' => BCPalette.of(context).blue,
          'm.audio' => BCPalette.of(context).violet,
          _ => null,
        } ??
        textColor.withValues(alpha: 0.6);
    // Audio/video quote originals get their duration appended to the media
    // icon row, e.g. 'Voice · 12s'.
    final quoteDuration = switch (original.messageType) {
      'm.audio' => _audioDurationSeconds(original),
      'm.video' => _videoDurationSeconds(original),
      _ => null,
    };
    final quoteDurationLabel = quoteDuration != null
        ? (l10n?.messageQuoteMediaDuration(
                original.messageType == 'm.audio'
                    ? l10n.messageQuoteVoiceLabel
                    : l10n.chatViewTypeVideo,
                quoteDuration,
              ) ??
              '${original.messageType == 'm.audio' ? 'Voice' : 'Video'} · ${quoteDuration}s')
        : null;
    // Plain media-type label ('File'/'Video'/'Voice') for quoted media that
    // carries no duration — the duration label above already names the type.
    final quoteMediaLabel = switch (original.messageType) {
      'm.file' => l10n?.chatViewTypeFile ?? 'File',
      'm.video' => l10n?.chatViewTypeVideo ?? 'Video',
      'm.audio' => l10n?.messageQuoteVoiceLabel ?? 'Voice',
      _ => null,
    };
    return [
      Tooltip(
        message:
            l10n?.chatViewTapToJumpTooltip ??
            'Tap to jump to the original message',
        child: InkWell(
          onTap: onReplyTap == null
              ? null
              : () => onReplyTap!(event.threadRoot!),
          child: Container(
            // REQ-L10N-002: deliberately left physical — same reasoning as
            // the placeholder reply-quote block above (matched physical
            // Border+padding pair; converting one without the other would
            // regress rather than fix).
            padding: const EdgeInsets.only(left: 8),
            decoration: BoxDecoration(
              border: Border(
                left: BorderSide(
                  color: textColor.withValues(alpha: 0.6),
                  width: 3,
                ),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                // The whole header line scales down (never ellipsizes the
                // sender) when sender + timestamp exceed a narrow bubble.
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Tooltip(
                      message:
                          l10n?.chatViewReplyTapToJumpTooltip ??
                          'This message is a reply — tap to jump',
                      child: Text(
                        '↪',
                        style: TextStyle(
                          fontSize: 12,
                          color: outgoing
                              ? theme.colorScheme.onPrimary
                              : theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                    const SizedBox(width: 4),
                    Tooltip(
                      message: shortSenderId(original.senderId ?? ''),
                      child: Container(
                        padding: const EdgeInsets.all(1),
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: _senderColor(original.senderId, BCPalette.of(context)),
                            width: 2,
                          ),
                        ),
                        child: BCAvatar(
                          radius: 8,
                          name: avatarInitialName(original.senderName, original.senderId),
                          resolveMxc: resolveMxc,
                        ),
                      ),
                    ),
                    const SizedBox(width: 5),
                    // REQ-THEME-019: NOT converted this pass — same
                    // onLongPress-only shape as the header sender-name copy
                    // above, and the same reasoning applies: InkWell's
                    // keyboard Enter/Space activation only ever invokes
                    // `onTap` (see Flutter's InkResponse.simulateTap), never
                    // `onLongPress`, so wrapping this in InkWell as-is would
                    // make it Tab-focusable but silently do nothing on
                    // Enter/Space — a discoverable dead end, arguably worse
                    // than today's status quo. Wiring `onTap` to the same
                    // copy action to fix that would mean a plain tap on this
                    // reply-quote sender name — inside the swipe-to-reply/
                    // tap-to-select gesture region — no longer falls through
                    // to the ancestor's tap handling, a real behavior change
                    // this pass isn't confident enough to make without
                    // deeper testing. See REQ-THEME-019.
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 160),
                      child: Tooltip(
                      message: original.senderId ?? '',
                      child: GestureDetector(
                        onLongPress: () {
                          bcHapticFeedback(); // REQ-PLAT-020
                          Clipboard.setData(
                            ClipboardData(text: original.senderId ?? ''),
                          );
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
                        child: Text(
                          sender,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: outgoing
                                ? textColor.withValues(alpha: 0.8)
                                : _senderColor(original.senderId, BCPalette.of(context)),
                          ),
                        ),
                      ),
                    ),
                    ),
                    const SizedBox(width: 5),
                    Tooltip(
                      message:
                          l10n?.chatViewOriginalTimeTooltip ?? 'Original time',
                      child: Text(
                        _fullTimestamp(
                          DateTime.fromMillisecondsSinceEpoch(
                            original.originServerTs,
                          ).toLocal(),
                          Localizations.localeOf(context),
                        ),
                        style: TextStyle(
                          fontSize: 10,
                          color: textColor.withValues(alpha: 0.5),
                        ),
                      ),
                    ),
                  ],
                ),
                ),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (quoteImageUrl.isNotEmpty || quoteImageFile != null) ...[
                      Tooltip(
                        message: l10n?.chatViewOpenImageTooltip ?? 'Open image',
                        child: InkWell(
                          onTap: () => context.push(
                            '/bc/image',
                            extra: {
                              'url': quoteImageUrl.isNotEmpty
                                  ? quoteImageUrl
                                  : null,
                              'file': quoteImageFile,
                              'hero': 'img-${original.id}',
                            },
                          ),
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(4),
                            child: BCMediaImage(
                              url: quoteImageUrl.isNotEmpty
                                  ? quoteImageUrl
                                  : null,
                              file: quoteImageFile,
                              jobId: original.id,
                              width: 24,
                              height: 24,
                              fit: BoxFit.cover,
                              errorBuilder: (_, _, _) => Container(
                                width: 24,
                                height: 24,
                                color:
                                    theme.colorScheme.surfaceContainerHighest,
                                child: Icon(
                                  Icons.broken_image,
                                  size: 14,
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                    ],
                    if (quoteMediaIcon != null) ...[
                      Tooltip(
                        message:
                            l10n?.chatViewQuotedMediaTooltip ?? 'Quoted media',
                        child: SizedBox(
                          width: 24,
                          height: 24,
                          child: Icon(
                            quoteMediaIcon,
                            size: 16,
                            color: quoteMediaColor,
                          ),
                        ),
                      ),
                      if (quoteDurationLabel != null) ...[
                        const SizedBox(width: 4),
                        Text(
                          quoteDurationLabel,
                          style: TextStyle(
                            fontSize: 11,
                            color: textColor.withValues(alpha: 0.6),
                          ),
                        ),
                      ] else if (quoteMediaLabel != null) ...[
                        const SizedBox(width: 4),
                        Text(
                          quoteMediaLabel,
                          style: TextStyle(
                            fontSize: 11,
                            color: textColor.withValues(alpha: 0.6),
                          ),
                        ),
                      ],
                      const SizedBox(width: 6),
                    ],
                    Flexible(
                      child: Tooltip(
                        message:
                            l10n?.chatViewOriginalMessageTooltip ??
                            'Original message',
                        child: SelectableText(
                          body,
                          maxLines: 2,
                          style: TextStyle(
                            fontSize: _isOnlyEmoji(body) ? 20 : 12,
                            color: body.startsWith('http')
                                ? textColor.withValues(alpha: 0.45)
                                : textColor.withValues(alpha: 0.7),
                            decoration: body.startsWith('http')
                                ? TextDecoration.underline
                                : null,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
      const SizedBox(height: 4),
    ];
  }

  /// Filename shown under the sender name when a file/video/audio original is
  /// quoted: the original's body when it is a real name, or empty (icon-only
  /// quote) when the body is missing or just a content/fetch URL.
  static String _quoteMediaFilename(BCEvent original) {
    final name = original.body ?? '';
    if (name.isNotEmpty && !_isUrl(name)) return name;
    return '';
  }

  /// Copy a permalink to the quoted message and confirm via SnackBar.
  static bool get _isDesktop =>
      defaultTargetPlatform == TargetPlatform.windows ||
      defaultTargetPlatform == TargetPlatform.linux ||
      defaultTargetPlatform == TargetPlatform.macOS;

  Widget _constrainedBubble({required Widget child}) {
    if (isImage) return child;
    final isTextLike =
        event.messageType == 'm.text' ||
        event.messageType == 'm.emote' ||
        event.messageType == null;
    if (!isTextLike) return child;
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 480),
      child: child,
    );
  }
}

/// REQ-CHAT-013: "Message Info" — sent time plus per-recipient public read
/// receipts, fetched via `BareChatBackend.getReceipts`. Matrix has no
/// separate server-ack "delivered" state distinct from the homeserver simply
/// accepting the event (that moment IS the "Sent" timestamp shown here, no
/// extra round trip needed) — the piece this sheet actually adds over the
/// existing per-message status icon is "who has read it, and when", which
/// nothing else in the app surfaces. Polls while open so a receipt that
/// arrives while the sheet is on screen appears without having to reopen it.
class _MessageInfoSheet extends StatefulWidget {
  final String roomId;
  final BCEvent event;
  const _MessageInfoSheet({required this.roomId, required this.event});

  @override
  State<_MessageInfoSheet> createState() => _MessageInfoSheetState();
}

class _MessageInfoSheetState extends State<_MessageInfoSheet> {
  List<Map<String, dynamic>>? _receipts;
  bool _loading = true;
  Timer? _refreshTimer;

  @override
  void initState() {
    super.initState();
    _load();
    _refreshTimer = Timer.periodic(const Duration(seconds: 4), (_) => _load());
  }

  @override
  void dispose() {
    _refreshTimer?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final receipts = await BareChatBackend.screen().getReceipts(
        widget.roomId,
        widget.event.id,
      );
      if (!mounted) return;
      setState(() {
        _receipts = receipts;
        _loading = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final locale = Localizations.localeOf(context);
    final l10n = Localizations.of<L10n>(context, L10n);
    final sentTs = DateTime.fromMillisecondsSinceEpoch(
      widget.event.originServerTs,
    ).toLocal();
    final receipts = _receipts ?? const <Map<String, dynamic>>[];
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              l10n?.messageInfo ?? 'Message Info',
              style: theme.textTheme.titleMedium,
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Icon(Icons.send, size: 16, color: theme.colorScheme.primary),
                const SizedBox(width: 8),
                Text(
                  l10n?.chatViewMessageInfoSentAt(
                        BCMessageBubble._fullTimestamp(sentTs, locale),
                      ) ??
                      'Sent · ${BCMessageBubble._fullTimestamp(sentTs, locale)}',
                ),
              ],
            ),
            const SizedBox(height: 12),
            Text(
              l10n?.chatViewReadByLabel ?? 'Read by',
              style: theme.textTheme.labelLarge?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 4),
            if (_loading)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 8),
                child: SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              )
            else if (receipts.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Text(
                  l10n?.chatViewNoReadReceiptsLabel ??
                      'No one has read this message yet.',
                  style: TextStyle(
                    fontStyle: FontStyle.italic,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              )
            else
              ...receipts.map((r) {
                final uid = r['user_id']?.toString() ?? '';
                final ts = (r['ts'] as num?)?.toInt() ?? 0;
                final tsLabel = ts > 0
                    ? BCMessageBubble._fullTimestamp(
                        DateTime.fromMillisecondsSinceEpoch(ts).toLocal(),
                        locale,
                      )
                    : 'unknown time';
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Row(
                    children: [
                      Icon(
                        Icons.done_all,
                        size: 14,
                        color: theme.colorScheme.primary,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          '${shortSenderId(uid)} · $tsLabel',
                          style: const TextStyle(fontSize: 13),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                );
              }),
            const SizedBox(height: 10),
            Text(
              l10n?.chatViewDeliveredExplanationNote ??
                  'Matrix has no separate "delivered" state beyond the homeserver '
                      'accepting the message (Sent, above) — only public read '
                      'receipts are shown here.',
              style: TextStyle(
                fontSize: 10,
                fontStyle: FontStyle.italic,
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// REQ-CHAT-017: a deliberate left swipe on a message opens the reply
/// composer, with the bubble sliding along and a reply icon growing behind
/// it as visual feedback during the drag — ordinary vertical scrolling and a
/// plain (stationary) long-press never trigger it.
///
/// Built on raw [Listener] pointer events rather than
/// [GestureDetector.onHorizontalDragUpdate]/`End` on purpose: the message
/// body is wrapped in a [SelectionArea] (REQ-CHAT-031, select-and-copy
/// text) for most of its area, and `SelectionArea` owns its own drag
/// recognizer for click/touch-drag text selection — in Flutter's gesture
/// arena, that recognizer (being the more deeply nested competitor for the
/// same pointer) reliably wins over an ancestor `GestureDetector`'s
/// `HorizontalDragGestureRecognizer`, so an arena-based swipe recognizer
/// here would silently never fire over most of the bubble (verified via a
/// standalone repro: an ordinary `GestureDetector(onHorizontalDragUpdate:
/// ...)` wrapping a `SelectionArea` never receives drag callbacks at all).
/// `Listener` sits outside the arena entirely — it always sees every
/// pointer event that hit-tests through it, regardless of which recognizer
/// elsewhere ends up "winning" — so it works over selectable text too.
/// To stay safe against being triggered by an ordinary (or diagonal)
/// vertical scroll, movement is direction-locked by hand: the first
/// [_lockSlop] pixels of net movement decide whether this pointer is being
/// used as a horizontal swipe (only if movement is predominantly
/// horizontal) at all; once locked as "not horizontal", no amount of
/// further sideways wobble during that same scroll can trigger a reply.
class _SwipeToReplyGesture extends StatefulWidget {
  final Widget child;
  final VoidCallback? onReply;
  const _SwipeToReplyGesture({required this.child, required this.onReply});

  @override
  State<_SwipeToReplyGesture> createState() => _SwipeToReplyGestureState();
}

class _SwipeToReplyGestureState extends State<_SwipeToReplyGesture> {
  static const double _triggerThreshold = 56.0;
  static const double _maxDrag = 88.0;
  static const double _lockSlop = 10.0;

  double _dragExtent = 0;
  bool _animateReset = false;
  Offset? _downPosition;
  // null = not yet decided; true = this pointer is a horizontal swipe;
  // false = this pointer turned out to be a vertical/diagonal scroll, so
  // swipe tracking is disabled for the rest of this gesture.
  bool? _isHorizontal;

  void _onPointerDown(PointerDownEvent event) {
    _downPosition = event.position;
    _isHorizontal = null;
  }

  void _onPointerMove(PointerMoveEvent event) {
    final down = _downPosition;
    if (down == null) return;
    final total = event.position - down;
    _isHorizontal ??= total.distance >= _lockSlop
        ? total.dx.abs() > total.dy.abs()
        : null;
    if (_isHorizontal != true) return;
    setState(() {
      _animateReset = false;
      _dragExtent = total.dx.clamp(-_maxDrag, 0.0);
    });
  }

  void _onPointerUp(PointerUpEvent event) => _finish();
  void _onPointerCancel(PointerCancelEvent event) => _finish();

  void _finish() {
    final triggered =
        _isHorizontal == true && -_dragExtent >= _triggerThreshold;
    _downPosition = null;
    _isHorizontal = null;
    if (_dragExtent != 0) {
      setState(() {
        _animateReset = true;
        _dragExtent = 0;
      });
    }
    if (triggered) widget.onReply?.call();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.onReply == null) return widget.child;
    final progress = (-_dragExtent / _triggerThreshold).clamp(0.0, 1.0);
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: _onPointerDown,
      onPointerMove: _onPointerMove,
      onPointerUp: _onPointerUp,
      onPointerCancel: _onPointerCancel,
      child: Stack(
        clipBehavior: Clip.none,
        alignment: Alignment.centerRight,
        children: [
          if (_dragExtent < 0)
            Padding(
              // REQ-L10N-002: deliberately left physical — this whole
              // gesture is anchored to a raw negative `dx` (a physical
              // leftward drag, see `_onPointerMove`/`_finish` above) and
              // this Stack's `alignment: Alignment.centerRight` is
              // likewise physical, not Directionality-aware; mirroring
              // just this icon's padding while the gesture and its reveal
              // position stay physical would make the icon land on the
              // wrong side of where the finger actually is under RTL.
              padding: const EdgeInsets.only(right: 12),
              child: Opacity(
                opacity: progress,
                child: Icon(
                  Icons.reply,
                  size: 16 + 6 * progress,
                  color: Theme.of(context).colorScheme.primary,
                ),
              ),
            ),
          AnimatedContainer(
            // REQ-PLAT-038: the 150ms snap-back after a released swipe is
            // purely decorative visual feedback, not load-bearing for the
            // gesture itself — `_finish()` above already resets
            // `_dragExtent`/`_downPosition`/`_isHorizontal` and fires
            // `onReply` synchronously in the same frame, regardless of how
            // long (or whether) this transform animates back to identity
            // afterwards. So an instant snap under reduce-motion is safe:
            // it can't strand the gesture recognizer mid-animation or
            // change when `onReply` fires, only how the bubble looks while
            // returning to rest.
            duration: _animateReset && !reduceMotionOf(context)
                ? const Duration(milliseconds: 150)
                : Duration.zero,
            transform: Matrix4.translationValues(_dragExtent, 0, 0),
            child: widget.child,
          ),
        ],
      ),
    );
  }
}

/// REQ-THEME-019 (focus visibility, WCAG 2.1 SC 2.4.7): wraps a tappable
/// [child] whose own painted content is fully opaque and exactly fills the
/// tap target — the sender avatar (border ring + badges) being the
/// motivating case. Flutter's `Material` paints `InkWell`'s ink features
/// (splashes, hover tint, and the focus highlight) *underneath* its child,
/// never on top (`_RenderInkFeatures.paint` in the Flutter SDK's
/// material.dart draws ink features first, then calls `super.paint` for
/// the child) — so when the child is fully opaque with no exposed margin,
/// no `focusColor` choice can ever make the default highlight visible,
/// confirmed empirically (before this fix) by
/// test/barechat/focus_visibility_test.dart capturing zero differing
/// pixels within the avatar's own bounds between an unfocused and a
/// Tab-focused frame. This widget paints a real, explicit ring instead,
/// driven by `InkWell`'s own `onFocusChange` (not a second, competing
/// `Focus` node — Tab traversal still sees exactly the one focus stop
/// `InkWell` already creates). Small dedicated StatefulWidget, same
/// convention as `_SpoilerReveal`/`_HoverSelectRegion` elsewhere in this
/// otherwise-Stateless bubble.
class _AvatarFocusRing extends StatefulWidget {
  final Widget child;
  final VoidCallback? onTap;
  final Color ringColor;
  final bool semanticsButton;
  final String semanticsLabel;
  const _AvatarFocusRing({
    required this.child,
    required this.onTap,
    required this.ringColor,
    required this.semanticsButton,
    required this.semanticsLabel,
  });

  @override
  State<_AvatarFocusRing> createState() => _AvatarFocusRingState();
}

class _AvatarFocusRingState extends State<_AvatarFocusRing> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: widget.semanticsButton,
      label: widget.semanticsLabel,
      child: Material(
        type: MaterialType.circle,
        color: Color(0x00000000),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: widget.onTap,
          onFocusChange: (focused) => setState(() => _focused = focused),
          child: Container(
            padding: _focused ? const EdgeInsets.all(2) : EdgeInsets.zero,
            decoration: _focused
                ? ShapeDecoration(
                    shape: CircleBorder(
                      side: BorderSide(color: widget.ringColor, width: 2),
                    ),
                  )
                : null,
            child: widget.child,
          ),
        ),
      ),
    );
  }
}

/// purpose: Code-block body inside a message bubble: subtle surfaceVariant
/// background for clarity with a small "Copy code" button beneath it.
/// REQ-CHAT-036: one `||spoiler||` segment inside a message body — hidden
/// (black-on-black, matching [parseSpoilers]'s existing mask) until
/// tapped, then reveals in place; tapping again re-hides it. Deliberately
/// its own tiny widget (rather than mutable state threaded through
/// [BCMessageBubble], which is a [StatelessWidget]) so each spoiler in a
/// message — and each spoiler across different messages — toggles
/// independently, and naturally resets to hidden if the bubble scrolls far
/// enough to be disposed and rebuilt later (no explicit reset needed).
class _SpoilerReveal extends StatefulWidget {
  final String text;
  final TextStyle style;
  const _SpoilerReveal({required this.text, required this.style});

  @override
  State<_SpoilerReveal> createState() => _SpoilerRevealState();
}

class _SpoilerRevealState extends State<_SpoilerReveal> {
  bool _revealed = false;
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    // REQ-THEME-019: was a bare GestureDetector — reachable by mouse/touch
    // only, invisible to keyboard focus traversal despite being the only
    // way to reveal a spoiler. Material + InkWell is focusable and
    // Enter/Space-activatable by default. The label is also a small,
    // in-scope accessibility improvement beyond the keyboard-focus fix
    // itself: a bare GestureDetector's default semantics always exposed
    // the real spoiler [Text] as its label regardless of the visual
    // black-on-black mask (Flutter's Text semantics ignore foreground
    // color), leaking the hidden content to screen readers before it was
    // ever revealed — the explicit label here tracks [_revealed] instead,
    // and the real Text is excluded from semantics so it can't leak
    // through underneath it.
    return Semantics(
      button: true,
      label: _revealed ? widget.text : (maybeL10n(context)?.messageSpoilerHidden ?? 'Hidden spoiler — tap to reveal'),
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          onTap: () => setState(() => _revealed = !_revealed),
          onFocusChange: (f) => setState(() => _focused = f),
          // The ink focus highlight paints under the opaque spoiler bar and
          // is invisible there, so focus draws an accent outline on top.
          child: DecoratedBox(
            position: DecorationPosition.foreground,
            decoration: BoxDecoration(
              border: _focused
                  ? Border.all(color: BCPalette.of(context).acc, width: 2)
                  : null,
            ),
            child: ExcludeSemantics(
              child: Text(
                widget.text,
                style: _revealed
                    ? widget.style
                    : widget.style.copyWith(
                        // Fixed on purpose: an opaque black bar hides the
                        // spoiler text in every theme.
                        backgroundColor: Color(0xFF000000),
                        color: Color(0x00000000),
                      ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// REQ-CHAT-033 (desktop/mouse hover-to-select): wraps a message bubble's
/// content so hovering it (real mouse hover — [MouseRegion], not touch)
/// reveals a small unfilled-checkbox affordance; clicking it calls
/// [onHoverSelect] (enters selection mode and selects this message in one
/// action — see [BCMessageBubble.onHoverSelect]'s doc comment) instead of
/// requiring the toolbar's global "Select messages" toggle or its
/// Ctrl+Shift+A shortcut first, previously the only way in. A null
/// [onHoverSelect] (e.g. already in selection mode, or a platform/caller
/// that doesn't wire one) renders [child] completely unchanged — no
/// MouseRegion, no extra Stack — so this never affects hit-testing/layout
/// when unused, and costs touch-only platforms nothing.
class _HoverSelectRegion extends StatefulWidget {
  final Widget child;
  final VoidCallback? onHoverSelect;
  const _HoverSelectRegion({required this.child, required this.onHoverSelect});

  @override
  State<_HoverSelectRegion> createState() => _HoverSelectRegionState();
}

class _HoverSelectRegionState extends State<_HoverSelectRegion> {
  bool _hovering = false;

  @override
  Widget build(BuildContext context) {
    final onHoverSelect = widget.onHoverSelect;
    if (onHoverSelect == null) return widget.child;
    final l10n = Localizations.of<L10n>(context, L10n);
    final theme = Theme.of(context);
    return MouseRegion(
      onEnter: (_) => setState(() => _hovering = true),
      onExit: (_) => setState(() => _hovering = false),
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          widget.child,
          if (_hovering)
            Positioned(
              top: -5,
              left: -5,
              // REQ-THEME-019: was a bare GestureDetector — reachable by
              // mouse/touch only, invisible to keyboard focus traversal.
              // Material + InkWell is focusable and Enter/Space-activatable
              // by default, same fix as elsewhere in this file. Note this
              // only closes part of the gap: this whole affordance is still
              // gated behind `_hovering` (real mouse hover only, see the
              // class doc comment above), so a keyboard-only user still has
              // no way to make it appear in the first place — fixing that
              // would mean redesigning when this checkbox renders at all,
              // out of scope for this pass's narrow GestureDetector fix.
              child: Semantics(
                button: true,
                label:
                    l10n?.chatViewSelectMessageTooltip ?? 'Select this message',
                child: Material(
                  type: MaterialType.circle,
                  color: Color(0x00000000),
                  child: InkWell(
                    customBorder: const CircleBorder(),
                    onTap: onHoverSelect,
                    child: Tooltip(
                      message:
                          l10n?.chatViewSelectMessageTooltip ??
                          'Select this message',
                      child: ExcludeSemantics(
                        child: Container(
                          decoration: BoxDecoration(
                            color: theme.colorScheme.surface,
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: theme.colorScheme.outline,
                              width: 1.5,
                            ),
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
                            Icons.radio_button_unchecked,
                            size: 14,
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _CodeBlock extends StatelessWidget {
  final Widget child;
  final String copyText;
  final String? language;
  const _CodeBlock({
    required this.child,
    required this.copyText,
    this.language,
  });

  void _copy(BuildContext context) {
    final l10n = Localizations.of<L10n>(context, L10n);
    Clipboard.setData(ClipboardData(text: copyText));
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(l10n?.chatViewCodeCopiedMessage ?? 'Code copied'),
          duration: Duration(seconds: 2),
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = Localizations.of<L10n>(context, L10n);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (language != null && language!.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Align(
                alignment: Alignment.centerRight,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 1,
                  ),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.surfaceContainerLowest,
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: Text(
                    language!,
                    style: TextStyle(
                      fontSize: 10,
                      fontFamily: 'monospace',
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ),
            ),
          // REQ-MISC-004 (FC #922): a plain, unwrapped `child` here always
          // soft-wrapped or clipped a long code line instead of letting it
          // scroll — a horizontal `SingleChildScrollView` gives the child an
          // unbounded width constraint along the scroll axis, so text/code
          // widgets inside it naturally render each explicit line (still
          // split on real "\n"s, so multi-line code layout/preview-line
          // truncation is untouched) without soft-wrapping it, and any line
          // wider than the bubble simply scrolls instead of wrapping or
          // being clipped.
          SingleChildScrollView(scrollDirection: Axis.horizontal, child: child),
          Align(
            alignment: Alignment.centerRight,
            child: Tooltip(
              message: language != null && language!.isNotEmpty
                  ? (maybeL10n(context)?.messageCopyCodeBlockLanguageTooltip(language!) ?? 'Copy the $language code block')
                  : (maybeL10n(context)?.messageCopyCodeBlockTooltip ?? 'Copy the code block'),
              child: TextButton.icon(
                onPressed: () => _copy(context),
                icon: const Icon(Icons.copy, size: 14),
                label: Text(l10n?.chatViewCopyCodeAction ?? 'Copy code'),
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  foregroundColor: theme.colorScheme.primary,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Collapsible plain-text body: renders up to [maxLines] with an ellipsis and,
/// when truncated, a "Show more"/"Show less" toggle that expands to full text.
class _ExpandableText extends StatefulWidget {
  final String text;
  final int maxLines;
  final TextStyle style;
  final TextDirection? textDirection;

  const _ExpandableText({
    required this.text,
    required this.maxLines,
    required this.style,
    this.textDirection,
  });

  @override
  State<_ExpandableText> createState() => _ExpandableTextState();
}

class _ExpandableTextState extends State<_ExpandableText>
    with AutomaticKeepAliveClientMixin<_ExpandableText> {
  bool _expanded = false;

  // REQ-CHAT-048 ("open a chat with expanded details... scroll and confirm
  // the element stays expanded"): without this, an expanded long message's
  // `_expanded` flag lived only in this State object, which the enclosing
  // timeline ListView.builder disposes once the bubble scrolls far enough
  // off-screen — scrolling back created a brand-new State with `_expanded`
  // back to its `false` default, silently re-collapsing a message the user
  // had deliberately expanded. Only keeps the (comparatively rare) expanded
  // bubbles alive off-screen, not every message in the timeline.
  @override
  bool get wantKeepAlive => _expanded;

  @override
  Widget build(BuildContext context) {
    super.build(context); // required by AutomaticKeepAliveClientMixin
    final maxLines = widget.maxLines;
    final style = widget.style;
    return LayoutBuilder(
      builder: (context, constraints) {
        final painter = TextPainter(
          text: TextSpan(text: widget.text, style: style),
          maxLines: maxLines,
          textDirection: widget.textDirection ?? Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
        )..layout(maxWidth: constraints.maxWidth);
        final isTruncated = painter.didExceedMaxLines;
        painter.dispose();
        // How many lines the ellipsis is hiding, measured from an actual full
        // layout of the text. Only measured when the message is truncated, so
        // the common short-message case pays no extra layout cost.
        var hiddenLines = 0;
        if (isTruncated) {
          final full = TextPainter(
            text: TextSpan(text: widget.text, style: style),
            textDirection: widget.textDirection ?? Directionality.of(context),
            textScaler: MediaQuery.textScalerOf(context),
          )..layout(maxWidth: constraints.maxWidth);
          final totalLines = full.computeLineMetrics().length;
          hiddenLines = totalLines > maxLines ? totalLines - maxLines : 0;
          full.dispose();
        }
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              widget.text,
              maxLines: _expanded ? null : maxLines,
              overflow: TextOverflow.ellipsis,
              textDirection: widget.textDirection,
              style: style,
            ),
            if (isTruncated || _expanded)
              Tooltip(
                message: _expanded
                    ? (maybeL10n(context)?.messageCollapseTooltip ?? 'Tap to collapse message')
                    : hiddenLines > 0
                    ? (maybeL10n(context)?.messageExpandHiddenLinesTooltip(hiddenLines) ?? 'Tap to expand full message — $hiddenLines more ${hiddenLines == 1 ? 'line' : 'lines'} hidden')
                    : (maybeL10n(context)?.messageExpandTooltip ?? 'Tap to expand full message'),
                child: TextButton(
                  onPressed: () => setState(() {
                    _expanded = !_expanded;
                    // Tells AutomaticKeepAliveClientMixin that
                    // wantKeepAlive's value may just have changed.
                    updateKeepAlive();
                  }),
                  style: TextButton.styleFrom(
                    foregroundColor: style.color,
                    padding: EdgeInsets.zero,
                    minimumSize: const Size(0, 32),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: Text(
                    _expanded
                        ? Localizations.of<L10n>(context, L10n)?.showLess ??
                              'Show less'
                        : Localizations.of<L10n>(context, L10n)?.showMore ??
                              'Show more',
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

/// purpose: Location bubble (FC #2018): shows coordinates and a map link.
/// In-app voice message player (FC #3125): play/pause + progress bar.
class _AudioMessagePlayer extends StatefulWidget {
  /// Exactly one of [url]/[file] is expected — see BCMessageBubble.imageFile's
  /// doc comment for the same plain-vs-encrypted split (a voice message is
  /// just m.audio, subject to the exact same encrypted-attachment fix as
  /// image/video/file).
  final String? url;
  final Map<String, dynamic>? file;
  final String? jobId;
  final String duration;
  final int? durationSeconds;
  final String meta;
  final bool outgoing;
  final String sizeText;
  const _AudioMessagePlayer({
    this.url,
    this.file,
    this.jobId,
    required this.duration,
    this.durationSeconds,
    this.meta = '',
    required this.outgoing,
    this.sizeText = '',
  });

  @override
  State<_AudioMessagePlayer> createState() => _AudioMessagePlayerState();
}

class _AudioMessagePlayerState extends State<_AudioMessagePlayer> {
  static const _rates = <double>[1.0, 1.5, 2.0];
  static const double _barWidth = 80;

  // Created lazily by _ensurePlayer on the first user action that needs it:
  // a native player (on Linux the first one runs gst_init on the UI thread,
  // seconds with a cold registry) must not exist for a bubble that was only
  // built, scrolled or disposed.
  AudioPlayer? _player;
  bool _playing = false;
  bool _ready = false;
  bool _muted = false;
  bool _loop = false;
  double _volume = 1.0;
  bool _loadError = false;
  int _retryCount = 0;
  double _rate = 1.0;
  Duration _position = Duration.zero;
  Duration? _total;
  // Token identifying this bubble's ownership of DevMediaSeek's audio slots;
  // see initState/dispose. Null until initState runs.
  Object? _seekOwner;

  static const Duration _seekTimeout = Duration(seconds: 5);
  Future<void>? _seekInFlight;

  @override
  void initState() {
    super.initState();
    _seekOwner = Object();
    _publishSeekRegistry();
  }

  void _publishSeekRegistry() {
    DevMediaSeek.audioOwner = _seekOwner;
    DevMediaSeek.audioSeek = _safeSeek;
    DevMediaSeek.audioPosition = () => _position;
    DevMediaSeek.audioDuration = () => _total;
  }

  /// The player, created on first use with the current volume/mute, rate
  /// and loop state applied (setters called earlier only changed the fields).
  AudioPlayer _ensurePlayer() {
    final existing = _player;
    if (existing != null) return existing;
    final player = AudioPlayer();
    _player = player;
    _attachPlayer(player);
    final volume = _muted ? 0.0 : _volume;
    if (volume != 1.0) unawaited(player.setVolume(volume).catchError((_) {}));
    if (_rate != 1.0) {
      unawaited(player.setPlaybackRate(_rate).catchError((_) {}));
    }
    if (_loop) {
      unawaited(player.setReleaseMode(ReleaseMode.loop).catchError((_) {}));
    }
    return player;
  }

  void _attachPlayer(AudioPlayer player) {
    _publishSeekRegistry();
    player.eventStream.listen(
      (_) {},
      onError: (Object _, [StackTrace? _]) {
        if (!mounted) return;
        setState(() {
          _loadError = true;
          _playing = false;
          _ready = false;
        });
      },
    );
    player.onDurationChanged.listen((d) {
      if (!mounted) return;
      setState(() {
        _total = d;
        _ready = true;
      });
    });
    player.onPlayerStateChanged.listen((state) {
      if (!mounted || state == PlayerState.stopped) return;
      setState(() => _ready = true);
    });
    player.onPositionChanged.listen((p) {
      if (!mounted) return;
      setState(() => _position = p);
    });
    player.onPlayerComplete.listen((_) async {
      if (_loop) {
        try {
          await _safeSeek(Duration.zero);
        } catch (_) {}
        return;
      }
      try {
        await _safeSeek(Duration.zero);
      } catch (_) {}
      if (mounted) {
        setState(() {
          _playing = false;
          _position = Duration.zero;
        });
      }
    });
  }

  Future<void> _safeSeek(Duration position) async {
    final seekFuture = _ensurePlayer().seek(position);
    final wrapped = seekFuture.timeout(_seekTimeout);
    _seekInFlight = wrapped;
    try {
      await wrapped;
    } on TimeoutException {
      // Prevent the underlying (possibly 30s) seek future from surfacing as an
      // unhandled exception after we have already timed out and recovered.
      unawaited(seekFuture.catchError((_) {}));
      await _recoverAfterSeekTimeout(position);
      throw AudioSeekTimeoutException(
        'Audio seek timed out after ${_seekTimeout.inSeconds}s',
        position: position,
      );
    } finally {
      if (identical(_seekInFlight, wrapped)) _seekInFlight = null;
    }
  }

  Future<void> _recoverAfterSeekTimeout(Duration position) async {
    final wasPlaying = _playing;
    final restore = position;
    _seekInFlight = null;
    final old = _player;
    try {
      await old?.release();
    } catch (_) {}
    try {
      await old?.dispose();
    } catch (_) {}
    final fresh = AudioPlayer();
    _player = fresh;
    _attachPlayer(fresh);
    await _applyPlayerConfig();
    if (mounted) {
      setState(() {
        _loadError = false;
        _playing = false;
        _position = restore;
      });
    }
    if (wasPlaying) {
      final source = await _source();
      if (source != null) {
        try {
          await fresh.play(source);
        } catch (_) {
          if (mounted) setState(() => _loadError = true);
          return;
        }
        try {
          await fresh.seek(restore).timeout(_seekTimeout);
        } catch (_) {}
        if (mounted) setState(() => _playing = true);
      }
    }
  }

  Future<void> _applyPlayerConfig() async {
    final player = _player;
    if (player == null) return;
    try {
      await player.setVolume(_muted ? 0.0 : _volume);
      await player.setPlaybackRate(_rate);
      await player.setReleaseMode(_loop ? ReleaseMode.loop : ReleaseMode.stop);
    } catch (_) {}
  }

  @override
  void didUpdateWidget(covariant _AudioMessagePlayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.url != widget.url || oldWidget.file != widget.file) {
      _rate = 1.0;
      _player?.setPlaybackRate(1.0);
    }
  }

  @override
  void dispose() {
    // Clear the registry slot only if this bubble still owns it (see the
    // audioOwner comment in initState): a chat view can have several voice
    // bars, and the newest registration is the seek target.
    if (identical(DevMediaSeek.audioOwner, _seekOwner)) {
      DevMediaSeek.audioSeek = null;
      DevMediaSeek.audioPosition = null;
      DevMediaSeek.audioDuration = null;
      DevMediaSeek.audioOwner = null;
    }
    _player?.dispose();
    super.dispose();
  }

  /// Plain (network) source for an unencrypted voice message, or a decrypted
  /// local-file source for an encrypted one (matching the recording's own
  /// encrypted-upload treatment — see ChatController.sendVoiceMessage). Returns
  /// null if the encrypted attachment couldn't be decrypted.
  Future<Source?> _source() async {
    final file = widget.file;
    if (file == null) return UrlSource(widget.url ?? '');
    final path = await EncryptedMediaCache.resolve(
      widget.jobId ?? file['url']?.toString() ?? '',
      file,
    );
    return path != null ? DeviceFileSource(path) : null;
  }

  Future<void> _toggle() async {
    if (_playing) {
      await _ensurePlayer().pause();
      if (mounted) setState(() => _playing = false);
    } else {
      final source = await _source();
      if (source == null) {
        if (mounted) setState(() => _loadError = true);
        return;
      }
      await _ensurePlayer().play(source);
      if (mounted) setState(() => _playing = true);
    }
  }

  Future<void> _retry() async {
    setState(() {
      _loadError = false;
      _playing = true;
      _retryCount++;
    });
    final source = await _source();
    if (source == null) {
      if (mounted)
        setState(() {
          _loadError = true;
          _playing = false;
        });
      return;
    }
    await _ensurePlayer().play(source);
  }

  Future<void> _toggleMute() async {
    final muted = !_muted;
    setState(() {
      _muted = muted;
      if (!muted && _volume <= 0) _volume = 1.0;
    });
    await _player?.setVolume(muted ? 0.0 : _volume);
  }

  /// Toggle loop mode: `ReleaseMode.loop` makes the platform restart the
  /// track after it finishes; switching back to `ReleaseMode.stop` returns
  /// to the normal stop-at-the-end behavior.
  Future<void> _toggleLoop() async {
    final loop = !_loop;
    setState(() => _loop = loop);
    await _player?.setReleaseMode(
      loop ? ReleaseMode.loop : ReleaseMode.stop,
    );
  }

  Future<void> _setVolume(double v) async {
    final value = v.clamp(0.0, 1.0);
    setState(() {
      _volume = value;
      _muted = value <= 0.0;
    });
    await _player?.setVolume(value);
  }

  /// Seek to the tapped position on the progress bar: the local tap offset
  /// over the bar width gives the fraction of the total duration.
  Future<void> _seekTo(Offset localPosition) async {
    final total = _total;
    if (total == null || total.inMilliseconds <= 0) return;
    final ratio = (localPosition.dx / _barWidth).clamp(0.0, 1.0);
    try {
      await _safeSeek(
        Duration(milliseconds: (total.inMilliseconds * ratio).round()),
      );
    } on AudioSeekTimeoutException {
      if (mounted) setState(() => _playing = false);
    } catch (_) {}
  }

  Future<void> _cycleRate() async {
    final idx = _rates.indexOf(_rate);
    final next = _rates[(idx + 1) % _rates.length];
    setState(() => _rate = next);
    await _player?.setPlaybackRate(next);
  }

  /// Seek 10 seconds back from the current position, clamped at the start
  /// of the track so the seek never goes negative.
  Future<void> _skipBack10() async {
    try {
      final currentMs = _position.inMilliseconds - 10000;
      await _safeSeek(Duration(milliseconds: currentMs < 0 ? 0 : currentMs));
    } on AudioSeekTimeoutException {
      if (mounted) setState(() => _playing = false);
    } catch (_) {}
  }

  /// Seek 10 seconds forward from the current position, clamped at the total
  /// duration when it is known so the seek never overshoots the track end.
  Future<void> _skipForward10() async {
    try {
      final total = _total;
      final targetMs = _position.inMilliseconds + 10000;
      final maxMs = total != null ? total.inMilliseconds : targetMs;
      await _safeSeek(
        Duration(milliseconds: targetMs < maxMs ? targetMs : maxMs),
      );
    } on AudioSeekTimeoutException {
      if (mounted) setState(() => _playing = false);
    } catch (_) {}
  }

  /// Remaining playback time as '−N s' while playing, clamped at zero.
  String _remainingLabel() {
    final total = _total;
    if (total == null || total.inMilliseconds <= 0) return '';
    final remainingMs = total.inMilliseconds - _position.inMilliseconds;
    final secs = remainingMs < 0 ? 0 : (remainingMs / 1000).round();
    return '−$secs s';
  }

  /// A duration as 'M:SS' (e.g. '0:12'), used for the progress-bar tooltip.
  static String _fmtMmSs(Duration d) {
    final totalSecs = d.inSeconds;
    final m = totalSecs ~/ 60;
    final s = totalSecs % 60;
    return '$m:${s.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final l10n = Localizations.of<L10n>(context, L10n);
    final color = widget.outgoing
        ? Theme.of(context).colorScheme.onPrimary
        : Theme.of(context).colorScheme.primary;
    if (_loadError) {
      final muted = color.withValues(alpha: 0.6);
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.error_outline, size: 16, color: muted),
              const SizedBox(width: 6),
              Text(
                l10n?.chatViewAudioLoadFailedLabel ?? 'Could not load audio',
                style: TextStyle(fontSize: 12, color: muted),
              ),
              if (_retryCount > 0) ...[
                const SizedBox(width: 4),
                Text(
                  l10n?.messageBubbleRetryAttempt(_retryCount) ??
                      'Attempt $_retryCount',
                  style: TextStyle(
                    fontSize: 11,
                    color: muted.withValues(alpha: 0.8),
                  ),
                ),
              ],
              const SizedBox(width: 4),
              Tooltip(
                message: l10n?.retry ?? 'Retry',
                child: IconButton(
                  visualDensity: VisualDensity.compact,
                  icon: Icon(Icons.refresh, size: 18, color: muted),
                  onPressed: _retry,
                ),
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(
              l10n?.chatViewCheckConnectionLabel ?? 'Check your connection',
              style: TextStyle(
                fontSize: 11,
                fontStyle: FontStyle.italic,
                color: muted.withValues(alpha: 0.8),
              ),
            ),
          ),
        ],
      );
    }
    return withTooltipBoundary(Tooltip(
      message: widget.durationSeconds != null
          ? (maybeL10n(context)?.messageVoiceDurationTooltip(widget.durationSeconds!) ?? 'Voice message (${widget.durationSeconds}s)')
          : (maybeL10n(context)?.voiceMessage ?? 'Voice message'),
      // A Wrap, not a Row: the controls are many fixed-size buttons, so at a
      // narrow bubble width they wrap onto a second line instead of overflowing.
      child: Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          withTooltipBoundary(Tooltip(
            message: widget.durationSeconds != null
                ? (maybeL10n(context)?.messageVoicePlayPauseDurationTooltip(widget.durationSeconds!) ?? 'Play/pause voice message (${widget.durationSeconds} s)')
                : (maybeL10n(context)?.messageVoicePlayPauseTooltip ?? 'Play/pause voice message'),
            child: IconButton(
              visualDensity: VisualDensity.compact,
              // No player yet means nothing is loading (it is created on the
              // first play): show play, not a spinner that would animate for as
              // long as the bubble is on screen.
              icon: _ready || _player == null
                  ? Icon(
                      _playing ? Icons.pause : Icons.play_arrow,
                      color: color,
                    )
                  : SizedBox(
                      width: 24,
                      height: 24,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: color,
                      ),
                    ),
              onPressed: _toggle,
            ),
          )),
          withTooltipBoundary(Tooltip(
            message: l10n?.chatViewSkipBackTooltip ?? 'Skip back 10 seconds',
            child: IconButton(
              visualDensity: VisualDensity.compact,
              icon: Icon(
                Icons.replay_10,
                size: 18,
                color: color.withValues(alpha: 0.8),
              ),
              onPressed: _skipBack10,
            ),
          )),
          withTooltipBoundary(Tooltip(
            message:
                l10n?.chatViewSkipForwardTooltip ?? 'Skip forward 10 seconds',
            child: IconButton(
              visualDensity: VisualDensity.compact,
              icon: Icon(
                Icons.forward_10,
                size: 18,
                color: color.withValues(alpha: 0.8),
              ),
              onPressed: _skipForward10,
            ),
          )),
          withTooltipBoundary(Tooltip(
            message: _muted
                ? (maybeL10n(context)?.messageAudioUnmute ?? 'Unmute')
                : (maybeL10n(context)?.messageAudioMute ?? 'Mute'),
            child: IconButton(
              visualDensity: VisualDensity.compact,
              icon: Icon(
                _muted ? Icons.volume_off : Icons.volume_up,
                size: 18,
                color: color.withValues(alpha: _muted ? 0.6 : 1.0),
              ),
              onPressed: _toggleMute,
            ),
          )),
          withTooltipBoundary(Tooltip(
            message: (maybeL10n(context)?.audioVolumeTooltip((_volume * 100).round()) ?? 'Volume: ${(_volume * 100).round()}%'),
            child: SizedBox(
              width: 60,
              height: 28,
              child: SliderTheme(
                data: SliderTheme.of(context).copyWith(
                  trackHeight: 2,
                  thumbShape: const RoundSliderThumbShape(
                    enabledThumbRadius: 6,
                  ),
                  overlayShape: const RoundSliderOverlayShape(
                    overlayRadius: 10,
                  ),
                ),
                // Own node: this Slider's value-indicator OverlayPortal and the
                // enclosing Tooltip's each flag their semantics node as a
                // traversal parent; merged into one node only the first flag
                // survives and the Slider's overlay node is sent with no
                // parent listing it (UIA tree collapse on Windows).
                child: withTooltipBoundary(BCSlider(
                  value: _volume,
                  onChanged: _setVolume,
                  activeColor: color,
                  inactiveColor: color.withValues(alpha: 0.2),
                )),
              ),
            ),
          )),
          withTooltipBoundary(Tooltip(
            message:
                Localizations.of<L10n>(context, L10n)?.messageBubbleSpeedTooltip(_rate.toStringAsFixed(_rate == 1.0 ? 0 : 1)) ??
                'Speed: ${_rate.toStringAsFixed(_rate == 1.0 ? 0 : 1)}× — tap to cycle',
            child: IconButton(
              visualDensity: VisualDensity.compact,
              icon: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.speed,
                    size: 16,
                    color: color.withValues(alpha: _rate == 1.0 ? 0.6 : 1.0),
                  ),
                  Text(
                    '${_rate.toStringAsFixed(_rate == 1.0 ? 0 : 1)}×',
                    style: TextStyle(
                      fontSize: 9,
                      height: 1,
                      color: color.withValues(alpha: _rate == 1.0 ? 0.6 : 1.0),
                    ),
                  ),
                ],
              ),
              onPressed: _cycleRate,
            ),
          )),
          withTooltipBoundary(Tooltip(
            message: l10n?.chatViewLoopTooltip ?? 'Loop',
            child: IconButton(
              visualDensity: VisualDensity.compact,
              icon: Icon(
                Icons.repeat,
                size: 18,
                color: color.withValues(alpha: _loop ? 1.0 : 0.6),
              ),
              onPressed: _toggleLoop,
            ),
          )),
          withTooltipBoundary(Tooltip(
            message: widget.sizeText.isEmpty
                ? (maybeL10n(context)?.messageDownloadAudioTooltip ?? 'Download audio')
                : (maybeL10n(context)?.messageDownloadAudioSizeTooltip(widget.sizeText) ?? 'Download audio (${widget.sizeText})'),
            child: IconButton(
              visualDensity: VisualDensity.compact,
              icon: Icon(
                Icons.download,
                size: 18,
                color: color.withValues(alpha: 0.8),
              ),
              onPressed: () async {
                // Encrypted attachment: there is no plaintext URL to open
                // externally — decrypt to a local temp file first (same
                // EncryptedMediaCache path playback itself uses) and open that.
                final file = widget.file;
                final uri = file != null
                    ? await EncryptedMediaCache.resolve(
                        widget.jobId ?? file['url']?.toString() ?? '',
                        file,
                      ).then((path) => path != null ? Uri.file(path) : null)
                    : Uri.parse(widget.url ?? '');
                if (uri != null && await canLaunchUrl(uri))
                  await launchUrl(uri);
              },
            ),
          )),
          if (_total != null && _total!.inSeconds > 0) ...[
            Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // REQ-THEME-019: NOT converted this pass. This is an audio
                // scrubber — `onTapDown`'s `d.localPosition` is a continuous
                // position along the bar, not a single discrete action, so
                // the established Semantics(button)+Material+InkWell pattern
                // used everywhere else in this file doesn't fit: InkWell's
                // `onTap` carries no position information to seek to, and
                // Enter/Space has no natural "where" to seek. Making this
                // genuinely keyboard-accessible would mean a real slider
                // widget/semantics (increase/decrease actions, a value
                // label) — a bigger, separate redesign, not a mechanical
                // GestureDetector->InkWell swap. See REQ-THEME-019.
                Tooltip(
                  message: '${_fmtMmSs(_position)} / ${_fmtMmSs(_total!)}',
                  child: GestureDetector(
                    onTapDown: (d) => _seekTo(d.localPosition),
                    child: SizedBox(
                      width: _barWidth,
                      child: LinearProgressIndicator(
                        value:
                            _position.inMilliseconds / _total!.inMilliseconds,
                        color: color,
                        backgroundColor: color.withValues(alpha: 0.2),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '${_fmtMmSs(_position)} / ${_fmtMmSs(_total!)}',
                  style: TextStyle(
                    fontSize: 10,
                    color: color.withValues(alpha: 0.6),
                  ),
                ),
              ],
            ),
            if (_playing) ...[
              const SizedBox(width: 6),
              Tooltip(
                message:
                    l10n?.chatViewEqualizerAnimationTooltip ??
                    'Equalizer animation',
                child: _AudioEqualizer(color: color),
              ),
            ],
            const SizedBox(width: 6),
            Tooltip(
              message: l10n?.chatViewTimeLeftTooltip ?? 'Time left',
              child: Text(
                _remainingLabel(),
                style: TextStyle(
                  fontSize: 11,
                  color: color.withValues(alpha: 0.7),
                ),
              ),
            ),
          ] else
            Text(widget.duration, style: TextStyle(fontSize: 12, color: color)),
          if (widget.meta.isNotEmpty) ...[
            const SizedBox(width: 8),
            Text(
              widget.meta,
              style: TextStyle(
                fontSize: 11,
                color: color.withValues(alpha: 0.7),
              ),
            ),
          ],
        ],
      ),
    ));
  }
}

/// Small animated equalizer row shown while an audio message is playing,
/// alongside (not replacing) the progress bar.
class _AudioEqualizer extends StatefulWidget {
  final Color color;
  const _AudioEqualizer({required this.color});

  @override
  State<_AudioEqualizer> createState() => _AudioEqualizerState();
}

class _AudioEqualizerState extends State<_AudioEqualizer>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  bool? _reduceMotion;

  /// Phase offsets per bar so the bars move independently (equalizer feel).
  static const _phases = <double>[0.0, 0.35, 0.6, 0.2];

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 700),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // REQ-PLAT-038: this indefinitely-repeating pulse is purely decorative
    // (the audio itself plays regardless) — exactly the kind of continuous
    // motion the system "reduce motion" preference is meant to suppress.
    // didChangeDependencies (rather than initState) both runs before the
    // first build and re-fires if the user toggles the setting while this
    // is on screen, via the MediaQuery dependency reduceMotionOf creates.
    final reduceMotion = reduceMotionOf(context);
    if (reduceMotion != _reduceMotion) {
      _reduceMotion = reduceMotion;
      if (reduceMotion) {
        _controller
          ..stop()
          ..value =
              0.5; // static, mid-height bars instead of a frozen mid-pulse frame
      } else {
        _controller.repeat(reverse: true);
      }
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  /// Triangular wave in [0,1] per bar: smoothly rises and falls.
  double _barHeight(double t, int i) {
    final shifted = (t + _phases[i % _phases.length]) % 1.0;
    return shifted < 0.5 ? shifted * 2 : (1 - shifted) * 2;
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        final t = _controller.value;
        return Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            for (var i = 0; i < _phases.length; i++)
              // REQ-L10N-002: deliberately left physical — a uniform gap
              // between visually-identical decorative bars carries no
              // reading-order meaning, so mirroring it under RTL (moving
              // the trailing gap after the last bar to a leading gap
              // before the first) would be visually indistinguishable
              // from leaving it alone.
              Padding(
                padding: const EdgeInsets.only(right: 2),
                child: Container(
                  width: 3,
                  height: 4 + 8 * _barHeight(t, i),
                  decoration: BoxDecoration(
                    color: widget.color.withValues(alpha: 0.8),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

/// REQ-CHAT-046/REQ-MISC-006: renders one `m.beacon_info` state-event
/// change — "X started/stopped sharing their live location" — with a
/// live/ended distinction computed from that event's own content, per
/// MSC3489's `live && ts + timeout > now` liveness rule (the same
/// computation ruma's own `BeaconInfoEventContent::is_live()` does
/// server/client-side; duplicated here in Dart since this is the render
/// side of the FFI boundary, not a place that can call into ruma).
class _BeaconInfoContent extends StatelessWidget {
  final String senderName;
  final bool live;
  final int tsMs;
  final int timeoutMs;
  final bool outgoing;
  const _BeaconInfoContent({
    required this.senderName,
    required this.live,
    required this.tsMs,
    required this.timeoutMs,
    required this.outgoing,
  });

  bool get _isLive =>
      live && DateTime.now().millisecondsSinceEpoch < tsMs + timeoutMs;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = outgoing
        ? theme.colorScheme.onPrimary
        : theme.colorScheme.onSurface;
    final mutedColor = outgoing
        ? theme.colorScheme.onPrimary
        : theme.colorScheme.onSurfaceVariant;
    if (!live) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.location_off_outlined, size: 16, color: mutedColor),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              (maybeL10n(context)?.messageLiveLocationStopped(senderName) ?? '$senderName stopped sharing their live location'),
              style: TextStyle(
                fontSize: 13,
                color: color,
                fontStyle: FontStyle.italic,
              ),
            ),
          ),
        ],
      );
    }
    if (!_isLive) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.location_off_outlined, size: 16, color: mutedColor),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              (maybeL10n(context)?.messageLiveLocationEnded(senderName) ?? '$senderName\'s live location share has ended'),
              style: TextStyle(
                fontSize: 13,
                color: color,
                fontStyle: FontStyle.italic,
              ),
            ),
          ),
        ],
      );
    }
    final expiresAt = DateTime.fromMillisecondsSinceEpoch(tsMs + timeoutMs);
    final until =
        '${expiresAt.hour.toString().padLeft(2, '0')}:${expiresAt.minute.toString().padLeft(2, '0')}';
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(
          Icons.location_on,
          size: 16,
          color: outgoing ? color : BCPalette.of(context).red,
        ),
        const SizedBox(width: 6),
        Flexible(
          child: Text(
            (maybeL10n(context)?.messageLiveLocationSharing(senderName, until) ?? '$senderName is sharing their live location · until $until'),
            style: TextStyle(fontSize: 13, color: color),
          ),
        ),
      ],
    );
  }
}

class _LocationContent extends StatelessWidget {
  final String geoUri;
  final String label;
  final Object? uncertainty;
  final bool outgoing;
  // REQ-CHAT-046/REQ-MISC-006: opens the in-app map
  // (lib/barechat/ui/widgets/location_map_view.dart) — the call sites in
  // build() above wire this to `context.push('/bc/map', extra: {...})`
  // with either a static (`live: false`) or live-beacon (`live: true`)
  // payload, so this widget itself stays presentation-only and doesn't
  // need to know which case it's rendering.
  final VoidCallback onTap;
  const _LocationContent({
    required this.geoUri,
    this.label = '',
    this.uncertainty,
    required this.outgoing,
    required this.onTap,
  });

  /// Muted '±N m' suffix for the MSC3488 location uncertainty, or null when
  /// absent/unparseable.
  String? get _uncertaintyLabel {
    final u = uncertainty;
    if (u == null) return null;
    final numVal = u is num ? u : double.tryParse(u.toString());
    if (numVal == null) return null;
    return '±${numVal.round()} m';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = Localizations.of<L10n>(context, L10n);
    final color = outgoing
        ? theme.colorScheme.onPrimary
        : theme.colorScheme.onSurface;
    final match = RegExp(r'geo:([-0-9.]+),([-0-9.]+)').firstMatch(geoUri);
    final label = match != null
        ? '${match.group(1)}, ${match.group(2)}'
        : geoUri.isEmpty
        ? (maybeL10n(context)?.locationNoCoordinates ?? 'No coordinates')
        : (maybeL10n(context)?.location ?? 'Location');
    final copyLabel = label.isNotEmpty ? label : geoUri;
    return Tooltip(
      message: l10n?.chatViewViewMapTooltip ?? 'View map',
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: theme.colorScheme.primary.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.location_on, color: theme.colorScheme.primary),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Flexible(
                              child: Tooltip(
                                message:
                                    l10n?.chatViewTapToCopyTooltip ??
                                    'Tap to copy',
                                child: SelectableText(
                                  label,
                                  maxLines: 1,
                                  style: TextStyle(color: color, fontSize: 13),
                                ),
                              ),
                            ),
                            if (_uncertaintyLabel != null) ...[
                              const SizedBox(width: 4),
                              Tooltip(
                                message:
                                    Localizations.of<L10n>(context, L10n)?.messageBubbleLocationAccuracyTooltip(_uncertaintyLabel!) ??
                                    'Location accuracy: ${_uncertaintyLabel!}',
                                child: Text(
                                  _uncertaintyLabel!,
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: theme.colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                        Tooltip(
                          message:
                              l10n?.chatViewOpenInMapAppTooltip ??
                              'Open in a map app',
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.zoom_in,
                                size: 14,
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                              const SizedBox(width: 3),
                              Text(
                                l10n?.chatViewOpenMapLabel ?? 'Open map',
                                style: TextStyle(
                                  fontSize: 11,
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (match != null) ...[
                    Tooltip(
                      message:
                          l10n?.chatViewOpenInMapsAppTooltip ??
                          'Open in maps app',
                      child: IconButton(
                        icon: Icon(
                          Icons.navigation,
                          size: 18,
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                        // REQ-PLAT-039: 48dp minimum tap target. No
                        // `visualDensity: VisualDensity.compact` — it would
                        // shrink this same constraint back below the minimum
                        // (see VisualDensity.effectiveConstraints); the icon
                        // stays visually the same size regardless.
                        padding: const EdgeInsets.all(4),
                        constraints: const BoxConstraints(
                          minWidth: 48,
                          minHeight: 48,
                        ),
                        onPressed: () async {
                          final uri = Uri.parse(geoUri);
                          if (await canLaunchUrl(uri)) await launchUrl(uri);
                        },
                      ),
                    ),
                    Tooltip(
                      message:
                          l10n?.chatViewCopyCoordinatesAction ??
                          'Copy coordinates',
                      child: IconButton(
                        icon: Icon(
                          Icons.copy,
                          size: 18,
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                        // REQ-PLAT-039: see the "Open in maps app" button above.
                        padding: const EdgeInsets.all(4),
                        constraints: const BoxConstraints(
                          minWidth: 48,
                          minHeight: 48,
                        ),
                        onPressed: () {
                          Clipboard.setData(ClipboardData(text: label));
                          ScaffoldMessenger.of(context)
                            ..hideCurrentSnackBar()
                            ..showSnackBar(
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
                    ),
                  ],
                  if (copyLabel.isNotEmpty)
                    Tooltip(
                      message:
                          l10n?.chatViewCopyLocationLabelAction ??
                          'Copy location label',
                      child: IconButton(
                        icon: Icon(
                          Icons.edit_location_alt,
                          size: 18,
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                        // REQ-PLAT-039: see the location-row buttons above.
                        padding: const EdgeInsets.all(4),
                        constraints: const BoxConstraints(
                          minWidth: 48,
                          minHeight: 48,
                        ),
                        onPressed: () {
                          Clipboard.setData(ClipboardData(text: copyLabel));
                          ScaffoldMessenger.of(context)
                            ..hideCurrentSnackBar()
                            ..showSnackBar(
                              SnackBar(
                                content: Text(
                                  l10n?.chatViewLocationCopiedMessage ??
                                      'Location copied',
                                ),
                                duration: Duration(seconds: 2),
                              ),
                            );
                        },
                      ),
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    l10n?.chatViewTapToOpenLabel ?? 'Tap to open',
                    style: TextStyle(
                      fontSize: 10,
                      color: theme.colorScheme.onSurfaceVariant.withValues(
                        alpha: 0.6,
                      ),
                    ),
                  ),
                  if (match != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 1),
                      child: Text(
                        l10n?.chatViewTapToCopyCoordinatesLabel ??
                            'Tap to copy coordinates',
                        style: TextStyle(
                          fontSize: 10,
                          color: theme.colorScheme.onSurfaceVariant.withValues(
                            alpha: 0.5,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// purpose: Image content with optional lazy-loading (#1747): when the
/// user disabled auto-load, show a placeholder that loads on tap.
class _ImageContent extends StatefulWidget {
  /// Exactly one of [imageUrl]/[imageFile] is non-null — see
  /// [BCMessageBubble.imageFile]'s doc comment.
  final String? imageUrl;
  final Map<String, dynamic>? imageFile;
  final String? jobId;
  final String eventId;
  final bool autoLoad;
  final String displayBody;
  final String? alt;
  final num? size;
  final int imageCount;
  final Map<dynamic, dynamic>? info;

  /// Upper bound of the picture's width (a sticker's size setting); null for
  /// the usual cap of what the bubble can offer.
  final double? maxWidth;

  /// REQ-CHAT-040: the sender-declared `info.mimetype` (e.g. 'image/heic'),
  /// used only to give a HEIC/HEIF decode failure a specific, honest error
  /// message instead of the generic "tap to retry" — Flutter's `Image`
  /// widget has no built-in HEIC decoder on Android/Linux, so a HEIC photo
  /// sent from an iOS device fails to decode there no matter how many times
  /// it's retried. Empty string when the event carries no mimetype.
  final String mimeType;
  final VoidCallback onFullscreen;

  /// REQ-CHAT-026 (#665/#1559/#2242): opens the same fullscreen viewer as
  /// [onFullscreen] but pre-zoomed — the thumbnail itself has no room to
  /// "zoom" in place, so a double-tap here opens straight into an animated
  /// zoom-in instead. Null when there's no fullscreen viewer to open at all
  /// (defensive default; the one real call site below always provides it
  /// alongside [onFullscreen]).
  final VoidCallback? onDoubleTapZoom;
  const _ImageContent({
    this.maxWidth,
    this.imageUrl,
    this.imageFile,
    this.jobId,
    required this.eventId,
    required this.autoLoad,
    required this.displayBody,
    this.alt,
    this.size,
    this.imageCount = 1,
    this.info,
    this.mimeType = '',
    required this.onFullscreen,
    this.onDoubleTapZoom,
  });

  @override
  _ImageContentState createState() => _ImageContentState();
}

class _ImageContentState extends State<_ImageContent> {
  late bool _load = widget.autoLoad;
  int _attempt = 0;

  /// B5: width of the media block itself — the image's own declared width
  /// (`info.w`) once loading is on, capped by what the bubble can offer
  /// (the same 0.75×-screen the bubble Container allows, minus its 2px
  /// side padding); the not-loaded/failed placeholders get the same
  /// content-derived width but never shrink below 96px or grow past the
  /// 320px default when the event declares no dimensions. The old
  /// `width: double.infinity` made every media bubble — including a
  /// failed 1×1 image — stretch to the full feed width; the bubble now
  /// hugs this width instead.
  double _mediaWidth(BuildContext context) {
    final cap = widget.maxWidth;
    final w = _uncappedMediaWidth(context);
    return cap != null && w > cap ? cap : w;
  }

  double _uncappedMediaWidth(BuildContext context) {
    final avail = MediaQuery.sizeOf(context).width * 0.75 - 4;
    final infoW = widget.info?['w'];
    final intrinsic = infoW is num && infoW > 0 ? infoW.toDouble() : null;
    if (_load) {
      if (intrinsic == null) return avail;
      return intrinsic > avail ? avail : intrinsic;
    }
    const placeholderDefault = 320.0;
    final base = intrinsic ?? placeholderDefault;
    final floored = base < 96.0 ? 96.0 : base;
    return floored > avail ? avail : floored;
  }

  @override
  Widget build(BuildContext context) {
    final sizeStr = BCMessageBubble._formatSize(widget.size);
    final image = _buildImage(context);
    final countStr = widget.imageCount > 1
        ? '${widget.imageCount} attachments'
        : '';
    final infoW = widget.info?['w'];
    final infoH = widget.info?['h'];
    final dimsStr = infoW is num && infoH is num
        ? '${infoW.toInt()} × ${infoH.toInt()} px'
        : '';
    final alt = widget.alt;
    final altStr = alt == null || alt.isEmpty || BCMessageBubble._isUrl(alt)
        ? ''
        : alt;
    if (sizeStr.isEmpty &&
        countStr.isEmpty &&
        dimsStr.isEmpty &&
        altStr.isEmpty)
      return image;
    final captionStyle = TextStyle(
      fontSize: 11,
      color: Theme.of(context).colorScheme.onSurfaceVariant,
    );
    // B5: caption rows sit inset from the bubble's left edge (the bubble
    // Container's own padding is only 2px for media), so the filename /
    // size / dimensions line reads as text inside the bubble.
    const captionPad = EdgeInsets.symmetric(horizontal: 8);
    final mediaW = _mediaWidth(context);
    return SizedBox(
      width: mediaW,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          image,
          if (altStr.isNotEmpty) ...[
            const SizedBox(height: 2),
            Padding(
              padding: captionPad,
              child: Text(altStr, style: captionStyle),
            ),
          ],
          if (sizeStr.isNotEmpty) ...[
            const SizedBox(height: 2),
            Padding(
              padding: captionPad,
              child: Text(sizeStr, style: captionStyle),
            ),
          ],
          if (dimsStr.isNotEmpty) ...[
            const SizedBox(height: 2),
            Padding(
              padding: captionPad,
              child: Text(dimsStr, style: captionStyle),
            ),
          ],
          if (countStr.isNotEmpty) ...[
            const SizedBox(height: 2),
            Padding(
              padding: captionPad,
              child: Text(countStr, style: captionStyle),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildImage(BuildContext context) {
    final l10n = Localizations.of<L10n>(context, L10n);
    if (!_load) {
      // B5: the "tap to load" card is content-sized, not feed-wide — the
      // SizedBox is what gives the placeholder (and the error/loading cards
      // further down, which ask for `width: double.infinity` inside
      // BCMediaImage) their width; without it they stretch to the bubble's
      // full 0.75×-screen allowance.
      return SizedBox(
        width: _mediaWidth(context),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(8),
          child: InkWell(
            onTap: () => setState(() => _load = true),
            child: Container(
              width: double.infinity,
              height: 120,
              color: Theme.of(context).colorScheme.surfaceContainerHigh,
              alignment: Alignment.center,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.image_outlined,
                    size: 28,
                    color: Theme.of(context).colorScheme.primary,
                  ),
                  const SizedBox(height: 4),
                  Text(
                    l10n?.chatViewTapToLoadImageLabel ?? 'Tap to load image',
                    style: TextStyle(fontSize: 12),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }
    // REQ-THEME-019: this outer GestureDetector (long-press → save-image
    // sheet) is NOT converted this pass. It's onLongPress-only, same shape
    // as the sender-name copy actions elsewhere in this file, and the same
    // InkWell-keyboard-activation limitation applies (Enter/Space only ever
    // invokes `onTap`); on top of that, converting it would nest a SECOND
    // focusable InkWell directly around the one below (onTap/onDoubleTap,
    // which IS converted), producing two Tab stops for what's visually one
    // image. The inner GestureDetector (tap → fullscreen, double-tap →
    // zoom) is fixed instead — see its own comment below — which is the
    // actually-load-bearing, single most-used action here anyway. See
    // REQ-THEME-019.
    //
    // REQ-THEME-037: that "not converted" decision was about keyboard Tab
    // stops, a separate axis from this — this GestureDetector's own default
    // Semantics contribution has never carried a `label`, so it is its own,
    // separate, genuinely unlabeled actionable SemanticsNode (confirmed with
    // a real semantics-tree dump: sibling to, not merged with, "View full
    // image" below). Adding a label here does not add a Tab stop or touch
    // gesture wiring at all, so the tradeoff that ruled out full conversion
    // does not apply to it.
    void showSaveImageSheet() {
      bcHapticFeedback(); // REQ-PLAT-020
      showModalBottomSheet(
        context: context,
        builder: (ctx) => SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Tooltip(
                message:
                    l10n?.chatViewSaveImageTooltip ?? 'Save the image to disk',
                child: ListTile(
                  leading: const Icon(Icons.download),
                  title: Text(l10n?.imagePreviewSaveImage ?? 'Save image'),
                  onTap: () async {
                    Navigator.pop(ctx);
                    try {
                      final String saved;
                      final file = widget.imageFile;
                      if (file != null) {
                        final decryptedPath = await EncryptedMediaCache.resolve(
                          widget.jobId!,
                          file,
                        );
                        if (decryptedPath == null)
                          throw Exception('decrypt failed');
                        saved = await saveLocalFileToDisk(
                          decryptedPath,
                          suggestedName: widget.displayBody,
                        );
                      } else {
                        saved = await saveImageToDisk(widget.imageUrl!);
                      }
                      if (ctx.mounted) {
                        ScaffoldMessenger.of(ctx).showSnackBar(
                          SnackBar(content: Text(Localizations.of<L10n>(ctx, L10n)?.imagePreviewSavedTo(saved) ?? 'Saved to $saved')),
                        );
                      }
                    } catch (e) {
                      if (ctx.mounted) {
                        ScaffoldMessenger.of(ctx).showSnackBar(
                          SnackBar(content: Text(Localizations.of<L10n>(ctx, L10n)?.imagePreviewFailedToSave('$e') ?? 'Failed to save image: $e')),
                        );
                      }
                    }
                  },
                ),
              ),
            ],
          ),
        ),
      );
    }

    // B5: the loaded/attempting image is bounded by _mediaWidth — its own
    // declared size (capped by the feed) — so the bubble hugs the media
    // instead of stretching the image to the bubble's maximum width.
    return SizedBox(
      width: _mediaWidth(context),
      child: Semantics(
        label:
            l10n?.chatViewLongPressSaveImageLabel ?? 'Long-press to save image',
        onLongPress: showSaveImageSheet,
        child: GestureDetector(
          onLongPress: showSaveImageSheet,
          // REQ-THEME-037: this GestureDetector's own default Semantics
          // contribution has never carried a label, so — left at its default —
          // it is its own, separate, genuinely unlabeled actionable
          // SemanticsNode (confirmed with a real semantics-tree dump: a
          // duplicate of the outer Semantics above, not the same node as it, and
          // not merged with "View full image" further down either). Excluding
          // it loses nothing since the outer Semantics above already declares
          // the same onLongPress explicitly; this does not add or remove a Tab
          // stop or touch gesture wiring, so the tradeoff that ruled out full
          // Material/InkWell conversion above does not apply to it.
          excludeFromSemantics: true,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: BCHoverTip(
              semanticsTooltip: true,
              message: widget.onDoubleTapZoom != null
                  ? (maybeL10n(context)?.messageImageTapToViewZoom ?? 'Tap to view full image\nDouble-tap to zoom in\nLong-press to save image')
                  : (maybeL10n(context)?.messageImageTapToView ?? 'Tap to view full image\nLong-press to save image'),
              // REQ-THEME-019: was a bare GestureDetector — reachable by mouse/
              // touch only, invisible to keyboard focus traversal despite being
              // the only way to open the fullscreen viewer. Material + InkWell
              // is focusable and Enter/Space-activatable by default (firing
              // `onTap`; `onDoubleTap`'s zoom-in shortcut stays mouse/touch-
              // only, same tradeoff as the reaction chip/link span above).
              child: Semantics(
                button: true,
                label: l10n?.chatViewViewFullImageLabel ?? 'View full image',
                child: Material(
                  type: MaterialType.transparency,
                  child: InkWell(
                    onTap: widget.onFullscreen,
                    onDoubleTap: widget.onDoubleTapZoom,
                    child: KeyedSubtree(
                      key: ValueKey<int>(_attempt),
                      // B5: the SizedBox around the whole image widget (see
                      // _buildImage) now fixes this block's width — the
                      // image's declared size, capped by the feed — so
                      // `width: double.infinity` below fills THAT box instead
                      // of stretching the media bubble to the bubble
                      // Container's full 0.75×-screen allowance (the old
                      // REQ-MEDIA-008/FC #553 fill-the-bubble behavior,
                      // superseded by the content-width media bubble).
                      // Leaving `height` null makes Image compute it from the
                      // image's natural aspect ratio once `width` is fixed, so
                      // nothing is stretched or squeezed.
                      child: BCMediaImage(
                        url: widget.imageUrl,
                        file: widget.imageFile,
                        jobId: widget.jobId,
                        fit: BoxFit.contain,
                        width: double.infinity,
                        errorBuilder: (_, _, _) {
                          final muted = Theme.of(
                            context,
                          ).colorScheme.onSurfaceVariant;
                          // REQ-CHAT-040 (issues #2539/#3268): a HEIC/HEIF photo
                          // sent from an iOS device has no built-in decoder in
                          // Flutter's `Image` widget on Android/Linux — retrying
                          // can never succeed there, so telling the user to "tap to
                          // retry" is actively misleading. Name the real cause
                          // instead once decoding has genuinely failed for one of
                          // those two mimetypes.
                          final isHeic =
                              widget.mimeType == 'image/heic' ||
                              widget.mimeType == 'image/heif';
                          return Tooltip(
                            message: isHeic
                                ? (maybeL10n(context)?.messageHeicUnsupportedTooltip ?? "This device can't display HEIC photos")
                                : (maybeL10n(context)?.messageImageLoadFailedTooltip ?? 'Failed to load image — tap to retry'),
                            child: InkWell(
                              onTap: isHeic
                                  ? null
                                  : () => setState(() => _attempt++),
                              child: Container(
                                width: double.infinity,
                                height: 120,
                                alignment: Alignment.center,
                                decoration: BoxDecoration(
                                  color: Theme.of(
                                    context,
                                  ).colorScheme.surfaceContainerHigh,
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: LayoutBuilder(
                                  builder: (context, box) {
                                    final errIcon = Icon(
                                      isHeic
                                          ? Icons.image_not_supported_outlined
                                          : Icons.refresh,
                                      size: 24,
                                      color: muted,
                                    );
                                    // A small box (a sticker): the two text
                                    // lines would wrap and overflow, so only
                                    // the icon is drawn; the tooltip and the
                                    // tap still carry the message.
                                    if (box.maxWidth < 140) return errIcon;
                                    return Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    errIcon,
                                    const SizedBox(height: 4),
                                    Text(
                                      isHeic
                                          ? (maybeL10n(context)?.messageHeicUnsupportedTitle ?? 'HEIC photo not supported')
                                          : (maybeL10n(context)?.messageImageLoadFailedTitle ?? 'Image failed to load'),
                                      style: TextStyle(
                                        fontSize: 12,
                                        color: muted,
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      isHeic
                                          ? (maybeL10n(context)?.messageHeicUnsupportedDetail ?? "This device can't decode HEIC images")
                                          : (maybeL10n(context)?.messageTapToRetry ?? 'Tap to retry'),
                                      style: TextStyle(
                                        fontSize: 11,
                                        fontStyle: FontStyle.italic,
                                        color: muted.withValues(alpha: 0.8),
                                      ),
                                    ),
                                  ],
                                    );
                                  },
                                ),
                              ),
                            ),
                          );
                        },
                        loadingBuilder: (context, child, progress) {
                          if (progress == null) return child;
                          return Container(
                            width: double.infinity,
                            height: 120,
                            decoration: BoxDecoration(
                              color: Theme.of(
                                context,
                              ).colorScheme.surfaceContainerHighest,
                              borderRadius: BorderRadius.circular(8),
                            ),
                          );
                        },
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// purpose: Video content in the timeline (REQ-MEDIA-009/011/018/040): shows
/// the extracted poster frame at the video's own aspect ratio when the
/// sender attached one, or a themed placeholder card otherwise — either way
/// sized via [AspectRatio] so nothing is ever stretched, cropped, or
/// squeezed into a square (FC #1962). Tapping opens the in-app fullscreen
/// player where supported ([BCMessageBubble.inAppVideoSupported]); on
/// platforms without a `video_player` backend (Linux, Windows) [onTap]
/// falls back to the pre-existing external-launch behavior instead.
class _VideoContent extends StatefulWidget {
  final String? thumbnailUrl;
  final Map<String, dynamic>? thumbnailFile;
  final String? jobId;
  final double aspectRatio;
  final int? durationSeconds;
  final VoidCallback onTap;
  // The file name (event body, same source as the image bubble's label) so a
  // screen reader can tell which video the play/open button belongs to.
  final String? name;
  // REQ-MEDIA-034: 'autoImages' ("Auto-load images") previously only gated
  // _ImageContent — a video's poster-frame thumbnail always fetched
  // regardless of the toggle, so turning it off didn't stop video preview
  // frames from loading the way it stopped images. Mirrors _ImageContent's
  // own `autoLoad`/`_load` gate exactly: a "Tap to load" placeholder is
  // shown first, and tapping it only reveals the thumbnail (a second tap —
  // widget.onTap — is what actually opens the fullscreen player), just like
  // an image's first tap loads and a second tap opens the viewer.
  final bool autoLoad;
  const _VideoContent({
    required this.thumbnailUrl,
    this.thumbnailFile,
    this.jobId,
    required this.aspectRatio,
    required this.durationSeconds,
    required this.onTap,
    this.name,
    this.autoLoad = true,
  });

  @override
  State<_VideoContent> createState() => _VideoContentState();
}

class _VideoContentState extends State<_VideoContent> {
  bool _thumbnailErrored = false;
  late bool _load = widget.autoLoad;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = Localizations.of<L10n>(context, L10n);
    final ratio = widget.aspectRatio > 0 ? widget.aspectRatio : 16 / 9;
    final durationSeconds = widget.durationSeconds;
    if (!_load) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(8),
        child: InkWell(
          onTap: () => setState(() => _load = true),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 280),
            child: AspectRatio(
              aspectRatio: ratio,
              child: Container(
                color: theme.colorScheme.surfaceContainerHigh,
                alignment: Alignment.center,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.videocam_outlined,
                      size: 28,
                      color: theme.colorScheme.primary,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      l10n?.chatViewTapToLoadVideoPreviewLabel ??
                          'Tap to load video preview',
                      style: TextStyle(fontSize: 12),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }
    final videoName = widget.name;
    final playLabel = BCMessageBubble.inAppVideoSupported
        ? (videoName == null
              ? (l10n?.chatViewPlayVideoLabel ?? 'Play video')
              : (l10n?.chatViewPlayVideoNamedLabel(videoName) ??
                    'Play video $videoName'))
        : (videoName == null
              ? (l10n?.chatViewOpenVideoLabel ?? 'Open video')
              : (l10n?.chatViewOpenVideoNamedLabel(videoName) ??
                    'Open video $videoName'));
    return Tooltip(
      message: playLabel,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(8),
        // REQ-THEME-019: was a bare GestureDetector — reachable by mouse/
        // touch only, invisible to keyboard focus traversal despite being
        // the only way to open the video. Material + InkWell is focusable
        // and Enter/Space-activatable by default; the visible Stack
        // (thumbnail/play icon/duration badge) is excluded from semantics
        // so its own duration-label Text doesn't duplicate into this
        // node's label.
        child: Semantics(
          button: true,
          label: playLabel,
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              onTap: widget.onTap,
              child: ExcludeSemantics(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 280),
                  child: AspectRatio(
                    aspectRatio: ratio,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        Container(
                          color: theme.colorScheme.surfaceContainerHigh,
                        ),
                        if ((widget.thumbnailUrl != null ||
                                widget.thumbnailFile != null) &&
                            !_thumbnailErrored)
                          BCMediaImage(
                            url: widget.thumbnailUrl,
                            file: widget.thumbnailFile,
                            jobId: widget.jobId,
                            fit: BoxFit.contain,
                            errorBuilder: (_, _, _) {
                              WidgetsBinding.instance.addPostFrameCallback((_) {
                                if (mounted)
                                  setState(() => _thumbnailErrored = true);
                              });
                              return const SizedBox.shrink();
                            },
                          )
                        else
                          Icon(
                            Icons.videocam,
                            size: 32,
                            color: theme.colorScheme.primary.withValues(
                              alpha: 0.6,
                            ),
                          ),
                        // Fixed on purpose: black scrim and white glyphs over a
                        // video thumbnail, whatever the theme.
                        Container(color: Color(0x42000000)),
                        const Center(
                          child: Icon(
                            Icons.play_circle_fill,
                            size: 48,
                            color: Color(0xFFFFFFFF),
                          ),
                        ),
                        if (durationSeconds != null)
                          Positioned(
                            right: 6,
                            bottom: 6,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 5,
                                vertical: 1,
                              ),
                              decoration: BoxDecoration(
                                color: Color(0x8A000000),
                                borderRadius: BorderRadius.circular(4),
                              ),
                              child: Text(
                                formatVideoDuration(durationSeconds),
                                style: const TextStyle(
                                  color: Color(0xFFFFFFFF),
                                  fontSize: 11,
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
        ),
      ),
    );
  }
}

class BCReadMarkerDivider extends StatelessWidget {
  const BCReadMarkerDivider({super.key});
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = Localizations.of<L10n>(context, L10n);
    return Tooltip(
      message:
          l10n?.chatViewReadUpToTooltip ??
          'You have read up to this message — messages above are already read',
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        child: Row(
          children: [
            Expanded(
              child: Container(
                height: 1,
                color: theme.colorScheme.primary.withValues(alpha: 0.4),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Text(
                l10n?.readUpToHere ?? 'read up to here',
                style: TextStyle(
                  fontSize: 11,
                  color: theme.colorScheme.primary.withValues(alpha: 0.6),
                ),
              ),
            ),
            Expanded(
              child: Container(
                height: 1,
                color: theme.colorScheme.primary.withValues(alpha: 0.4),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _StatusIcon extends StatelessWidget {
  final BCEventStatus status;

  /// Paint colour; the icon sits on the outgoing bubble's own fill.
  final Color? color;
  final BCDeliveryState delivery;

  /// local-history: the other side deleted this message; the tick becomes a cross.
  final bool deleted;
  const _StatusIcon(
    this.status, {
    this.color,
    this.delivery = BCDeliveryState.sent,
    this.deleted = false,
  });
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = Localizations.of<L10n>(context, L10n);
    if (deleted && status == BCEventStatus.sent) {
      final label =
          l10n?.chatViewDeletedBySenderLabel ??
          'The sender deleted this on their side';
      return withSemanticsId(ChatIds.xTickDeleted, Icon(
        Icons.close,
        key: ChatKeys.xTickDeleted,
        size: 12,
        semanticLabel: label,
        color: theme.colorScheme.error,
      ));
    }
    switch (status) {
      // A static mark, not an indeterminate spinner: a send can sit here for
      // as long as the network is away (an upload offline stays `sending`),
      // and an endless spinner keeps the app drawing frames all that time.
      case BCEventStatus.sending:
        return Icon(
          Icons.arrow_upward,
          size: 12,
          color: color ?? theme.colorScheme.onSurfaceVariant,
        );
      case BCEventStatus.error:
        return Icon(
          Icons.error_outline,
          size: 12,
          color: theme.colorScheme.error,
        );
      case BCEventStatus.sent:
        if (delivery == BCDeliveryState.sent) {
          return withSemanticsId(ChatIds.xTickSent, Icon(
            Icons.check,
            key: ChatKeys.xTickSent,
            size: 12,
            semanticLabel: l10n?.chatViewTickSentLabel ?? 'Sent',
            color: color ?? theme.colorScheme.onSurfaceVariant,
          ));
        }
        final read = delivery == BCDeliveryState.read;
        return withSemanticsId(read ? ChatIds.xTickRead : ChatIds.xTickDelivered, Icon(
          Icons.done_all,
          key: read ? ChatKeys.xTickRead : ChatKeys.xTickDelivered,
          size: 12,
          semanticLabel: read
              ? (l10n?.chatViewTickReadLabel ?? 'Read')
              : (l10n?.chatViewTickDeliveredLabel ??
                    'Delivered to the other side'),
          color: read
              ? BCPalette.of(context).blue
              : (color ?? theme.colorScheme.onSurfaceVariant),
        ));
      // REQ-CHAT-064/065: durably queued (matrix-sdk's own persisted send
      // queue), not yet confirmed — will keep retrying on its own, so this
      // is deliberately NOT the error icon (that would say "gave up", which
      // isn't true here).
      case BCEventStatus.queued:
        return Icon(
          Icons.schedule,
          size: 12,
          color: color ?? theme.colorScheme.onSurfaceVariant,
        );
    }
  }
}

/// Collapsed link-preview toggle: when the room 'linkPreviews' setting is off,
/// a message with a URL shows a small muted hint row ('Show preview') instead
/// of the rich card. Tapping it expands the preview for this message only,
/// tracked in [_forcePreview].
class _CollapsedLinkHint extends StatefulWidget {
  final String url;
  final String domain;
  final OGData? ogData;
  final String? resolvedImage;
  final bool outgoing;

  const _CollapsedLinkHint({
    required this.url,
    required this.domain,
    this.ogData,
    this.resolvedImage,
    required this.outgoing,
  });

  @override
  State<_CollapsedLinkHint> createState() => _CollapsedLinkHintState();
}

class _CollapsedLinkHintState extends State<_CollapsedLinkHint> {
  bool _forcePreview = false;

  /// On-demand OG metadata for this one link, fetched only once the user taps
  /// 'Show preview'.
  ///
  /// With the `linkPreviews` setting off, ChatController.prefetchOGs() fetches
  /// nothing at all — deliberately, so that an unsolicited link can't make the
  /// client reveal the user's IP to its host (see prefetchOGs' doc comment).
  /// That leaves this widget as the only thing that may issue the request, and
  /// only for the single URL the user explicitly asked about.
  OGData? _onDemandOg;

  /// Fetch this link's OG metadata, if the parent didn't already supply it.
  Future<void> _revealPreview() async {
    setState(() => _forcePreview = true);
    if (widget.ogData != null || _onDemandOg != null) return;
    await prefetchOG(widget.url);
    if (!mounted) return;
    setState(() => _onDemandOg = fetchOG(widget.url));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = Localizations.of<L10n>(context, L10n);
    final color = widget.outgoing
        ? theme.colorScheme.onPrimary
        : theme.colorScheme.onSurfaceVariant;
    final og = widget.ogData ?? _onDemandOg;
    if (!_forcePreview) {
      return Tooltip(
        // FC: link previews are off for this room — this hint row is the only
        // affordance that reveals them for the current message, so explain
        // what tapping it does.
        message:
            l10n?.chatViewLinkPreviewOffTooltip ??
            'Link previews are off — tap to show this one',
        child: InkWell(
          onTap: _revealPreview,
          borderRadius: BorderRadius.circular(4),
          child: Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.link, size: 13, color: color),
                const SizedBox(width: 4),
                Text(
                  l10n?.messageBubbleShowPreview(widget.domain) ??
                      'Show preview · ${widget.domain}',
                  style: TextStyle(fontSize: 12, color: color),
                ),
              ],
            ),
          ),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.only(top: 2),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (og != null)
            BCUrlPreview(
              data: og,
              // An on-demand fetch's og:image comes straight out of a web
              // page's meta tag, so it is always a plain http(s) URL — which
              // is exactly what the parent's resolveMxc() would hand back
              // unchanged for the same value (resolveMxcUrl only rewrites
              // `mxc://`), so passing it through directly is equivalent.
              resolvedImage: widget.ogData != null
                  ? widget.resolvedImage
                  : og.image,
            )
          else
            _MinimalLinkCard(url: widget.url, domain: widget.domain),
          InkWell(
            onTap: () => setState(() => _forcePreview = false),
            borderRadius: BorderRadius.circular(4),
            child: Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                l10n?.chatViewHidePreviewLabel ?? 'Hide preview',
                style: TextStyle(
                  fontSize: 11,
                  color: color,
                  decoration: TextDecoration.underline,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Minimal fallback link card shown when 'linkPreviews' is off and no OG
/// metadata is available: domain + URL, tapping opens the link.
class _MinimalLinkCard extends StatelessWidget {
  final String url;
  final String domain;
  const _MinimalLinkCard({required this.url, required this.domain});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return InkWell(
      onTap: () async {
        final target = url.startsWith('matrix.to') ? 'https://$url' : url;
        if (await canLaunchUrl(Uri.parse(target)))
          await launchUrl(Uri.parse(target));
      },
      borderRadius: BorderRadius.circular(8),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: theme.colorScheme.surfaceContainerHigh,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.open_in_new, size: 14, color: theme.colorScheme.primary),
            const SizedBox(width: 6),
            Flexible(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    domain,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: theme.colorScheme.onSurface,
                    ),
                  ),
                  Text(
                    url,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11,
                      color: theme.colorScheme.primary,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Structured error surfaced when an audio seek does not complete within the
/// bounded timeout. Keeps the failure explicit instead of leaving
/// an unhandled 30s platform timeout hanging on the Dart side.
class AudioSeekTimeoutException implements Exception {
  final String message;
  final Duration position;
  const AudioSeekTimeoutException(this.message, {required this.position});
  @override
  String toString() => message;
}


/// Marks the footer time's tap box so [_TimeHitSurface] can find it.
class _TimeHitAnchor extends SingleChildRenderObjectWidget {
  const _TimeHitAnchor({required Widget child}) : super(child: child);
  @override
  RenderObject createRenderObject(BuildContext context) => _RenderTimeAnchor();
}

class _RenderTimeAnchor extends RenderProxyBox {}

/// REQ-THEME-037: the time's tap box is 48x48 but is laid out at the time
/// line's own height (no empty band in the bubble). Parents reject hits
/// outside their layout bounds, so the real tap area is restored here, at the
/// bubble surface: a hit that lands on nothing else inside the surface but
/// within the anchor's 48dp box is forwarded to the time's handler.
class _TimeHitSurface extends SingleChildRenderObjectWidget {
  const _TimeHitSurface({required Widget child}) : super(child: child);
  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderTimeHitSurface();
}

class _RenderTimeHitSurface extends RenderProxyBox {
  _RenderTimeAnchor? _findAnchor(RenderObject node) {
    _RenderTimeAnchor? found;
    void visit(RenderObject o) {
      if (found != null) return;
      if (o is _RenderTimeAnchor) {
        found = o;
        return;
      }
      o.visitChildren(visit);
    }

    node.visitChildren(visit);
    return found;
  }

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    final anchor = _findAnchor(this);
    if (anchor == null || !anchor.hasSize || !anchor.attached) {
      return super.hitTest(result, position: position);
    }
    final toThis = anchor.getTransformTo(this);
    final box = MatrixUtils.transformRect(toThis, Offset.zero & anchor.size);
    final area = Rect.fromCenter(
      center: box.center,
      width: box.width < 48 ? 48 : box.width,
      height: box.height < 48 ? 48 : box.height,
    );
    if (!area.contains(position)) {
      return super.hitTest(result, position: position);
    }
    // Probe first: when the time's own (layout-sized) box is already hit,
    // nothing to add, and adding it twice would register its recognizers twice.
    final probe = BoxHitTestResult();
    super.hitTest(probe, position: position);
    for (final e in probe.path) {
      final t = e.target;
      if (t is RenderObject && _isWithin(t, anchor)) {
        return super.hitTest(result, position: position);
      }
    }
    // Something else with its own tap handling sits here (thread row,
    // reaction chip, link...): that wins, the time's box only fills the rest.
    // The bubble's own SelectionArea listener is the topmost one under this
    // box and is not counted.
    var listeners = 0;
    for (final e in probe.path) {
      final t = e.target;
      if (t is RenderPointerListener && _isWithin(t, this) && !identical(t, this)) {
        listeners++;
      }
    }
    void addAnchor() => result.addWithPaintTransform(
      transform: toThis,
      position: position,
      hitTest: (BoxHitTestResult r, Offset _) =>
          anchor.hitTest(r, position: anchor.size.center(Offset.zero)),
    );
    if (listeners > 1) {
      super.hitTest(result, position: position);
      addAnchor();
    } else {
      // Added first, so the time's tap wins the gesture arena inside its box.
      addAnchor();
      super.hitTest(result, position: position);
    }
    return true;
  }

  static bool _isWithin(RenderObject node, RenderObject ancestor) {
    for (RenderObject? o = node; o != null; o = o.parent) {
      if (identical(o, ancestor)) return true;
    }
    return false;
  }
}

/// local-history: lists every kept version of an edited message, original first.
Future<void> showEditHistoryDialog(BuildContext context, BCEvent event) {
  final l10n = Localizations.of<L10n>(context, L10n);
  final versions = event.editHistory;
  return showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      key: ChatKeys.xEditHistoryDialog,
      title: Text(l10n?.chatViewEditHistoryTitle ?? 'Edit history'),
      content: SizedBox(
        width: 360,
        child: ListView(
          shrinkWrap: true,
          children: [
            for (var i = 0; i < versions.length; i++)
              Semantics(
                identifier: i == 0 ? ChatIds.xEditVersion : null,
                child: ListTile(
                  key: ChatKeys.xEditVersion(i),
                  title: Text('${versions[i]['body']}'),
                  subtitle: i == 0
                      ? Text(l10n?.chatViewEditHistoryOriginal ?? 'Original')
                      : null,
                ),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(),
          child: Text(MaterialLocalizations.of(ctx).closeButtonLabel),
        ),
      ],
    ),
  );
}
