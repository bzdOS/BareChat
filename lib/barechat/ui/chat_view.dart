// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_CHAT_VIEW
/// purpose: The chat screen widget: timeline, composer, header and dialogs.
///
/// Owns the TextEditingControllers and ScrollController and renders the state
/// held by ChatController; data mutation and backend calls live in the
/// controller. Failures the controller reports without a bubble (a failed edit
/// or reply) are shown here as a snackbar.
// END_CHAT_VIEW
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';
import 'package:barechat/barechat/ui/widgets/bc_state_icon.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/app/outgoing_files.dart';
import 'package:barechat/barechat/app/unsent_reply.dart';
import 'package:barechat/barechat/app/app_dirs.dart';
import 'package:barechat/barechat/app/account_drafts.dart';
import 'package:barechat/barechat/app/device_records.dart';
import 'package:barechat/barechat/ui/store_choice.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:barechat/barechat/ui/room_location.dart';
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/backend/rust_sdk_backend.dart'
    show RustSdkBackend;
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/scheduled_send_usecase.dart';
import 'package:barechat/barechat/domain/call_usecase.dart';
import 'package:barechat/barechat/domain/location_beacon_usecase.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/domain/thread_unread.dart';
import 'package:barechat/barechat/domain/translate.dart';
import 'package:barechat/barechat/domain/voice_usecase.dart';
import 'package:barechat/barechat/features/clipboard_media.dart';
import 'package:barechat/barechat/features/contact_export.dart';
import 'package:barechat/barechat/features/motion_prefs.dart';
import 'package:barechat/barechat/features/sent_file_history.dart';
import 'package:barechat/barechat/domain/tenor_gif_service.dart';
import 'package:barechat/barechat/features/video_thumbnailer.dart';
import 'package:barechat/barechat/features/video_note.dart';
import 'package:barechat/barechat/ui/widgets/first_frame_list.dart';
import 'package:barechat/barechat/ui/widgets/video_note_recorder.dart';
import 'package:barechat/barechat/generated/settings.g.dart';
import 'package:barechat/barechat/ui/image_filter_editor.dart';
import 'package:barechat/barechat/ui/sticker_manager.dart';
import 'package:barechat/barechat/ui/thread_view.dart';
import 'package:barechat/barechat/ui/utils.dart';
import 'package:barechat/barechat/ui/widgets/bc_avatar.dart';
import 'package:barechat/barechat/ui/widgets/bc_hover_tip.dart';
import 'package:barechat/barechat/ui/widgets/chat_input.dart';
import 'package:barechat/barechat/generated/design_tokens.g.dart' show BCPalette, BCTokens;
import 'package:barechat/barechat/ui/widgets/composer_focus_ring.dart';
import 'package:barechat/barechat/ui/widgets/emoji_data.dart';
import 'package:barechat/barechat/ui/widgets/emoji_picker.dart';
import 'package:barechat/barechat/ui/widgets/gif_search_sheet.dart';
import 'package:barechat/barechat/ui/widgets/keyboard_capped_composer.dart';
import 'package:barechat/barechat/ui/widgets/media_sheet.dart';
import 'package:barechat/barechat/ui/widgets/message_bubble.dart';
import 'package:barechat/barechat/ui/widgets/recent_files_picker.dart';
import 'package:barechat/config/themes.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:barechat/barechat/features/outgoing_media.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:barechat/barechat/ui/widgets/shell_scope.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart' as intl;
import 'package:url_launcher/url_launcher.dart';

import 'package:barechat/barechat/ui/generated/keys.g.dart'
    show ChatIds, ChatKeys, DialogIds, DialogKeys;
import 'chat_controller.dart';

/// REQ-ROOM-012: what kind of thing a composer `@`-autocomplete row
/// represents — the pre-existing suggestions (the literal `@room`
/// broadcast token and joined-room members) plus, since this fix, the
/// user's joined rooms/spaces matching the typed text too. Drives both the
/// icon/pill each [MentionSuggestion] renders with in the suggestion list
/// (`BCChatViewController.build` below) and how accepting it splices the
/// composer text (`BCChatViewController._acceptSuggestion`).
enum MentionSuggestionKind { everyone, person, room, space }

/// "Who is typing" label with the same name priority as the bubble header
/// (local nickname, room-member display name, localpart).
@visibleForTesting
String typingLabelFor(
  L10n l10n,
  List<String> ids,
  Map<String, String> nicknames,
  Map<String, String> memberNames,
) {
  if (ids.isEmpty) return '';
  String n(String id) => displayNameFor(id, nicknames, memberNames);
  if (ids.length == 1) return n(ids.first);
  if (ids.length == 2) return l10n.chatViewTypingTwo(n(ids[0]), n(ids[1]));
  return l10n.chatViewTypingMany(n(ids[0]), n(ids[1]), ids.length - 2);
}

/// One line of the exported chat text file.
@visibleForTesting
String chatExportLine(
  String time,
  BCEvent ev,
  Map<String, String> nicknames,
  Map<String, String> memberNames,
) =>
    '[$time] ${displayNameFor(ev.senderId ?? '?', nicknames, memberNames)}: ${ev.body}';

/// The one non-interactive confirmation toast (message sent, message
/// scheduled). A floating SnackBar sat just above the
/// composer, over the newest message, and swallowed the pointer events of a
/// long-press on the just-sent message (no message menu opened). So this is
/// an overlay toast at the top of the screen, wrapped in [IgnorePointer]: it
/// never takes input and never covers the newest-message area. Its text stays
/// in the semantics tree as a live region.
class ChatViewSentToast {
  static OverlayEntry? _current;

  static void show(
    BuildContext context, {
    String? text,
    Duration duration = const Duration(seconds: 1),
  }) {
    final overlay = Overlay.maybeOf(context, rootOverlay: true);
    if (overlay == null) return;
    text ??= L10n.of(context).chatViewMessageSent;
    _current?.remove();
    _current?.dispose();
    late final OverlayEntry entry;
    void done() {
      if (_current == entry) _current = null;
      entry.remove();
      entry.dispose();
    }

    entry = OverlayEntry(
      builder: (ctx) =>
          _SentToastBody(text: text!, duration: duration, onDone: done),
    );
    _current = entry;
    overlay.insert(entry);
  }
}

class _SentToastBody extends StatefulWidget {
  const _SentToastBody({
    required this.text,
    required this.duration,
    required this.onDone,
  });
  final String text;
  final Duration duration;
  final VoidCallback onDone;

  @override
  State<_SentToastBody> createState() => _SentToastBodyState();
}

class _SentToastBodyState extends State<_SentToastBody>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c;

  @override
  void initState() {
    super.initState();
    // Visible for [duration] plus a short fade in and out.
    _c = AnimationController(
      vsync: this,
      duration: widget.duration + const Duration(milliseconds: 300),
    )..forward().whenComplete(widget.onDone);
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final opacity = TweenSequence<double>([
      TweenSequenceItem(tween: Tween(begin: 0.0, end: 1.0), weight: 150),
      TweenSequenceItem(
        tween: ConstantTween(1.0),
        weight: widget.duration.inMilliseconds.toDouble(),
      ),
      TweenSequenceItem(tween: Tween(begin: 1.0, end: 0.0), weight: 150),
    ]).animate(_c);
    return Positioned(
      top: MediaQuery.paddingOf(context).top + kToolbarHeight + 8,
      left: 16,
      right: 16,
      child: IgnorePointer(
        child: FadeTransition(
          opacity: opacity,
          child: Center(
            child: Semantics(
              liveRegion: true,
              child: Material(
                color: theme.colorScheme.inverseSurface,
                elevation: 4,
                borderRadius: BorderRadius.circular(8),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 12,
                  ),
                  child: Text(
                    widget.text,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: theme.colorScheme.onInverseSurface,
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

/// One row of the composer's `@`-triggered autocomplete list. Rooms/spaces
/// carry [roomId] (what accepting the suggestion actually links to) and
/// [sublabel] (canonical alias, or id if it has none) so two same-named
/// rooms remain distinguishable in the list — neither applies to a person
/// or the `@room` token, which have no room to link to.
class MentionSuggestion {
  final MentionSuggestionKind kind;
  final String label;
  final String? roomId;
  final String? sublabel;

  const MentionSuggestion.person(this.label)
    : kind = MentionSuggestionKind.person,
      roomId = null,
      sublabel = null;
  const MentionSuggestion.everyone()
    : kind = MentionSuggestionKind.everyone,
      label = '@room',
      roomId = null,
      sublabel = null;
  const MentionSuggestion.room(
    this.label, {
    required this.roomId,
    this.sublabel,
  }) : kind = MentionSuggestionKind.room;
  const MentionSuggestion.space(
    this.label, {
    required this.roomId,
    this.sublabel,
  }) : kind = MentionSuggestionKind.space;
}

/// The joined room next to [currentId] in [orderedRooms] (which must already
/// be in the core's chat-list order), wrapping around; null when there is
/// nothing to switch to. No order is decided here.
BCRoom? adjacentJoinedRoom(
  List<BCRoom> orderedRooms,
  String currentId, {
  required bool forward,
}) {
  final rooms = orderedRooms
      .where((r) => r.membership == BCMembership.join)
      .toList();
  if (rooms.length < 2) return null;
  final idx = rooms.indexWhere((r) => r.id == currentId);
  if (idx < 0) return null;
  final next = forward
      ? (idx + 1) % rooms.length
      : (idx - 1 + rooms.length) % rooms.length;
  final target = rooms[next];
  return target.id == currentId ? null : target;
}

/// Pure candidate-building logic behind `_loadMentions` below (REQ-ROOM-012)
/// — filtering [members]/[rooms] against the typed [query] needs no live
/// backend or widget state, so (like [resolveSlashCommandTarget]/
/// [lennyText] below) it's split out here to be directly unit-tested rather
/// than only reachable through a live `BCChatViewController`. Caps each
/// category at 5 matches, same as the pre-existing member cap, so a room
/// with many members/rooms doesn't flood the (scrollable, but still
/// finite-height) suggestion list.
List<MentionSuggestion> buildMentionSuggestions(
  String query, {
  required List<BCUser> members,
  required List<BCRoom> rooms,
}) {
  final q = query.toLowerCase();
  return [
    if ('room'.startsWith(q)) const MentionSuggestion.everyone(),
    ...members
        .where((m) => m.userId.toLowerCase().contains(q))
        .take(5)
        .map((m) => MentionSuggestion.person(m.displayName ?? m.userId)),
    ...rooms.where((r) => r.displayName.toLowerCase().contains(q)).take(5).map((
      r,
    ) {
      final label = r.displayName;
      final sublabel = r.canonicalAlias ?? r.id;
      return r.isSpace
          ? MentionSuggestion.space(label, roomId: r.id, sublabel: sublabel)
          : MentionSuggestion.room(label, roomId: r.id, sublabel: sublabel);
    }),
  ];
}

/// Pure "what should picking [suggestion] do to the composer text" logic
/// behind `BCChatViewController._acceptSuggestion` — computing the new text
/// and cursor offset from [text]/[cursorOffset] touches no widget state, so
/// (like [buildMentionSuggestions] above) it's directly unit-testable.
/// Returns null when [cursorOffset] isn't actually preceded by an `@` (the
/// suggestion list should never be showing in that case, but this mirrors
/// `_acceptSuggestion`'s own pre-existing no-op guard rather than throwing).
///
/// A person/`@room` suggestion is spliced in as literal `@<label>` text,
/// same as always. A room/space suggestion isn't a Matrix user — there's no
/// MXID to write after an `@` — so it instead inserts a real matrix.to
/// permalink ([permalinkFor], message_bubble.dart: the same convention this
/// codebase already uses for room links everywhere else) in place of the
/// whole typed `@query`, with no leftover literal `@` (which would
/// otherwise read as `@https://matrix.to/...`).
({String text, int cursorOffset})? applyMentionSuggestion(
  MentionSuggestion suggestion, {
  required String text,
  required int cursorOffset,
}) {
  final cursor = cursorOffset > text.length ? text.length : cursorOffset;
  final before = text.substring(0, cursor);
  final atIdx = before.lastIndexOf('@');
  if (atIdx < 0) return null;
  final after = text.substring(cursor);
  if (suggestion.kind == MentionSuggestionKind.room ||
      suggestion.kind == MentionSuggestionKind.space) {
    final link = permalinkFor(suggestion.roomId!);
    return (
      text: '${before.substring(0, atIdx)}$link $after',
      cursorOffset: atIdx + link.length + 1,
    );
  }
  return (
    text: '${before.substring(0, atIdx)}@${suggestion.label} $after',
    cursorOffset: atIdx + suggestion.label.length + 2,
  );
}

/// REQ-SMALL-004: resolves the leading `@<name>` in a slash command's args
/// (e.g. `/kick @Bob Smith annoying` or `/kick @user:server.org reason`)
/// against the room's [members] by display name or MXID local part —
/// exactly the same matching [mentionedUserIds] already does for a
/// plain-text `@mention` in a regular message body. Needed because the
/// composer's own mention autocomplete (`_acceptSuggestion` below) inserts
/// a member's *display name*, not their raw MXID; without this, a slash
/// command whose target came from picking a suggestion for a member with a
/// display name set (the common case) sends that display name — including
/// any spaces in it — to a backend call expecting `@user:server`, which
/// fails to parse it as a user id.
///
/// Falls back to the pre-existing behavior (the first whitespace-separated
/// token, so a manually-typed full MXID — which never contains a space —
/// still works exactly as before) when [argsText] doesn't start with `@`,
/// or starts with `@` but matches no member. Like [mentionedUserIds], this
/// doesn't disambiguate two members who happen to share a display name —
/// the same pre-existing limitation of text-based mention matching, not a
/// new one.
///
/// Returns `(userId, remainingArgs)` — `remainingArgs` is whatever text
/// followed the matched name (trimmed), e.g. a kick/ban reason.
(String, String) resolveSlashCommandTarget(
  String argsText,
  List<BCUser> members,
) {
  if (!argsText.startsWith('@')) return _splitFirstToken(argsText);
  final body = argsText.substring(1);
  // Longest name wins, so e.g. a member literally named "Bob" can't
  // shadow another member named "Bob Smith" when both are prefixes of the
  // typed text.
  final byName = <String, String>{}; // candidate name -> that member's userId
  for (final m in members) {
    final name = m.displayName;
    if (name != null && name.isNotEmpty) byName[name] = m.userId;
    final local = m.userId.startsWith('@')
        ? m.userId.substring(1).split(':').first
        : m.userId;
    if (local.isNotEmpty) byName.putIfAbsent(local, () => m.userId);
  }
  // The longest name that fits the typed text wins: a scan for the maximum,
  // no ordering (two different names cannot both fit at the same length).
  String? best;
  for (final name in byName.keys) {
    final matches = body == name || body.startsWith('$name ');
    if (!matches) continue;
    if (best == null || name.length > best.length) best = name;
  }
  if (best == null) return _splitFirstToken(argsText);
  final remaining = body.length > best.length
      ? body.substring(best.length).trim()
      : '';
  return (byName[best]!, remaining);
}

(String, String) _splitFirstToken(String argsText) {
  final parts = argsText.split(' ');
  final remaining = parts.skip(1).join(' ').trim();
  return (parts.first, remaining);
}

/// REQ-CHAT-015 (FluffyChat #281): the exact text the `/lenny` slash
/// command sends — [args] (anything typed after the command) with the
/// kaomoji appended, matching the same "text + face" convention
/// Discord/Element use rather than requiring the Unicode to be typed or
/// pasted by hand. Pulled out as a pure function (unlike every other slash
/// command's inline body in `_handleSlashCommand`) specifically so it has
/// a real unit test: that switch statement is a private method on a
/// StatefulWidget's State with a hard dependency on a live BareChatBackend
/// singleton, with no existing seam to construct a fake one for a test
/// (see chat_timeline.xml's REQ-CHAT-015 audit note).
String lennyText(String args) =>
    args.isEmpty ? '( ͡° ͜ʖ ͡°)' : '$args ( ͡° ͜ʖ ͡°)';

/// REQ-CHAT-015 (FluffyChat #281): same as [lennyText], for `/shrug`.
String shrugText(String args) =>
    args.isEmpty ? r'¯\_(ツ)_/¯' : '$args ¯\\_(ツ)_/¯';

/// Heights of the reference's chat screen.
const double _wideHeaderHeight = 64;
const double _encryptionStripHeight = 26;

/// Whether a horizontal drag on the chat screen is a real room-switch swipe:
/// a fast fling that also travelled a real distance. A bare click that
/// wobbled a pixel or two is not.
@visibleForTesting
bool isDeliberateRoomSwipe({
  required double velocity,
  required double distance,
}) => velocity.abs() >= 300 && distance.abs() >= 40;

class BCChatView extends StatefulWidget {
  final String roomId;

  /// REQ-CHAT-016/FC #276: pre-fills the composer's reply target when this
  /// room is opened specifically to reply to something from outside its own
  /// timeline — e.g. story_reply.dart opens a DM with a story's author and
  /// hands the real story BCEvent here, so the reply-context bar shows the
  /// actual story instead of the DM opening with no context at all. Null in
  /// every ordinary "open this room" navigation.
  final BCEvent? initialReplyTo;

  /// #41/#117/#210/#636 (REQ-PUSH-001/REQ-MISC-005): set when this room was
  /// opened by tapping a notification that named a specific event, or from
  /// a matrix.to permalink/im.barechat:// deep link that did the same
  /// (both thread this through as the `?event=` query param — see
  /// routes.dart). Once that event is loaded,
  /// [BCChatViewController._maybeJumpToNotificationEvent] scrolls to and
  /// highlights it — otherwise the room would always open on the newest
  /// message regardless of which one was actually named. Null for every
  /// ordinary "open this room" navigation.
  final String? initialEventId;

  /// Test seam: builds the voice use case instead of the real recorder-backed
  /// one. Null in production.
  @visibleForTesting
  final VoiceUseCase Function(MatrixBackend backend)? voiceFactory;
  const BCChatView({
    super.key,
    required this.roomId,
    this.initialReplyTo,
    this.initialEventId,
    this.voiceFactory,
  });

  @override
  BCChatViewController createState() => BCChatViewController();
}

/// Offset that brings [box] flush with the leading edge of the viewport it
/// sits in, clamped to what [position] actually allows.
///
/// Returns null when [box] is not inside a scrollable viewport — the caller
/// then waits for a later frame instead of scrolling to a guessed offset. This
/// is the layout-measured replacement for a fixed "120 px per message"
/// assumption: bubble height follows the text's line count, so no constant
/// survives contact with a real room.
double? revealOffsetFor(
  RenderBox box,
  ScrollPosition position, {
  double alignment = 0.0,
}) {
  final viewport = RenderAbstractViewport.maybeOf(box);
  if (viewport == null) return null;
  final target = viewport.getOffsetToReveal(box, alignment);
  return target.offset.clamp(
    position.minScrollExtent,
    position.maxScrollExtent,
  );
}

// Base state holding the private members shared by the chat view controller
// and its behavior mixins. Lives in the same library so mixins can access the
// private fields while keeping the controller class small.
abstract class BCChatViewState extends State<BCChatView>
    with ErrorHandler<BCChatView>, WidgetsBindingObserver {
  /// The message-search toggle, shared by the app bar's button and the
  /// accessibility wrapper around it: the wrapper owns the semantics node, so
  /// it has to be able to run the action itself (see its REQ-PLAT-058 note).
  void _toggleMessageSearch() {
    final hadQuery = _ctrl.searchMode && _ctrl.searchQuery.isNotEmpty;
    if (_ctrl.searchMode) _searchCtrl.clear();
    _ctrl.toggleSearch();
    if (hadQuery) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(L10n.of(context).chatViewSearchCleared)),
      );
    }
  }

  /// Selection mode on/off, shared by the app bar's button and its
  /// accessibility wrapper.
  void _toggleSelectionMode() {
    setState(() {
      _ctrl.selectionMode = !_ctrl.selectionMode;
      _ctrl.selected.clear();
    });
    _focusNode.requestFocus();
  }

  /// Key on the room-options popup. `PopupMenuButton` exposes no controller in
  /// this Flutter version, so this is how its accessibility wrapper opens the
  /// menu: `PopupMenuButtonState.showButtonMenu()` -- the entry point Flutter's
  /// own doc comment names for exactly this purpose.
  final GlobalKey<PopupMenuButtonState<String>> _roomOptionsMenuKey =
      GlobalKey<PopupMenuButtonState<String>>();
  final TextEditingController _textController = TextEditingController();

  /// The account this chat is shown under: its unsent text is kept for it.
  String? _draftAccount;

  /// What the person typed and has not sent. While a message is being edited
  /// the field holds that message; the draft is what was there before.
  String get _unsentText =>
      _ctrl.editing != null ? _preEditDraft ?? '' : _textController.text;
  final ScrollController _scrollController = ScrollController();

  /// One key per rendered timeline row, so a jump can ask where a row actually
  /// landed instead of predicting it (see [revealOffsetFor]).
  final Map<String, GlobalKey> _timelineRowKeys = <String, GlobalKey>{};
  final FocusNode _focusNode = FocusNode(debugLabel: 'chat_composer_field');
  final BareChatBackend _backend = BareChatBackend.screen();
  late ChatController _ctrl;

  final _searchCtrl = TextEditingController();
  final _searchFocusNode = FocusNode(debugLabel: 'chat_search_field');
  final _editCtrl = TextEditingController();

  /// REQ-CHAT-042: the composer's draft text captured the instant edit mode
  /// is entered (_startEdit overwrites `_textController` with the message
  /// being edited), so cancelling the edit can restore it instead of
  /// discarding whatever the user had already typed before they tapped
  /// "Edit". Null once there is nothing to restore (not editing, or already
  /// restored/consumed).
  String? _preEditDraft;
  String? _highlightedId;
  int _searchMatchIndex = 0;
  int _unreadCycleIndex = 0;
  Timer? _highlightTimer;
  bool _isRecording = false;
  final FilePreparation _preparing = FilePreparation();
  Timer? _recordingTimer;
  // Ticks every second while recording; only [RecordingStatusLine] listens,
  // so the per-second tick does not rebuild the whole ChatView.
  final ValueNotifier<int> _recordElapsedNotifier = ValueNotifier<int>(0);
  int get _recordElapsed => _recordElapsedNotifier.value;
  set _recordElapsed(int v) => _recordElapsedNotifier.value = v;
  // REQ-CHAT-008: the just-finished recording's real elapsed time, captured
  // right before `_recordElapsed` resets to 0, so the send can attach a real
  // `info.duration`. A failed voice send is held by the core (it keeps the
  // bytes and the duration); nothing here is read again for a retry.
  int? _lastRecordingDurationMs;
  bool _showScrollFab = false;
  bool _newBelow = false;
  bool _headerExpanded = true;
  bool? _favouriteOverride;
  int _scrollPercent = 0;
  String? _lastNewestId;
  Timer? _typingTimer;
  List<MentionSuggestion> _mentionResults = [];
  List<String> _emojiSuggestions = [];
  int _suggestionIndex = 0;
  final List<String> _history = <String>[];
  int _historyIndex = 0;
  final Map<String, String> _memberAvatars = {};
  final Map<String, String> _memberNames = {};
  // REQ-CHAT-060: userId -> presence string ('online'/'unavailable'/
  // 'offline'/'' unknown), refreshed alongside avatars and on a timer.
  final Map<String, String> _memberPresence = {};
  Timer? _presenceTimer;

  // A chat view can end up with no backend underneath it. Logout drops the
  // handle, and when the at-rest key could not be dropped (no secret service
  // on the machine) it used to STAY dropped for the rest of the session — so
  // the next room opened read `BareChatBackend().backend` from a field
  // initialiser, a hard null check, and the screen came up red. Both use
  // cases are now built on first use instead of at construction, and [build]
  // returns a plain placeholder while there is no backend to build them from.
  VoiceUseCase? _voiceCase;
  CallUseCase? _callBackend;

  VoiceUseCase get _voice => _voiceCase ??=
      widget.voiceFactory?.call(_liveBackend()) ?? VoiceUseCase(_liveBackend());
  CallUseCase get _callUseCase => _callBackend ??= CallUseCase(_liveBackend());

  /// The backend this room talks to, or a plain "the session is gone"
  /// placeholder — never a null-check crash. Only reached once [build] has
  /// confirmed there is a backend; kept explicit so a future call site
  /// outside [build] fails as readable text rather than as a red screen.
  MatrixBackend _liveBackend() {
    final backend = _backend;
    if (!backend.isInitialized) {
      throw StateError(
        'this room was used after its session ended: no backend is left',
      );
    }
    return backend.backend;
  }

  StreamSubscription? _syncStatusSub;
  StreamSubscription? _syncErrorSub;
  Timer? _offlineTimer;
  bool _syncOnline = false;
  // True only after the first successful sync has landed (or, for a view
  // opened later, when the backend already reports one: see
  // [_seedSyncStateFromBackend]). Gates the offline
  // banner so a transient failure during the initial sync window is not
  // reported as "connection lost" (which would flash "Sending disabled" on a
  // healthy network).
  bool _initialSyncDone = false;
  // True from the moment the app returns to the foreground until the first
  // sync result (or a short grace period) after it. The process was frozen in
  // the background, so the connection the sync was holding is dead and the
  // first requests after the return fail — that is not evidence the network
  // is down, so the "offline" banner must not flash during that window.
  bool _resyncPending = false;
  Timer? _resumeGraceTimer;
  String? _lastSyncError;
  bool _joiningRoom = false;
  bool _uploading = false;
  // Multi-file upload progress (REQ-CHAT-002/REQ-MEDIA-042): non-null total
  // while a batch of picked files is uploading, so the composer footer can
  // show "Uploading… (2/5)" instead of a single indeterminate label.
  int? _uploadTotal;
  int _uploadDone = 0;
  // Staged clipboard-paste image (REQ-MEDIA-014/015/033): set by Ctrl+V/Cmd+V
  // or the composer's paste button, shown as a draft attachment above the
  // input, and uploaded only when the user actually taps Send.
  ClipboardImage? _pendingImage;
  // Staged multi-file/multi-image batch (REQ-MEDIA-030/042): populated by
  // the general file picker or a multi-image/video selection, shown as a
  // removable list above the composer (BCPendingFilesBar), and only
  // actually uploaded+sent (one message per file) when Send is tapped —
  // see _sendStaged/_sendMessage.
  List<StagedAttachment> _pendingFiles = [];
  // "Remove metadata" toggle of the send dialog; off by default (D7).
  bool _removeMetadata = false;
  // FC #2142: only auto-scroll to the first unread message once per room open.
  bool _autoJumpedUnread = false;
  // #41/#117/#210/#636 (REQ-PUSH-001/REQ-MISC-005): only auto-scroll to a
  // notification's/permalink's target event once per room open.
  bool _autoJumpedToNotifEvent = false;
  // REQ-CHAT-039: the event id [BCChatViewController.jumpToEvent] is
  // currently trying to scroll to and highlight, re-armed on every call
  // (including to the SAME id as last time) rather than a one-shot "already
  // handled" flag — see jumpToEvent's own doc comment for why that matters.
  String? _pendingJumpEventId;
}

// ---------------------------------------------------------------------------
// Slash commands
// ---------------------------------------------------------------------------
mixin ChatSlashCommands on BCChatViewState {
  /// REQ-SMALL-004: best-effort member lookup for [resolveSlashCommandTarget]
  /// — a failed fetch (e.g. offline) just means "no member matched",
  /// falling back to treating [args] as a literal id/first-token exactly
  /// like before this fix, never blocking the command.
  Future<(String, String)> _resolveTarget(String args) async {
    var members = const <BCUser>[];
    try {
      members = await _backend.getMembers(widget.roomId);
    } catch (_) {}
    return resolveSlashCommandTarget(args, members);
  }

  /// REQ-CHAT-015 (FluffyChat issue #163, "/alias command for aliasing
  /// commands"): if [cmd] is a user-defined alias (see 'alias'/'unalias'
  /// below and [AppState.aliasExpansion]), re-dispatch as the command it
  /// expands to instead of falling through to `default: return false`.
  /// [depth] caps recursive expansion (an alias can expand to another
  /// alias) so a cycle — alias `a` → `/b`, alias `b` → `/a` — can't loop
  /// forever; 5 levels is far more than any real alias chain needs.
  /// 'alias'/'unalias' are deliberately never themselves aliasable, so
  /// managing aliases can never be shadowed by a same-named one.
  Future<bool> _handleSlashCommand(String text, {int depth = 0}) async {
    final parts = text.substring(1).split(' ');
    final cmd = parts.first.toLowerCase();
    final args = parts.skip(1).join(' ').trim();

    if (cmd != 'alias' && cmd != 'unalias' && depth < 5) {
      final expansion = AppState().aliasExpansion(cmd);
      if (expansion != null) {
        final expansionCmd = expansion.startsWith('/')
            ? expansion.substring(1)
            : expansion;
        final expandedText = args.isEmpty
            ? '/$expansionCmd'
            : '/$expansionCmd $args';
        return _handleSlashCommand(expandedText, depth: depth + 1);
      }
    }

    switch (cmd) {
      case 'alias':
        if (args.isEmpty) {
          final aliases = AppState().slashAliases;
          if (mounted) {
            final message = aliases.isEmpty
                ? L10n.of(context).chatViewNoAliasesDefined
                : aliases.entries
                      .map((e) => '/${e.key} → /${e.value}')
                      .join('\n');
            showDialog<void>(
              context: context,
              builder: (ctx) => AlertDialog(
                title: Text(L10n.of(ctx).chatViewCommandAliasesTitle),
                content: Text(message),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(ctx),
                    child: Text(L10n.of(ctx).close),
                  ),
                ],
              ),
            );
          }
          return true;
        }
        final aliasParts = args.split(' ');
        final aliasName = aliasParts.first.toLowerCase();
        final aliasTarget = aliasParts.skip(1).join(' ').trim();
        if (aliasTarget.isEmpty) {
          if (mounted) showError(L10n.of(context).chatViewAliasUsageError);
          return true;
        }
        await AppState().setSlashAlias(aliasName, aliasTarget);
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(L10n.of(context).chatViewAliasSaved(aliasName)),
            ),
          );
        }
        return true;
      case 'unalias':
        if (args.isEmpty) return false;
        final removedName = args.trim().toLowerCase();
        await AppState().removeSlashAlias(removedName);
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(L10n.of(context).chatViewAliasRemoved(removedName)),
            ),
          );
        }
        return true;
      case 'join':
        if (args.isEmpty) return false;
        try {
          await _backend.joinRoom(args);
          if (mounted)
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(L10n.of(context).chatViewJoinedRoom(args)),
              ),
            );
        } catch (e) {
          if (mounted) showError(e);
        }
        return true;
      case 'leave':
        try {
          await _backend.leaveRoom(widget.roomId);
          if (mounted) closeChat(context);
        } catch (e) {
          if (mounted) showError(e);
        }
        return true;
      case 'forget':
        try {
          await _backend.leaveRoom(widget.roomId);
          await _backend.forgetRoom(widget.roomId);
          if (mounted) closeChat(context);
        } catch (e) {
          if (mounted) showError(e);
        }
        return true;
      case 'kick':
        if (args.isEmpty) return false;
        // REQ-SMALL-004: resolve against the member list first — the
        // composer's mention autocomplete inserts a display name (which may
        // itself contain spaces), not a raw MXID; a plain split(' ') alone
        // would treat only its first word as the target and mangle the rest
        // into the reason.
        final (kickUserId, kickReason) = await _resolveTarget(args);
        if (kickUserId.isEmpty) return false;
        try {
          await _backend.kickUser(
            widget.roomId,
            kickUserId,
            reason: kickReason.isNotEmpty ? kickReason : null,
          );
          if (mounted)
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(L10n.of(context).chatViewKickedUser(kickUserId)),
              ),
            );
        } catch (e) {
          if (mounted) showError(e);
        }
        return true;
      case 'ban':
        if (args.isEmpty) return false;
        final (banUserId, banReason) = await _resolveTarget(args);
        if (banUserId.isEmpty) return false;
        try {
          await _backend.banUser(
            widget.roomId,
            banUserId,
            reason: banReason.isNotEmpty ? banReason : null,
          );
          if (mounted)
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(L10n.of(context).chatViewBannedUser(banUserId)),
              ),
            );
        } catch (e) {
          if (mounted) showError(e);
        }
        return true;
      case 'unban':
        if (args.isEmpty) return false;
        final (unbanUserId, _) = await _resolveTarget(args);
        try {
          await _backend.unbanUser(widget.roomId, unbanUserId);
          if (mounted)
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  L10n.of(context).chatViewUnbannedUser(unbanUserId),
                ),
              ),
            );
        } catch (e) {
          if (mounted) showError(e);
        }
        return true;
      case 'invite':
        if (args.isEmpty) return false;
        final (inviteUserId, _) = await _resolveTarget(args);
        try {
          await _backend.inviteUser(widget.roomId, inviteUserId);
          if (mounted)
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  L10n.of(context).chatViewInvitedUser(inviteUserId),
                ),
              ),
            );
        } catch (e) {
          if (mounted) showError(e);
        }
        return true;
      case 'nick':
        if (args.isEmpty) return false;
        try {
          await _backend.setDisplayName(args);
          if (mounted)
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text(L10n.of(context).chatViewNickSet(args))),
            );
        } catch (e) {
          if (mounted) showError(e);
        }
        return true;
      case 'topic':
        if (args.isEmpty) return false;
        try {
          await _backend.setRoomTopic(widget.roomId, args);
          if (mounted)
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text(L10n.of(context).chatViewTopicUpdated)),
            );
        } catch (e) {
          if (mounted) showError(e);
        }
        return true;
      case 'roomname':
        if (args.isEmpty) return false;
        try {
          await _backend.setRoomName(widget.roomId, args);
          if (mounted)
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text(L10n.of(context).chatViewRoomRenamed)),
            );
        } catch (e) {
          if (mounted) showError(e);
        }
        return true;
      case 'me':
        if (args.isEmpty) return false;
        // REQ-CHAT-011: a real `m.emote` event (msgtype), not a plain
        // `m.text` message with a hand-written "* user " prefix — so other
        // clients (and this one) render it with proper emote styling, and
        // editing it later never re-feeds a literal "*" through markdown.
        try {
          await _backend.sendMessage(
            widget.roomId,
            jsonEncode({'body': args, 'msgtype': 'm.emote'}),
          );
        } catch (e) {
          if (mounted) showError(e);
        }
        return true;
      case 'markread':
        final app = AppState();
        if (app.unreadRooms.contains(widget.roomId)) {
          await app.toggleUnread(widget.roomId);
        }
        final latestId = _ctrl.events.first.id;
        try {
          // barechat_mark_read now sends a real public m.read receipt (not
          // just the private fully_read marker), so this must honor "Send
          // read receipts" like chat_controller.dart's own read-marking
          // path already does — clearing the local unread flag above stays
          // unconditional, only the network receipt is gated.
          if (app.boolOf(SettingKeys.sendReadReceipts)) {
            await _backend.markRead(widget.roomId, latestId);
          }
          if (mounted)
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text(L10n.of(context).chatViewMarkedAsRead)),
            );
        } catch (e) {
          if (mounted) showError(e);
        }
        return true;
      case 'react':
        if (args.isEmpty) return false;
        // through the controller: the chip is there before the server answers
        await _ctrl.sendReaction(
          _ctrl.events.first.id,
          args,
          onError: (e) {
            if (mounted) showError(e);
          },
        );
        return true;
      case 'help':
        if (mounted) _showSlashHelp();
        return true;
      // REQ-CHAT-015 (FluffyChat #281): kaomoji shortcuts — send the given
      // text (if any) with the face appended, same convention Discord/
      // Element use, rather than requiring the user to type/paste the
      // Unicode themselves.
      case 'lenny':
        try {
          await _backend.sendTextMessage(widget.roomId, lennyText(args));
        } catch (e) {
          if (mounted) showError(e);
        }
        return true;
      case 'shrug':
        try {
          await _backend.sendTextMessage(widget.roomId, shrugText(args));
        } catch (e) {
          if (mounted) showError(e);
        }
        return true;
      default:
        return false;
    }
  }

  void _showSlashHelp() {
    showModalBottomSheet(
      context: context,
      // REQ-CHAT-015: the list is long enough (now 19 entries, since this
      // pass added /alias and /unalias) that on a real phone-height
      // screen it can exceed the sheet's available height — wrapped in a
      // SingleChildScrollView so every entry stays reachable regardless
      // of screen size or how many commands exist, instead of silently
      // extending past the visible area with no way to scroll to the
      // rest.
      builder: (ctx) {
        final l10n = L10n.of(ctx);
        return SafeArea(
          child: SingleChildScrollView(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    l10n.chatViewSlashCommandsTitle,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const SizedBox(height: 12),
                  _slashHelpItem(
                    '/join',
                    '#room:server',
                    l10n.chatViewCmdJoinDesc,
                  ),
                  _slashHelpItem('/leave', '', l10n.commandHint_leave),
                  _slashHelpItem('/forget', '', l10n.chatViewCmdForgetDesc),
                  _slashHelpItem('/markread', '', l10n.chatViewCmdMarkreadDesc),
                  _slashHelpItem(
                    '/kick',
                    '@user reason',
                    l10n.chatViewCmdKickDesc,
                  ),
                  _slashHelpItem(
                    '/ban',
                    '@user reason',
                    l10n.chatViewCmdBanDesc,
                  ),
                  _slashHelpItem('/unban', '@user', l10n.chatViewCmdUnbanDesc),
                  _slashHelpItem(
                    '/invite',
                    '@user',
                    l10n.chatViewCmdInviteDesc,
                  ),
                  _slashHelpItem('/nick', 'name', l10n.chatViewCmdNickDesc),
                  _slashHelpItem('/topic', 'text', l10n.chatViewCmdTopicDesc),
                  _slashHelpItem(
                    '/roomname',
                    'name',
                    l10n.chatViewCmdRoomnameDesc,
                  ),
                  _slashHelpItem('/me', 'action', l10n.chatViewCmdMeDesc),
                  _slashHelpItem('/react', 'emoji', l10n.chatViewCmdReactDesc),
                  _slashHelpItem('/lenny', '', l10n.chatViewCmdLennyDesc),
                  _slashHelpItem('/shrug', '', l10n.chatViewCmdShrugDesc),
                  _slashHelpItem(
                    '/alias',
                    'name command',
                    l10n.chatViewCmdAliasDesc,
                  ),
                  _slashHelpItem(
                    '/unalias',
                    'name',
                    l10n.chatViewCmdUnaliasDesc,
                  ),
                  _slashHelpItem('/help', '', l10n.chatViewCmdHelpDesc),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  // REQ-CHAT-015 (FluffyChat issue #245, "clickable commands"): tapping an
  // entry in the slash-command help sheet inserts it into the composer
  // instead of leaving the user to type the command out by hand from what
  // they just read — closes the sheet and refocuses the composer with the
  // command (plus a trailing space, ready for any arguments) already
  // typed and the cursor at the end. `/help`/`/lenny`/`/shrug` take no
  // arguments, so tapping them still just stages the bare command; the
  // user presses Send the same as if they'd typed it themselves.
  void _insertSlashCommand(String cmd) {
    Navigator.of(context).pop();
    _textController.text = '$cmd ';
    _textController.selection = TextSelection.collapsed(
      offset: _textController.text.length,
    );
    _focusNode.requestFocus();
  }

  Widget _slashHelpItem(String cmd, String args, String desc) {
    return Semantics(
      button: true,
      label: '$cmd — $desc',
      child: InkWell(
        onTap: () => _insertSlashCommand(cmd),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(
            children: [
              Text(
                cmd,
                style: const TextStyle(
                  fontWeight: FontWeight.w600,
                  fontFamily: 'monospace',
                ),
              ),
              if (args.isNotEmpty) ...[
                const SizedBox(width: 4),
                Text(
                  args,
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
                ),
              ],
              const Spacer(),
              Text(
                desc,
                style: TextStyle(
                  fontSize: 13,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// REQ-MEDIA-030/042: one file staged above the composer (via the general
/// file picker or a multi-image/video selection), still awaiting an
/// explicit Send. Deliberately holds real bytes read up front (so
/// [BCPendingFilesBar] can show a real size immediately, and so removing a
/// staged file needs no I/O) rather than deferring the read to send time.
class StagedAttachment {
  final Uint8List bytes;
  final String filename;
  final String mimeType;
  // 'm.image' | 'm.video' | 'm.file' — a file picked via the general file
  // picker is always 'm.file' (its pre-existing behavior — see _pickFile),
  // regardless of its actual content type, so it's never orientation-baked/
  // EXIF-stripped/compressed the way an image from the unified media picker
  // is. Only 'm.image'/'m.video' (from _pickMediaMulti) get that treatment.
  final String msgtype;
  // Original on-disk path, when there is one (null on web, or for a
  // re-sent SentFileHistory entry with no live XFile) — needed for video
  // poster-frame/metadata extraction and for recording a sent file into
  // SentFileHistory, both of which need a real path, not just bytes.
  final String? path;
  // REQ-PLAT-032: whether this image should be compressed before upload —
  // decided once per multi-image batch at pick time (no longer asked: originals are sent),
  // carried per-file since a batch can mix images and videos and only
  // images are ever compressed.
  final bool compress;
  const StagedAttachment({
    required this.bytes,
    required this.filename,
    required this.mimeType,
    required this.msgtype,
    this.path,
    this.compress = false,
  });
}

// ---------------------------------------------------------------------------
// Media sending
// ---------------------------------------------------------------------------
mixin ChatMediaSender on BCChatViewState {
  /// The pickers of "Send later", offered by the "+" menu too.
  Future<void> _showScheduleSendSheet();

  Future<void> _pickAndSendMedia() async {
    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // REQ-MEDIA-071: absent where the camera is unsupported.
          VideoNoteAttachTile(onRecord: _recordAndSendVideoNote),
          Flexible(child: BCMediaSheet(
            onCamera: _pickCamera,
            onMedia: _pickMediaMulti,
            onFile: _pickFile,
            onLocation: _sendLocation,
            onLiveLocation: _startLiveLocationShare,
            onGif: _pickGif,
            onScheduleSend: _textController.text.trim().isEmpty ||
                    _pendingImage != null ||
                    _pendingFiles.isNotEmpty
                ? null
                : _showScheduleSendSheet,
            showLocation: AppState().boolOf(SettingKeys.locationSharingEnabled),
            // REQ-MEDIA-052: don't offer Camera where it's guaranteed to fail —
            // see BCMediaSheet.showCamera's doc comment.
            showCamera: ImagePicker().supportsImageSource(ImageSource.camera),
          )),
        ],
      ),
    );
  }

  /// REQ-MEDIA-071: record a video note from the front camera and send it
  /// through the normal media path (encrypts in E2E rooms, queues offline).
  Future<void> _recordAndSendVideoNote() async {
    try {
      final note = await recordVideoNote();
      if (note == null || !mounted) return;
      await _ctrl.sendMedia(
        note.bytes,
        note.mimeType,
        note.filename,
        'm.video',
        thumbnailBytes: note.thumbnail?.bytes,
        thumbnailMimeType: note.thumbnail?.mimeType,
        thumbnailWidth: note.thumbnail?.width,
        thumbnailHeight: note.thumbnail?.height,
        width: note.side,
        height: note.side,
        durationMs: note.durationMs,
        videoNote: true,
      );
      await _archiveSent(note.bytes);
    } catch (e) {
      if (mounted) {
        showError(e, label: L10n.of(context).chatViewLabelUploadFailed);
      }
    }
  }

  /// REQ-FIND-008: one unified picker for photos and videos, instead of two
  /// separate single-file pickers. image_picker's `pickMultipleMedia()`
  /// opens a single native picker that lists both and returns every item the
  /// user selects, which also gives multi-select for free (REQ-CHAT-002,
  /// REQ-MEDIA-042, REQ-FIND-015).
  Future<void> _pickMediaMulti() =>
      _prepareMedia(() => ImagePicker().pickMultipleMedia());

  /// Picks and reads media under the "preparing files" state; a cancelled
  /// preparation stages nothing.
  Future<void> _prepareMedia(Future<List<XFile>> Function() pick) async {
    final stage = await _preparing.pickThenRead(pick, _readPickedMedia);
    stage?.call();
  }

  /// REQ-MEDIA-039: on Android, image_picker's own plugin persists a
  /// picked file's path to its on-disk cache whenever the Dart-side call
  /// that launched the pick is no longer around to receive the result --
  /// which is exactly what happens if Android kills BareChat's whole
  /// process while the user is still browsing the native picker Activity.
  /// That's a real, common outcome on a memory-constrained device, and it
  /// got *more* likely here specifically because of another effect this
  /// same ID's audit found: a device with no dedicated Android Photo
  /// Picker falls "Photos & Videos" back to the plain DocumentsUI "Files"
  /// browser (image_picker's own generic `ACTION_GET_CONTENT` fallback,
  /// `type("*/*")`, doesn't match the narrower `image/*`/`video/*`
  /// intent-filter the system Photo Picker's own GET_CONTENT interception
  /// registers under -- confirmed on-device via `adb logcat`'s
  /// `ActivityTaskManager: START ... cmp=com.android.documentsui/.picker.
  /// TrampolineActivity`), which is heavier and slower to browse than a
  /// lightweight photo grid, giving Android more time and more reason to
  /// reclaim BareChat's process in the background.
  ///
  /// Without calling `retrieveLostData()` on the next launch, that cached
  /// result is simply never read back: the picker closes, the app
  /// cold-starts back into this same room (REQ-PUSH-012's `activeRoomId`
  /// restore), and the picked file is silently gone -- no exception, and
  /// nothing in `adb logcat`, because nothing actually failed on
  /// image_picker's side. This is called once per [BCChatViewController]
  /// creation (from `initState`, alongside the other one-time recovery
  /// this constructor already does) rather than from [_pickMediaMulti]
  /// itself, since the whole point is recovering from a pick whose
  /// *original* call site (and its whole Isolate) no longer exists.
  Future<void> _recoverLostMediaPick() async {
    // Only Android kills the app under its picker; elsewhere the call just
    // throws, once per opened chat.
    if (defaultTargetPlatform != TargetPlatform.android) return;
    try {
      final response = await ImagePicker().retrieveLostData();
      if (response.isEmpty || response.exception != null || !mounted) return;
      final files = response.files ?? const <XFile>[];
      final recovered = files.isNotEmpty
          ? files
          : (response.file != null ? [response.file!] : const <XFile>[]);
      if (recovered.isEmpty) return;
      await _prepareMedia(() async => recovered);
    } catch (e) {
      // Best-effort recovery, same posture as _loadMemberAvatars above: a
      // failure here just means a lost pick (if there even was one this
      // launch) stays lost, same as before this fix existed — not worth an
      // interruptive error, but worth a trace for whoever debugs this next.
      debugPrint('ChatView: recovering a lost image_picker result failed: $e');
    }
  }

  /// Shared staging logic for a batch of picked/recovered media files —
  /// used by both a normal [_pickMediaMulti] pick and a
  /// [_recoverLostMediaPick] recovery, so there is exactly one
  /// implementation of "what happens to files once image_picker hands
  /// them back," matching this mixin's existing "exactly one pipeline"
  /// precedent for the send side ([_sendStaged]'s own doc comment).
  /// Reads the files and returns what puts them above the composer.
  Future<VoidCallback?> _readPickedMedia(List<XFile> files) async {
    if (files.isEmpty) return null;
    // REQ-MEDIA-047: a single picked image (not a video, and not a batch)
    // gets staged for review — including an "Edit" (crop/rotate/filter)
    // option — the same way a pasted clipboard image already is, instead of
    // uploading immediately with no chance to back out or edit first. A
    // batch (2+ files, or a single video) is staged too, just via
    // [_pendingFiles]/BCPendingFilesBar (REQ-MEDIA-042) instead — a video
    // has nothing to crop/rotate, and a real multi-item Edit UI for a mixed
    // image+video batch is out of scope here (same as before), but "review
    // and remove before Send" now applies to it either way.
    if (files.length == 1 &&
        msgTypeForMime(_mimeFor(files.first)) == 'm.image') {
      final xFile = files.first;
      final bytes = await xFile.readAsBytes();
      final mimeType = _mimeFor(xFile);
      return () {
        if (!mounted) return;
        setState(
          () => _pendingImage = ClipboardImage(bytes, mimeType, xFile.name),
        );
      };
    }
    // No downscale (D7): the REQ-PLAT-032 compression prompt is no longer
    // offered; originals are always sent.
    const compress = false;
    final staged = <StagedAttachment>[];
    for (final xFile in files) {
      final bytes = await xFile.readAsBytes();
      final mimeType = _mimeFor(xFile);
      final msgtype = msgTypeForMime(mimeType);
      staged.add(
        StagedAttachment(
          bytes: bytes,
          filename: xFile.name,
          mimeType: mimeType,
          msgtype: msgtype,
          path: xFile.path,
          compress: compress && msgtype == 'm.image',
        ),
      );
    }
    return () {
      if (!mounted) return;
      setState(() => _pendingFiles = [..._pendingFiles, ...staged]);
    };
  }

  /// REQ-MEDIA-047 (issues #2104/#2218): opens the crop/rotate/filter editor
  /// on the currently-staged pending image and, if the user taps Done,
  /// replaces it with the edited result — still staged, not yet sent, so
  /// there's still a chance to cancel or edit again before Send.
  Future<void> _editPendingImage() async {
    final pending = _pendingImage;
    if (pending == null) return;
    final edited = await Navigator.of(context).push<EditedImage>(
      MaterialPageRoute(
        builder: (_) => BCImageFilterEditor(
          bytes: pending.bytes,
          filename: pending.filename,
        ),
      ),
    );
    if (edited == null || !mounted) return;
    setState(
      () => _pendingImage = ClipboardImage(
        edited.bytes,
        edited.mimeType,
        edited.filename,
      ),
    );
  }

  /// Removes the staged file at [index] (REQ-MEDIA-030/042) — the
  /// BCPendingFilesBar "x" action, discarding that one attachment with no
  /// upload ever having happened.
  void _removePendingFile(int index) {
    if (!mounted) return;
    setState(() {
      _pendingFiles = [..._pendingFiles]..removeAt(index);
    });
  }

  String _mimeFor(XFile f) => mimeTypeFromExtension(f.name) ?? 'image/jpeg';

  /// Uploads and sends one staged attachment — the single per-file pipeline
  /// every media-sending path in this mixin funnels through
  /// ([_pickMediaMulti]/[_pickFile]'s staging, via the [_pendingFiles] send
  /// loop in [_sendMessage] — REQ-MEDIA-030/042), so there is exactly one
  /// implementation of "what actually happens to a file's bytes before
  /// they're sent," not several that could drift apart.
  Future<void> _sendStaged(StagedAttachment att) async {
    final mimeType = att.mimeType;
    final filename = att.filename;
    var bytes = att.bytes;
    // A file staged via the general file picker is always 'm.file' (its
    // pre-existing behavior) regardless of its actual content type. No
    // transcode happens for any attachment; with "Remove metadata" on, the
    // bytes of a PNG, JPEG or MP4/MOV are rewritten to drop metadata, also
    // when it was staged as a plain file (REQ-MEDIA-061). Other file
    // types are never touched (REQ-MEDIA-065).
    // Owner requirement (docs/adr-local-history.md D7): the original
    // bytes go out unless the "Remove metadata" toggle is on.
    bytes = await prepareOutgoingBytes(
      bytes,
      mimeType,
      removeMetadata: _removeMetadata,
    );
    // FC #518: the unified picker (REQ-FIND-008) routes videos through this
    // same per-file path, so a poster-frame thumbnail and dimensions/duration
    // are extracted here too — otherwise videos sent this way would show a
    // bare "Play video" button, same regression this was originally written
    // to fix. Best-effort: the path is empty on web and these native probes
    // fail soft to null there and on any platform without a working codec,
    // in which case the video still sends normally.
    VideoThumbnailResult? thumbnail;
    VideoMetadata? metadata;
    final path = att.path;
    if (att.msgtype == 'm.video' &&
        !kIsWeb &&
        path != null &&
        path.isNotEmpty) {
      thumbnail = await extractVideoThumbnail(path);
      metadata = await probeVideoMetadata(path);
    }
    try {
      await _ctrl.sendMedia(
        bytes,
        mimeType,
        filename,
        att.msgtype,
        thumbnailBytes: thumbnail?.bytes,
        thumbnailMimeType: thumbnail?.mimeType,
        thumbnailWidth: thumbnail?.width,
        thumbnailHeight: thumbnail?.height,
        width: metadata?.width,
        height: metadata?.height,
        durationMs: metadata?.durationMs,
      );
      await _archiveSent(bytes);
      // Mirrors _pickFile's pre-existing behavior: only a generic file
      // attachment (never an image/video from the unified picker) is
      // recorded into the "recently sent files" search index.
      if (att.msgtype == 'm.file' &&
          !kIsWeb &&
          path != null &&
          path.isNotEmpty) {
        await SentFileHistory.record(path, filename, mimeType);
      }
    } catch (e) {
      if (mounted)
        showError(e, label: L10n.of(context).chatViewLabelUploadFailed);
    }
  }

  /// Keeps a copy of what was sent in the permanent encrypted media archive
  /// (docs/adr-local-history.md D6). Best effort; never blocks or fails a send.
  Future<void> _archiveSent(List<int> bytes) async {
    try {
      await _backend.archiveSentMedia(bytes);
    } catch (_) {}
  }

  /// Clipboard-image paste (REQ-MEDIA-014/015/033): reads an image off the
  /// system clipboard and stages it as a draft attachment above the composer
  /// (rendered by BCPendingAttachmentBar) instead of sending immediately —
  /// unlike the picker flows above, "paste" and "send" are meant to be two
  /// separate steps so the user can add a caption or back out. A no-op when
  /// the clipboard has no image (e.g. it holds plain text): that keeps this
  /// safe to call from a Ctrl+V handler that also has to let normal text
  /// paste through.
  Future<void> _pasteImageFromClipboard() async {
    // ClipboardMedia.readImage() never throws — any platform/read failure
    // just comes back as null, same as "clipboard has no image".
    final image = await ClipboardMedia.readImage();
    if (image == null || !mounted) return;
    setState(() => _pendingImage = image);
  }

  void _cancelPendingImage() {
    if (mounted) setState(() => _pendingImage = null);
  }

  /// REQ-MEDIA-025 (issues #2174/#2724): stage the just-captured photo the
  /// same way a single gallery-picked image already is (see
  /// [_pickMediaMulti]) or a pasted clipboard image is (REQ-MEDIA-033),
  /// instead of uploading it immediately — this is what actually makes "the
  /// photo appears in the message composition field ready to send" (the
  /// requirement's own verify wording) true: BCPendingAttachmentBar shows
  /// the photo above the composer with an explicit Edit (opens
  /// [BCImageFilterEditor] via [_editPendingImage]), Cancel
  /// ([_cancelPendingImage] — discards the photo entirely, taken with no
  /// send), and Send action, rather than forcing an immediate upload with
  /// no way to back out.
  Future<void> _pickCamera() async {
    final picker = ImagePicker();
    // REQ-MEDIA-052: the attach sheet already hides this option when
    // `supportsImageSource(ImageSource.camera)` is false (see
    // `_pickAndSendMedia`'s `showCamera`), but this call site is also
    // reachable directly in tests and is kept guarded here too — belt and
    // braces for any other reason the real plugin call might fail (a
    // missing/crashed platform channel, permission denial, etc.), matching
    // this ID's audit gap: hide the capability where it's known to fail,
    // AND handle a failure if it happens anyway.
    ClipboardImage? shot;
    try {
      shot = await _preparing.pickThenRead(
        () => picker.pickImage(source: ImageSource.camera),
        (xFile) async => ClipboardImage(
          await xFile.readAsBytes(),
          _mimeFor(xFile),
          xFile.name,
        ),
      );
    } catch (e) {
      if (mounted) showError(e, label: L10n.of(context).cameraCaptureFailed);
      return;
    }
    if (shot != null && mounted) setState(() => _pendingImage = shot);
  }

  Future<void> _sendLocation() async {
    final latCtrl = TextEditingController();
    final lngCtrl = TextEditingController();
    final result = await showDialog<({double lat, double lng})>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(L10n.of(ctx).shareLocation),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: latCtrl,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              decoration: InputDecoration(
                labelText: L10n.of(ctx).chatViewLatitudeLabel,
                border: const OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: lngCtrl,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              decoration: InputDecoration(
                labelText: L10n.of(ctx).chatViewLongitudeLabel,
                border: const OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            // REQ-MISC-006 (FC #64/#581/#1592/#2489): this is a one-shot,
            // manually-entered coordinate, not a continuously-updating "live
            // location" beacon — and there was previously no explanation
            // anywhere in the app of what happens to it once shared. Said
            // plainly, in the exact moment it matters, rather than in a
            // separate settings/privacy page the user would have to go find:
            // it becomes a normal room message (visible to everyone in the
            // room, stored on the homeserver like any other message), and
            // opening it later hands the coordinates to OpenStreetMap (a
            // third-party service) — REQ-CHAT-046/REQ-MISC-006: as of the
            // in-app map view (message_bubble.dart's `_LocationContent`/
            // lib/barechat/ui/widgets/location_map_view.dart), that now
            // happens via this app's own bundled map viewer rather than
            // always an external browser tab (an "Open in Maps" action still
            // launches one explicitly) — the dialog's own wording below was
            // already destination-agnostic ("Opening a shared location later
            // sends the coordinates to OpenStreetMap"), so it needed no
            // change, just this comment.
            Text(
              L10n.of(ctx).chatViewShareLocationDisclosure,
              style: TextStyle(
                fontSize: 12,
                color: Theme.of(ctx).colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(L10n.of(ctx).cancel),
          ),
          FilledButton(
            onPressed: () {
              final lat = double.tryParse(latCtrl.text.trim());
              final lng = double.tryParse(lngCtrl.text.trim());
              if (lat != null && lng != null) {
                Navigator.pop(ctx, (lat: lat, lng: lng));
              }
            },
            child: Text(L10n.of(ctx).share),
          ),
        ],
      ),
    );
    if (result == null || !mounted) return;
    final lat = result.lat;
    final lng = result.lng;
    final json = jsonEncode({
      'body': 'Location',
      'msgtype': 'm.location',
      'geo_uri': 'geo:$lat,$lng',
      ..._ctrl.replyContent(),
    });
    final eventId = await _backend.sendMessage(widget.roomId, json);
    if (eventId != null) {
      _ctrl.addLocalEvent(
        BCEvent(
          eventId,
          senderId: _backend.userId,
          body: '📍 Location',
          messageType: 'm.location',
          originServerTs: DateTime.now().millisecondsSinceEpoch,
        ),
      );
    }
  }

  /// REQ-CHAT-046/REQ-MISC-006 (MSC3489 live location beacon): "Live
  /// Location" entry in the media sheet — a duration picker, then a real
  /// device-GPS-backed continuously-updating share, unlike [_sendLocation]'s
  /// one-shot manually-typed pin. See location_beacon_usecase.dart's doc
  /// comment for what's genuinely implemented here vs. explicitly deferred
  /// (background sampling).
  Future<void> _startLiveLocationShare() async {
    final duration = await showDialog<Duration>(
      context: context,
      builder: (ctx) {
        final l10n = L10n.of(ctx);
        return SimpleDialog(
          title: Text(l10n.chatViewShareLiveLocationTitle),
          children: [
            // REQ-MISC-006: same "say it at the exact moment it matters"
            // disclosure _sendLocation's one-shot dialog already gives —
            // live sharing sends REPEATED coordinate updates (not just one),
            // so it gets its own explicit note rather than relying on the
            // one-shot dialog's wording to cover a materially different
            // amount of data leaving the device.
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              child: Text(
                l10n.chatViewLiveLocationDisclosure,
                style: TextStyle(
                  fontSize: 12,
                  color: Theme.of(ctx).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
            for (final option in [
              (
                label: l10n.chatViewDuration15Min,
                duration: const Duration(minutes: 15),
              ),
              (
                label: l10n.chatViewDuration1Hour,
                duration: const Duration(hours: 1),
              ),
              (
                label: l10n.chatViewDuration8Hours,
                duration: const Duration(hours: 8),
              ),
              // MSC3489 requires a numeric timeout even for an "indefinite"
              // share — 7 days is long enough that in practice it only ever
              // ends via the manual "Stop sharing" banner, never expiry.
              (
                label: l10n.chatViewDurationUntilStop,
                duration: const Duration(days: 7),
              ),
            ])
              SimpleDialogOption(
                onPressed: () => Navigator.pop(ctx, option.duration),
                child: Text(option.label),
              ),
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx),
              child: Text(l10n.cancel),
            ),
          ],
        );
      },
    );
    if (duration == null || !mounted) return;
    try {
      // LocationPermissionDeniedException (permission/service refused) and
      // any backend/FFI failure both surface the same way here — showError
      // already renders the real message either type carries.
      await AppState().locationBeacon.start(widget.roomId, duration: duration);
    } catch (e) {
      if (mounted) {
        final l10n = L10n.of(context);
        showError(
          e is LocationPermissionDeniedException
              ? switch (e.reason) {
                  LocationDenial.servicesOff => l10n.locationServicesOff,
                  LocationDenial.permissionDeniedForever =>
                    l10n.locationPermissionDeniedForever,
                  LocationDenial.permissionRequired =>
                    l10n.locationPermissionRequired,
                }
              : e,
          label: l10n.chatViewLabelLiveLocation,
        );
      }
      return;
    }
    if (!mounted) return;
    final beaconInfoEventId = AppState().locationBeacon
        .activeFor(widget.roomId)
        ?.beaconInfoEventId;
    if (beaconInfoEventId != null) {
      _ctrl.addLocalEvent(
        BCEvent(
          beaconInfoEventId,
          senderId: _backend.userId,
          body: '📍 Live location',
          eventType: 'org.matrix.msc3672.beacon_info',
          originServerTs: DateTime.now().millisecondsSinceEpoch,
          content: {
            'live': true,
            'org.matrix.msc3488.ts': DateTime.now().millisecondsSinceEpoch,
            'timeout': duration.inMilliseconds,
          },
        ),
      );
    }
  }

  /// Manual "Stop sharing" (the banner built in [build] via
  /// `AppState().locationBeacon`) — the other half of REQ-CHAT-046/
  /// REQ-MISC-006's stop/expiry mechanism (the automatic half is
  /// [LocationBeaconUseCase.start]'s own expiry timer).
  Future<void> _stopLiveLocationShare() async {
    try {
      await AppState().locationBeacon.stop(widget.roomId);
    } catch (e) {
      if (mounted)
        showError(e, label: L10n.of(context).chatViewLabelStopSharing);
    }
  }

  /// REQ-FIND-007: keyword GIF search (Tenor) instead of a bare native
  /// file picker restricted to `.gif` — see BCGifSearchSheet's doc comment
  /// for how it degrades gracefully with no API key configured. That
  /// native-picker behavior is kept as an explicit fallback inside the
  /// sheet ("Pick a .gif file instead") so this still works with no
  /// network/API key at all.
  Future<void> _pickGif() async {
    final selection = await showModalBottomSheet<Object?>(
      context: context,
      isScrollControlled: true,
      builder: (_) => const BCGifSearchSheet(),
    );
    if (!mounted || selection == null) return;
    if (identical(selection, kBrowseGifFileRequested)) {
      // REQ-MEDIA-030: file_picker's non-web backends default `withData`
      // to false (confirmed at file_picker-10.3.10/lib/src/file_picker.dart:
      // 104), so PlatformFile.bytes below silently comes back null on
      // Android/iOS/desktop without this — the exact bug already fixed for
      // the general file picker (_pickFile) but missed here.
      // REQ-MEDIA-051: same failure-vs-cancel handling as the general file
      // picker (_pickFile) — see pickFilesOrShowError's doc comment.
      final result = await pickFilesOrShowError(
        context,
        type: FileType.custom,
        allowedExtensions: ['gif'],
        withData: true,
        preparation: _preparing,
      );
      if (result == null || result.files.isEmpty) return;
      final file = result.files.first;
      if (file.bytes == null) return;
      if (mounted) setState(() => _uploading = true);
      try {
        await _ctrl.sendMedia(file.bytes!, 'image/gif', file.name, 'm.image');
      } catch (e) {
        // REQ-CHAT-049: surfaces sendMedia's new AttachmentTooLargeException
        // (and any other upload failure) with a specific message instead of
        // an unhandled exception, matching the sibling TenorGif branch below.
        if (mounted)
          showError(e, label: L10n.of(context).chatViewLabelGifSendFailed);
      } finally {
        if (mounted) setState(() => _uploading = false);
      }
      return;
    }
    if (selection is TenorGif) {
      if (mounted) setState(() => _uploading = true);
      final service = TenorGifService();
      try {
        final bytes = await service.download(selection);
        final name = selection.id.isNotEmpty
            ? '${selection.id}.gif'
            : 'gif.gif';
        await _ctrl.sendMedia(bytes, 'image/gif', name, 'm.image');
      } catch (e) {
        if (mounted)
          showError(e, label: L10n.of(context).chatViewLabelGifSendFailed);
      } finally {
        service.dispose();
        if (mounted) setState(() => _uploading = false);
      }
    }
  }

  /// REQ-CHAT-002/REQ-MEDIA-030/042: select one or more files to attach.
  /// `withData: true` is required here — without it file_picker only loads
  /// bytes on web (its non-web backends default `withData` to false), which
  /// is what made the pre-existing single-file version of this a silent
  /// no-op on Android/iOS/desktop.
  ///
  /// REQ-FIND-004: before falling through to the native OS picker (whose
  /// own search/filter UI, if any, is outside this app's control), offers
  /// an in-app, BareChat-controlled search over files previously attached
  /// (see BCRecentFilesPicker / SentFileHistory) so a file used before can
  /// be found by typing its name instead of re-browsing for it.
  ///
  /// REQ-MEDIA-030: every selected file is staged into [_pendingFiles]
  /// (shown above the composer via BCPendingFilesBar) instead of being
  /// uploaded immediately — its name and size are now genuinely visible
  /// with a chance to remove it before an explicit Send, rather than firing
  /// the upload the instant it's picked.
  Future<void> _pickFile() async {
    final selection = await showModalBottomSheet<Object?>(
      context: context,
      isScrollControlled: true,
      builder: (_) => const BCRecentFilesPicker(),
    );
    if (!mounted || selection == null) return;
    List<PlatformFile> files;
    if (identical(selection, kBrowseFilesRequested)) {
      // REQ-MEDIA-051: pickFilesOrShowError (ui/utils.dart) reports a genuine
      // picker/portal failure (the call throwing) with a visible SnackBar,
      // while a plain cancel (null/empty result — including every portal
      // failure this file_picker version collapses onto that same null, see REQ-MEDIA-051) stays exactly as silent as
      // before.
      final result = await pickFilesOrShowError(
        context,
        allowMultiple: true,
        withData: true,
        preparation: _preparing,
      );
      if (result == null || result.files.isEmpty) return;
      files = result.files;
    } else if (selection is SentFileEntry) {
      try {
        final bytes = await File(selection.path).readAsBytes();
        files = [
          PlatformFile(
            name: selection.filename,
            size: bytes.length,
            bytes: bytes,
            path: selection.path,
          ),
        ];
      } catch (e) {
        if (mounted)
          showError(
            e,
            label: L10n.of(context).chatViewLabelFileNoLongerAvailable,
          );
        return;
      }
    } else {
      return;
    }
    final staged = <StagedAttachment>[
      for (final file in files)
        if (file.bytes != null)
          StagedAttachment(
            bytes: file.bytes!,
            filename: file.name,
            mimeType:
                mimeTypeFromExtension(file.name) ?? 'application/octet-stream',
            msgtype: 'm.file',
            path: file.path,
          ),
    ];
    if (mounted) setState(() => _pendingFiles = [..._pendingFiles, ...staged]);
  }
}

class BCChatViewController extends BCChatViewState
    with ChatSlashCommands, ChatMediaSender {
  bool get _muted => AppState().isMuted(widget.roomId);

  /// REQ-MISC-003 (FC #718 "Swipe from left side of screen to exit chat"):
  /// global x of where the current horizontal drag started, captured so
  /// [_onHorizontalDragEnd] can tell an edge-swipe (exit to the room list)
  /// apart from the pre-existing anywhere-on-screen swipe that switches
  /// between rooms below.
  double? _edgeSwipeStartDx;
  double _edgeSwipeDx = 0;

  /// Width of the left-edge strip (logical pixels) a drag must start within
  /// to count as "swipe from the edge" rather than an ordinary room-switch
  /// swipe — comparable to the edge-swipe-back zone on iOS.
  static const double _edgeSwipeZone = 32;

  /// Compact "who is typing" label: 0 → '', 1 → name,
  /// 2 → 'A and B', >2 → 'A, B and N others'.
  String _typingLabel(List<String> ids) =>
      typingLabelFor(L10n.of(context), ids, AppState().nicknames, _memberNames);

  void _onPreparing() {
    if (mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    // REQ-PUSH-012: mark this room as the one on screen, so SyncUseCase only
    // suppresses *its* notification while foregrounded — see
    // AppState.activeRoomId's own doc comment. Cleared in dispose().
    AppState().activeRoomId = widget.roomId;
    WidgetsBinding.instance.addObserver(this);
    _ctrl = ChatController(widget.roomId, _backend);
    _ctrl.addListener(_onCtrl);
    _draftAccount = _backend.userId;
    _textController.text = AccountDrafts.of(_draftAccount, widget.roomId);
    unawaited(_offerUnsentReply());
    ThreadSeen.ensureLoaded().then((_) {
      if (mounted) setState(() {});
    });
    _ctrl.loadRoomInfo().then((_) => _precacheCustomEmoji());
    _ctrl.loadMessages();
    if (widget.initialReplyTo != null) {
      // FC #276: see BCChatView.initialReplyTo doc comment.
      _ctrl.startReply(widget.initialReplyTo!);
    }
    AppState().syncFromServer(widget.roomId);
    // REQ-MEDIA-039: recover an image_picker pick that was in flight when
    // Android killed this app's process — see _recoverLostMediaPick's own
    // doc comment. Fire-and-forget: there is nothing to await it against — a
    // normal fresh launch just gets back an empty response.
    _preparing.addListener(_onPreparing);
    unawaited(_recoverLostMediaPick());
    _scrollController.addListener(_onScroll);
    _textController.addListener(_onTextChanged);
    _textController.addListener(_noteComposerTextForSendBarrier);
    HardwareKeyboard.instance.addHandler(_countTypedKey);
    _backend.cancelRoomNotification(widget.roomId);
    _seedSyncStateFromBackend();
    _syncStatusSub = _backend.onSync.listen((_) => _markSyncOnline());
    _syncErrorSub = _backend.onSyncError.listen((err) {
      // Ignore sync errors until the first successful sync has landed: a
      // failure during the initial sync window is not a real loss of
      // connection and must not flash the offline banner.
      if (!_initialSyncDone || _resyncPending) return;
      _offlineTimer?.cancel();
      if (mounted) {
        setState(() {
          _syncOnline = false;
          _lastSyncError = err;
        });
      }
    });
    _loadMemberAvatars();
    // REQ-CHAT-060: "Change presence on another device and verify the
    // status updates in the timeline" — this app has no live presence
    // subscription (the backend reads whatever the last sync happened to
    // store), so a periodic poll while the room is open is the mechanism
    // that makes an update actually appear without reopening the room.
    _presenceTimer = Timer.periodic(const Duration(seconds: 20), (_) {
      if (mounted) _loadMemberAvatars();
    });
    // Desktop: opening a room puts the keyboard in the message field (it used
    // to take 17 Tab presses). Never on a touch platform, where focusing the
    // field would raise the on-screen keyboard unasked. Read from
    // defaultTargetPlatform so a test can choose the platform.
    if (!kIsWeb &&
        (defaultTargetPlatform == TargetPlatform.linux ||
            defaultTargetPlatform == TargetPlatform.windows ||
            defaultTargetPlatform == TargetPlatform.macOS)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _focusNode.requestFocus();
      });
    }
  }

  /// REQ-EMOJI-006: once this room's custom-emoji pack is known (chained
  /// off `loadRoomInfo()` above, which itself chains `loadCustomEmoji()` —
  /// see ChatController), warm Flutter's image cache for every emoji in it,
  /// so a message that uses one is very likely already cached by the time
  /// it's actually visible (scrolled into view, or arriving via sync) and
  /// paints without the ordinary network-fetch spinner. Deliberately scoped
  /// to just this room's own (typically small) custom-emoji set, not a
  /// general "precache every media message in the room" — that broader,
  /// unscoped precache remains the same open question the REQ-EMOJI-006
  /// audit entry already discloses for arbitrary attachments/stickers sent
  /// outside a pack.
  void _precacheCustomEmoji() {
    if (!mounted) return;
    for (final url in _ctrl.customEmoji.values) {
      final resolved = _backend.resolveMxc(url);
      if (resolved.isEmpty) continue;
      // A failed/unreachable fetch here just means the image loads
      // normally (with its usual spinner) once actually rendered — not
      // worth surfacing as an error this far ahead of any visible bubble.
      precacheImage(NetworkImage(resolved), context).catchError((_) {});
    }
  }

  /// A reply typed into a notification and not sent comes back into the
  /// field, unless something has been typed there since.
  Future<void> _offerUnsentReply() async {
    final before = _textController.text;
    if (!await takeUnsentReplies(_draftAccount) || !mounted) return;
    if (_textController.text != before) {
      // Not shown: offered again when the chat is next opened.
      releaseTakenReplies(_draftAccount, widget.roomId);
      return;
    }
    _textController.text = AccountDrafts.of(_draftAccount, widget.roomId);
  }

  @override
  void didUpdateWidget(BCChatView oldWidget) {
    super.didUpdateWidget(oldWidget);
    // FC: reset unread/scroll state when navigating into a different room.
    if (oldWidget.roomId != widget.roomId) {
      // REQ-PUSH-012: this State object is reused for the new room (no
      // dispose/initState round trip) — re-point the "room on screen"
      // marker so SyncUseCase suppresses the newly-opened room, not the one
      // just left.
      AppState().activeRoomId = widget.roomId;
      _ctrl.removeListener(_onCtrl);
      _ctrl.dispose();
      AccountDrafts.put(_draftAccount, oldWidget.roomId, _unsentText);
      _draftAccount = _backend.userId;
      _textController.text = AccountDrafts.of(_draftAccount, widget.roomId);
      _ctrl = ChatController(widget.roomId, _backend);
      _ctrl.addListener(_onCtrl);
      _ctrl.loadRoomInfo().then((_) => _precacheCustomEmoji());
      _ctrl.loadMessages();
      setState(() {
        _newBelow = false;
        _lastNewestId = null;
      });
      _unreadCycleIndex = 0;
      _autoJumpedUnread = false;
      _autoJumpedToNotifEvent = false;
      _autoPagesWithoutVisible = 0;
      _autoPageVisibleBaseline = 0;
      _loadMemberAvatars();
    }
  }

  /// Names and avatars come first from the local store (no request, so they
  /// show at once), then the full list is read in the background and replaces
  /// them when it arrives. A read still running when the next tick fires is
  /// not started twice.
  Future<void> _loadMemberAvatars() async {
    if (_memberLoadRunning) return;
    _memberLoadRunning = true;
    final roomId = widget.roomId;
    try {
      if (_memberNames.isEmpty && _memberAvatars.isEmpty) {
        try {
          final local = await _backend.getMembersLocal(roomId);
          if (mounted && roomId == widget.roomId) _applyMembers(local);
        } catch (e) {
          debugPrint('ChatView: local members of $roomId unavailable: $e');
        }
      }
      final members = await _backend.getMembers(roomId);
      if (!mounted || roomId != widget.roomId) return;
      _applyMembers(members, replaceNames: true);
      await _loadMemberPresence(members);
    } catch (e) {
      // Best-effort avatar warm-up for the app-bar/member UI — a failure
      // just means avatars stay on their initials fallback, not worth an
      // interruptive error for something this ambient, but worth a trace
      // for whoever is debugging a room whose avatars never show up.
      debugPrint(
        'ChatView: loading member avatars for room ${widget.roomId} failed: $e',
      );
    } finally {
      _memberLoadRunning = false;
    }
  }

  bool _memberLoadRunning = false;

  /// purpose: Put [members]' display names and avatars into the maps the header
  ///   and bubbles read. With [replaceNames] the name map is rebuilt from
  ///   [members] (the full list is authoritative); otherwise entries are added.
  void _applyMembers(List<BCUser> members, {bool replaceNames = false}) {
    final names = <String, String>{
      for (final m in members)
        if ((m.disambiguatedName ?? '').isNotEmpty)
          m.userId: m.disambiguatedName!,
    };
    setState(() {
      if (replaceNames) _memberNames.clear();
      _memberNames.addAll(names);
      for (final m in members) {
        if (m.avatarUrl != null && m.avatarUrl!.isNotEmpty) {
          _memberAvatars[m.userId] = m.avatarUrl!;
        }
      }
    });
  }

  /// REQ-CHAT-060: fetch each member's last-known presence (local store —
  /// see `barechat_get_presence`, no network round trip per call) and cache
  /// it for the timeline's sender presence dot. Capped so a huge room can't
  /// fire dozens of FFI calls on every refresh.
  Future<void> _loadMemberPresence(List<BCUser> members) async {
    final capped = members.take(30).toList();
    for (final m in capped) {
      try {
        final presence = await _backend.getPresence(m.userId);
        if (!mounted) return;
        final state = presence?['presence']?.toString() ?? '';
        if (state.isNotEmpty && _memberPresence[m.userId] != state) {
          setState(() => _memberPresence[m.userId] = state);
        }
      } catch (e) {
        // Best-effort per-member presence dot; a failure just leaves that
        // one member's dot unset (same as "no presence"), but leave a trace
        // for debugging a member whose dot never appears.
        debugPrint(
          'ChatView: presence lookup for ${m.userId} in room ${widget.roomId} failed: $e',
        );
      }
    }
  }

  void _onCtrl() {
    if (!mounted) return;
    // The rendered list: a reaction or hidden state event is not a message
    // the user can see arrive, so it must not raise the "new below" pill.
    final visible = _ctrl.filteredEvents;
    final newestId = visible.isNotEmpty ? visible.first.id : null;
    final newMessageArrived = newestId != null && newestId != _lastNewestId;
    if (newMessageArrived) _lastNewestId = newestId;
    // An own send that has just appeared as a pending bubble (text, file,
    // media, voice; sending or queued): the user wants to see it, so it
    // pulls the list to the bottom wherever the user had scrolled to, as the
    // text send already did on its own. Without it a file sent from a list
    // scrolled a little up stayed below the viewport.
    final newest = visible.isNotEmpty ? visible.first : null;
    final ownPendingArrived =
        newMessageArrived &&
        newest != null &&
        newest.senderId == _backend.userId &&
        (newest.status == BCEventStatus.sending ||
            newest.status == BCEventStatus.queued);
    setState(() {
      if (newMessageArrived &&
          !ownPendingArrived &&
          _scrollController.hasClients &&
          _scrollController.position.pixels >= 100) {
        _newBelow = true;
      }
    });
    // FC #2113: keep pinned to the newest message when already at the bottom.
    if (_scrollController.hasClients &&
        (ownPendingArrived || _scrollController.position.pixels < 60)) {
      _scrollController.animateTo(
        0,
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOut,
      );
    }
    // REQ-CHAT-039: retries a jump armed by jumpToEvent() (e.g. tapping a
    // matrix.to permalink to an event in the room already on screen, which
    // never goes through the widget.initialEventId path below at all) once
    // loadMore()'s own notifyListeners() lands more history. A no-op
    // whenever nothing is pending.
    _tryConsumePendingJump();
    // #41/#117/#210/#636 (REQ-PUSH-001/REQ-MISC-005): a notification's or
    // permalink's target event takes priority over the plain "jump to
    // first unread" behavior below — they both animate-scroll on open, and
    // a specific-event tap is a more specific intent than the generic
    // unread-marker jump.
    _jumpOnOpen();
    _maybeAutoPageOlderHistory();
  }

  /// A post-frame retry of [_jumpOnOpen] is already queued.
  bool _openJumpRetryQueued = false;

  /// The jump a room owes on opening: to the named event, else to the first
  /// unread message.
  void _jumpOnOpen() {
    if (!_scrollController.hasClients) {
      // The controller's notify that delivers the first batch lands before
      // the frame that builds the list, and a quiet room sends no later
      // notify; ask again once that frame has attached the scroll position.
      if (!_openJumpRetryQueued && mounted && _ctrl.events.isNotEmpty) {
        _openJumpRetryQueued = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _openJumpRetryQueued = false;
          if (mounted) _jumpOnOpen();
        });
      }
      return;
    }
    if (widget.initialEventId != null) {
      _maybeJumpToNotificationEvent();
    } else {
      _maybeJumpToUnreadOnOpen();
    }
  }

  /// Pages older history in when the loaded timeline is too short to scroll —
  /// the shape a capped room arrives in.
  ///
  /// Older history is normally paged by scrolling towards it ([_onScroll]
  /// calls `loadMore()` once the viewport nears its far end). That works only
  /// while there is something to scroll: a homeserver that caps its initial
  /// sync hands over a tail, and when that tail is shorter than the window
  /// the list cannot scroll at all, so the scroll listener never fires and the
  /// messages the server withheld are never asked for. On a device that is a
  /// room showing four of eight messages, three swipes up, and no older
  /// message ever built — with no error anywhere to notice it by.
  ///
  /// The signal here is `maxScrollExtent <= 0`: the content fits, so scrolling
  /// cannot reach anything. It goes away by itself once the timeline outgrows
  /// the window, and [hasMore] stops the paging when the server says there is
  /// nothing older, so this cannot walk a whole room's history on its own.
  ///
  /// The loop is bounded by what the user SEES, not by the raw model: pages
  /// made only of events the timeline does not draw (reactions, edits, thread
  /// replies, hidden state, ignored senders) leave the rendered list short, so
  /// `maxScrollExtent` stays 0 and the scroll signal alone would page the whole
  /// room's history. At most a few (the core's bound) automatic pages
  /// are spent in a row without a new visible event; a visible event (or a
  /// room change) resets the budget.
  bool _autoPaging = false;

  /// The counters handed to the core's paging decision (the bound itself,
  /// consecutive automatic pages without a new visible event, lives in the
  /// core). Scroll-driven paging ([_onScroll]) is not limited by it.
  int _autoPagesWithoutVisible = 0;
  int _autoPageVisibleBaseline = 0;

  void _maybeAutoPageOlderHistory() {
    if (_autoPaging) return;
    // Raw emptiness is right here: it means "nothing loaded yet", which is
    // the only state where asking for older history makes no sense.
    if (!_ctrl.hasMore || _ctrl.events.isEmpty) return;
    // Everything that needs layout is asked AFTER the frame: this runs from a
    // controller notification, which can land before the timeline has attached
    // its scroll controller at all, and asking a scroll position that does not
    // exist yet would silently answer "nothing to do" — once, and never again,
    // because the room goes quiet.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _autoPaging) return;
      if (!_scrollController.hasClients) return;
      final visibleCount = _ctrl.filteredEvents.length;
      final Map<String, dynamic> decision;
      try {
        decision = RustSdkBackend.timelinePageMore({
          'visible_before': _autoPageVisibleBaseline,
          'visible_after': visibleCount,
          'pages_without_visible': _autoPagesWithoutVisible,
          'can_scroll': _scrollController.position.maxScrollExtent > 0,
          'has_more': _ctrl.hasMore,
        });
      } catch (e) {
        debugPrint('BCChatView: core paging decision unavailable: $e');
        return;
      }
      if (decision['page'] != true) return;
      if (visibleCount > _autoPageVisibleBaseline) {
        // A visible event arrived since the last automatic page (or this is
        // the first one): the budget starts over.
        _autoPagesWithoutVisible = 0;
      }
      _autoPagesWithoutVisible++;
      _autoPageVisibleBaseline = visibleCount;
      _autoPaging = true;
      _ctrl.loadMore().whenComplete(() {
        _autoPaging = false;
        // loadMore()'s own notification lands while the flag is still set, so
        // the next step is asked from here; the page budget bounds the chain.
        if (mounted) _maybeAutoPageOlderHistory();
      });
    });
  }

  /// #41/#117/#210/#636/REQ-CHAT-039 (REQ-PUSH-001/REQ-MISC-005): when this
  /// room was opened by tapping a notification, or from a matrix.to
  /// permalink/im.barechat:// deep link, that named a specific event
  /// (widget.initialEventId, see its own doc comment), arm a jump to that
  /// event once it's loaded — only reached once per room open (guarded by
  /// `_autoJumpedToNotifEvent`, reset in [didUpdateWidget] on a real room
  /// change) since it's driven from the notify-loop tail alongside
  /// [_maybeJumpToUnreadOnOpen], not because [jumpToEvent] itself is
  /// one-shot (it isn't — see its own doc comment for the "click the same
  /// link again" case, which goes through jumpToEvent directly instead).
  void _maybeJumpToNotificationEvent() {
    if (_autoJumpedToNotifEvent || !_scrollController.hasClients) return;
    final target = widget.initialEventId;
    _autoJumpedToNotifEvent = true;
    if (target == null || target.isEmpty) return;
    // The user asked for this specific event — don't also jump to
    // first-unread right after landing here.
    _autoJumpedUnread = true;
    jumpToEvent(target);
  }

  /// REQ-CHAT-039: scroll to and highlight [eventId], paging further back
  /// (via `_ctrl.loadMore()`) if it isn't loaded yet — a target 50+
  /// messages up (a realistic matrix.to permalink target, per this
  /// requirement's own verify step) is very unlikely to be in the first
  /// 30-event page a room opens with. Unlike the old one-shot
  /// `_autoJumpedToNotifEvent`-gated version, this is safe — and correct —
  /// to call again with the exact same [eventId]: re-arms
  /// `_pendingJumpEventId` every time rather than checking "did I already
  /// handle this id", so clicking the very same matrix.to link a second
  /// time (e.g. after having scrolled away) jumps again instead of silently
  /// no-op'ing. Called both from the initial-open path above and directly
  /// from BCMessageBubble (via `onJumpToEvent`) when a tapped permalink
  /// names the room already on screen, which never goes through
  /// `didUpdateWidget`'s room-change reset at all.
  void jumpToEvent(String eventId) {
    _pendingJumpEventId = eventId;
    _tryConsumePendingJump();
  }

  /// Attempts to resolve [_pendingJumpEventId] against the currently-loaded
  /// events. Found -> scrolls/highlights it and clears the pending target.
  /// Not found but more history exists -> pages further back and returns;
  /// `loadMore()`'s own `notifyListeners()` re-invokes this via `_onCtrl`,
  /// so it keeps paging one 30-event page at a time until the event is
  /// found or history is exhausted (`hasMore` false — e.g. a bogus/
  /// nonexistent event id), at which point it gives up instead of paging
  /// forever. `loadMore()` is already a no-op while a page fetch is in
  /// flight or once history is exhausted, so calling it on every retry is
  /// safe.
  void _tryConsumePendingJump() {
    final target = _pendingJumpEventId;
    if (target == null || !_scrollController.hasClients) return;
    final index = _ctrl.events.indexWhere((e) => e.id == target);
    if (index < 0) {
      if (_ctrl.hasMore) _ctrl.loadMore();
      return;
    }
    _pendingJumpEventId = null;
    _scrollToEvent(target);
  }

  /// FC #2142: when a room first opens and it has loaded events above the
  /// read marker, land on the first unread message instead of the newest one
  /// so new content is immediately visible. Runs once per room open and is
  /// re-armed in [didUpdateWidget] when navigating to a different room.
  /// Deliberately skips until [ChatController.fullyRead] has loaded (it races
  /// the first message batch), so a pending jump retries on the next notify.
  void _maybeJumpToUnreadOnOpen() {
    if (_autoJumpedUnread) return;
    final fr = _ctrl.fullyRead;
    if (fr == null || fr.isEmpty) return;
    final marker = _ctrl.events.indexWhere((e) => e.id == fr);
    // marker <= 0 means nothing above the read marker is loaded yet — either
    // the room is fully read or the marker predates the loaded window, so
    // there is nothing sensible to land on. Decide once and move on.
    if (marker <= 0) {
      _autoJumpedUnread = true;
      return;
    }
    _autoJumpedUnread = true;
    // The row for the read marker is usually still unbuilt — a reversed
    // ListView only builds what is near the viewport, and the marker is by
    // definition above the newest message. Ask after the frame instead of
    // guessing a pixel offset, and keep asking for a few frames: one is not
    // always enough once paging adds a page above it.
    _revealEventWhenBuilt(fr);
  }

  /// Calls [revealOffsetFor] on [eventId]'s row as soon as that row exists.
  void _revealEventWhenBuilt(String eventId, {int retries = 5}) {
    if (!mounted || _revealEvent(eventId) || retries <= 0) return;
    _bringRowIntoBuildRange(eventId);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _revealEventWhenBuilt(eventId, retries: retries - 1);
    });
    // A row already built has nothing to move and schedules no frame itself.
    WidgetsBinding.instance.scheduleFrame();
  }

  /// A reversed ListView builds only the rows near the viewport, so a row far
  /// above it has no render box for [_revealEvent] to measure and waiting
  /// never builds it. Jump to a proportional estimate of where it is (this
  /// only has to get the row built; [_revealEvent] then measures the real
  /// offset), and let the next retry refine it.
  void _bringRowIntoBuildRange(String eventId) {
    if (!_scrollController.hasClients) return;
    if (_timelineRowKeys[eventId]?.currentContext != null) return;
    // Offsets live in the rendered list, so index and length come from it.
    final shown = _ctrl.filteredEvents;
    final index = shown.indexWhere((e) => e.id == eventId);
    if (index < 0) return;
    final position = _scrollController.position;
    final estimate = position.maxScrollExtent * index / shown.length;
    _scrollController.jumpTo(
      estimate.clamp(position.minScrollExtent, position.maxScrollExtent),
    );
  }

  /// Scrolls so [eventId]'s row sits flush with the leading edge, measured
  /// from where that row actually is.
  ///
  /// This used to be `120.0 * (marker - 1)` — one fixed height per message.
  /// Real bubble heights in the same room measured 81.5, 154.5 and 124.5 px,
  /// so that arithmetic lands the viewport short or long of its target. The
  /// consequence is silent and specific: the row is still built, still has a
  /// real rect, and is still reported by the semantics tree — but it ends up
  /// above the top edge, which flags it `hidden`, leaves it unpainted and
  /// removes it from the platform accessibility tree, so uiautomator reports
  /// an empty timeline while nothing anywhere reports an error. The row's own
  /// box knows where it is; ask it rather than predicting it.
  bool _revealEvent(String eventId, {double alignment = 0.0}) {
    if (!_scrollController.hasClients) return false;
    final box = _timelineRowKeys[eventId]?.currentContext?.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return false;
    final offset = revealOffsetFor(
      box,
      _scrollController.position,
      alignment: alignment,
    );
    if (offset == null) return false;
    final position = _scrollController.position;
    if ((position.pixels - offset).abs() < 0.5) return true;
    _scrollController.animateTo(
      offset,
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeOut,
    );
    return true;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed || !mounted) return;
    _offlineTimer?.cancel();
    _resumeGraceTimer?.cancel();
    setState(() => _resyncPending = true);
    _resumeGraceTimer = Timer(const Duration(seconds: 20), () {
      if (mounted) setState(() => _resyncPending = false);
    });
  }

  /// purpose: Starts the offline gate from what the backend already knows.
  ///   [onSync] and [onSyncError] are broadcast streams, so a view opened
  ///   after the first sync never receives that emission, and the core
  ///   does not publish a round that changed nothing for up to 25 s
  ///   (REQ-CHAT-089 echo pacing). Waiting for an emission left
  ///   [_initialSyncDone] false for that long, and the error gate in
  ///   initState then dropped the first sync errors of a real connection
  ///   loss, so the offline line never came.
  /// input: none (reads [BareChatBackend.hasSynced] and [BareChatBackend.syncFailing]).
  /// output: none.
  /// sideEffects: sets [_initialSyncDone] and [_syncOnline] without setState
  ///   (called from initState); arms the 45 s offline timer when online.
  void _seedSyncStateFromBackend() {
    if (!_backend.hasSynced) return;
    _initialSyncDone = true;
    if (_backend.syncFailing) return;
    _syncOnline = true;
    _armOfflineTimer();
  }

  void _armOfflineTimer() {
    _offlineTimer?.cancel();
    _offlineTimer = Timer(const Duration(seconds: 45), () {
      if (mounted && _syncOnline) setState(() => _syncOnline = false);
    });
  }

  void _markSyncOnline() {
    _resumeGraceTimer?.cancel();
    _resyncPending = false;
    _initialSyncDone = true;
    _armOfflineTimer();
    if (mounted && !_syncOnline) setState(() => _syncOnline = true);
    // A fresh sync means the previous error is stale; drop it from the tooltip.
    if (_lastSyncError != null) setState(() => _lastSyncError = null);
  }

  @override
  void dispose() {
    // REQ-PUSH-012: only clear the marker if it's still pointing at THIS
    // room — guards against a rare dispose-ordering race where a new
    // BCChatView for a different room has already claimed it (e.g. via
    // didUpdateWidget on wide-screen layouts) before this old instance's
    // dispose runs.
    if (AppState().activeRoomId == widget.roomId)
      AppState().activeRoomId = null;
    AccountDrafts.put(_draftAccount, widget.roomId, _unsentText);
    _preparing.dispose();
    _typingTimer?.cancel();
    _sendBarrierTimer?.cancel();
    HardwareKeyboard.instance.removeHandler(_countTypedKey);
    _highlightTimer?.cancel();
    _recordingTimer?.cancel();
    _recordElapsedNotifier.dispose();
    WidgetsBinding.instance.removeObserver(this);
    _resumeGraceTimer?.cancel();
    _offlineTimer?.cancel();
    _presenceTimer?.cancel();
    _syncStatusSub?.cancel();
    _syncErrorSub?.cancel();
    _ctrl.removeListener(_onCtrl);
    _ctrl.dispose();
    _textController.dispose();
    _scrollController.dispose();
    _focusNode.dispose();
    _searchCtrl.dispose();
    _searchFocusNode.dispose();
    _editCtrl.dispose();
    super.dispose();
  }

  void _onTextChanged() {
    if (_textController.text.isEmpty) {
      unawaited(dropTakenReplies(_draftAccount, widget.roomId));
    }
    _typingTimer?.cancel();
    // FC #2871: typing notifications are toggleable.
    if (AppState().boolOf(SettingKeys.sendTyping)) {
      _ctrl.setTyping(_textController.text.isNotEmpty);
      _typingTimer = Timer(const Duration(seconds: 3), () {
        _ctrl.setTyping(false);
      });
    }
    _checkMention();
    // Refresh the composer "Typing…" label on every text change.
    if (mounted) setState(() {});
  }

  void _checkMention() {
    final text = _textController.text;
    final cursor = _textController.selection.baseOffset;
    if (cursor <= 0) {
      _mentionResults = [];
      return;
    }
    final before = text.substring(
      0,
      cursor > text.length ? text.length : cursor,
    );
    final atIdx = before.lastIndexOf('@');
    if (atIdx >= 0 && (atIdx == 0 || before[atIdx - 1] == ' ')) {
      final query = before.substring(atIdx + 1).toLowerCase();
      if (query.isNotEmpty && !query.contains(' ')) {
        _loadMentions(query);
        return;
      }
    }
    final colonIdx = before.lastIndexOf(':');
    if (colonIdx >= 0 && colonIdx > atIdx) {
      final emojiQuery = before.substring(colonIdx + 1).toLowerCase();
      if (AppState().boolOf(SettingKeys.emojiAutocomplete) &&
          emojiQuery.length >= 2 &&
          !emojiQuery.contains(' ')) {
        final results = searchEmojis(emojiQuery).take(8).toList();
        if (results.isNotEmpty) {
          setState(() {
            _emojiSuggestions = results;
            _suggestionIndex = 0;
          });
          return;
        }
      }
    }
    if (_mentionResults.isNotEmpty) setState(() => _mentionResults = []);
    if (_emojiSuggestions.isNotEmpty)
      setState(() {
        _emojiSuggestions = [];
        _suggestionIndex = 0;
      });
  }

  /// purpose: Accept the currently selected mention suggestion (#943).
  /// REQ-ROOM-012: the actual text/cursor math now lives in
  /// [applyMentionSuggestion] above (a room/space suggestion inserts a
  /// matrix.to permalink instead of `@name` — see its doc comment), so this
  /// is just wiring that pure result into the live `_textController`.
  void _acceptSuggestion(MentionSuggestion value) {
    final result = applyMentionSuggestion(
      value,
      text: _textController.text,
      cursorOffset: _textController.selection.baseOffset,
    );
    if (result != null) {
      _textController.text = result.text;
      _textController.selection = TextSelection.collapsed(
        offset: result.cursorOffset,
      );
    }
    setState(() => _mentionResults = []);
    _focusNode.requestFocus();
  }

  /// purpose: Accept the currently selected emoji suggestion (#943). Split
  /// out from the mention-accepting [_acceptSuggestion] above (REQ-ROOM-012)
  /// now that the two operate on different types (a [MentionSuggestion] vs.
  /// a plain emoji string) rather than one function branching on which of
  /// two lists happened to contain the passed-in string.
  void _acceptEmojiSuggestion(String value) {
    final cursor = _textController.selection.baseOffset;
    final text = _textController.text;
    final before = text.substring(
      0,
      cursor > text.length ? text.length : cursor,
    );
    final colonIdx = before.lastIndexOf(':');
    if (colonIdx >= 0) {
      final after = text.substring(cursor);
      _textController.text = '${before.substring(0, colonIdx)}$value$after';
      _textController.selection = TextSelection.collapsed(
        offset: colonIdx + value.length,
      );
    }
    setState(() {
      _emojiSuggestions = [];
      _suggestionIndex = 0;
    });
    _focusNode.requestFocus();
  }

  /// Wrap the composer selection with [before]/[after], or unwrap when the
  /// selection is already wrapped with them. No-op when selection is collapsed.
  void _toggleWrapSelection(String before, String after) {
    final text = _textController.text;
    final sel = _textController.selection;
    if (!sel.isValid || sel.isCollapsed) return;
    final start = sel.start;
    final end = sel.end;
    final selected = text.substring(start, end);
    if (selected.length >= before.length + after.length &&
        selected.startsWith(before) &&
        selected.endsWith(after)) {
      final inner = selected.substring(
        before.length,
        selected.length - after.length,
      );
      _textController.text =
          text.substring(0, start) + inner + text.substring(end);
      _textController.selection = TextSelection(
        baseOffset: start,
        extentOffset: start + inner.length,
      );
    } else {
      _textController.text =
          text.substring(0, start) +
          before +
          selected +
          after +
          text.substring(end);
      _textController.selection = TextSelection(
        baseOffset: start + before.length,
        extentOffset: end + before.length,
      );
    }
    _focusNode.requestFocus();
  }

  /// REQ-ROOM-012: also proposes the user's joined rooms/spaces matching
  /// [query], alongside the pre-existing `@room`/member suggestions — see
  /// [buildMentionSuggestions] (the pure logic this just wires up to a live
  /// backend). `_backend.rooms` is the same already-synced in-memory list
  /// BCChatList/the room directory read (no extra round trip needed, unlike
  /// `getMembers` above).
  final LatestCallGuard _mentionCalls = LatestCallGuard();

  Future<void> _loadMentions(String query) async {
    final ticket = _mentionCalls.begin();
    try {
      await readMembersLocalThenFull(
        local: () => _backend.getMembersLocal(widget.roomId),
        full: () => _backend.getMembers(widget.roomId),
        onMembers: (members) {
          // A slower read from an earlier keystroke must not overwrite the
          // suggestions of a later one.
          if (!mounted || !_mentionCalls.isLatest(ticket)) return;
          setState(() {
            _mentionResults = buildMentionSuggestions(
              query,
              members: members,
              rooms: _backend.roomsInCoreOrder,
            );
          });
        },
      );
    } catch (_) {
      // Fires on every keystroke of an @mention; a failed member fetch just
      // means no suggestions show for this query and the user can still
      // type the mention text manually, so neither a snackbar nor a
      // per-keystroke debugPrint is worth the noise here.
    }
  }

  /// REQ-ROOM-012: leading icon for a suggestion row, distinguishing all
  /// four [MentionSuggestionKind]s at a glance — `alternate_email` already
  /// marks a mention elsewhere in this same file (e.g. the "Copy room
  /// mention" menu item, the mentions-only filter toggle), and
  /// `folder_outlined` already marks a space everywhere it appears
  /// (chat_list.dart's spaces filter chip, the "Space" pill below).
  BCGlyph _mentionKindIcon(MentionSuggestionKind kind) {
    switch (kind) {
      case MentionSuggestionKind.everyone:
        return BCIcons.at;
      case MentionSuggestionKind.person:
        return BCIcons.user;
      case MentionSuggestionKind.room:
        return BCIcons.chat;
      case MentionSuggestionKind.space:
        return BCIcons.fleet;
    }
  }

  /// REQ-ROOM-012: the actual "is this a room or a space" (and, for free,
  /// "or a person") distinction the requirement's verify clause asks the
  /// mention-autocomplete list to show. Mirrors the exact pill styling
  /// chat_list_item.dart's "Space" badge/this file's own space-in-own-chat
  /// pill already use (`surfaceContainerHigh`/`onSurfaceVariant` theme
  /// colors, so light/dark both work automatically) rather than inventing a
  /// new visual language for this one list.
  Widget _mentionKindPill(ThemeData theme, MentionSuggestionKind kind) {
    final l10n = L10n.of(context);
    final label = switch (kind) {
      MentionSuggestionKind.everyone => l10n.chatViewMentionEveryone,
      MentionSuggestionKind.person => l10n.chatViewMentionPerson,
      MentionSuggestionKind.room => l10n.roomDirectoryFallbackName,
      MentionSuggestionKind.space => l10n.space,
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 10,
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }

  Widget _dayDivider(BCEvent event) {
    final now = DateTime.now();
    final dt = DateTime.fromMillisecondsSinceEpoch(event.originServerTs);
    final today = DateTime(now.year, now.month, now.day);
    final day = DateTime(dt.year, dt.month, dt.day);
    final diff = today.difference(day).inDays;
    final l10n = L10n.of(context);
    final isToday = diff == 0;
    final label = isToday
        ? l10n.today
        : diff == 1
        ? l10n.yesterday
        : '${dt.day}.${dt.month}.${dt.year}';
    // REQ-THEME-022: same "is this a large desktop monitor" signal
    // themes.dart already uses to grow the AppBar for wide layouts
    // (FluffyThemes.isColumnMode, lib/config/themes.dart:22-23,115) — this
    // floating day-divider pill was a fixed 11px/12px regardless of screen
    // size, which reads small on a big monitor. Mobile/narrow layouts keep
    // the exact previous sizing.
    final wide = FluffyThemes.isColumnMode(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Center(
        child: InkWell(
          onTap: null,
          borderRadius: BorderRadius.circular(12),
          child: Tooltip(
            message: isToday
                ? l10n.chatViewJumpFirstMessageTodayTooltip
                : l10n.chatViewJumpFirstMessageOfDayTooltip(label),
            child: Container(
              constraints: const BoxConstraints(minHeight: 48),
              padding: EdgeInsets.symmetric(
                horizontal: wide ? 12 : 10,
                vertical: wide ? 4 : 3,
              ),
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    label,
                    style: TextStyle(
                      fontSize: wide ? 13 : 11,
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(width: 4),
                  BCIcon(
                    BCIcons.chevD,
                    size: wide ? 14 : 12,
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  void _onScroll() {
    if (_scrollController.position.pixels >=
        _scrollController.position.maxScrollExtent - 200) {
      _ctrl.loadMore();
    }
    final atTop = _scrollController.position.pixels < 100;
    final max = _scrollController.position.maxScrollExtent;
    final percent = max > 0
        ? ((_scrollController.position.pixels / max) * 100).round()
        : 0;
    if (mounted &&
        (_showScrollFab != !atTop ||
            (_newBelow && atTop) ||
            _scrollPercent != percent)) {
      setState(() {
        _showScrollFab = !atTop;
        _scrollPercent = percent;
        if (atTop) _newBelow = false;
      });
    }
  }

  /// True when there are events newer than the read marker (FC #1514).
  bool get _hasUnread {
    final fr = _ctrl.fullyRead;
    if (fr == null || fr.isEmpty) return false;
    return _ctrl.events.any((e) => e.id == fr);
  }

  /// Count of events loaded after the read marker (events[0] is newest).
  int get _newCount {
    final fr = _ctrl.fullyRead;
    if (fr == null || fr.isEmpty) return 0;
    final idx = _ctrl.events.indexWhere((e) => e.id == fr);
    if (idx < 0) return 0;
    // Only events the user can see count as unread (not reactions etc.).
    final shownIds = _ctrl.filteredEvents.map((e) => e.id).toSet();
    return _ctrl.events.take(idx).where((e) => shownIds.contains(e.id)).length;
  }

  /// Number of current search matches that sit above the read marker, i.e. in
  /// the unread region of the loaded timeline. Mirrors [_newCount] but over
  /// the filtered results, so search mode can report how many hits are still
  /// unread. Returns 0 while the room is fully read or no query is active.
  int get _unreadSearchMatchCount {
    final query = _ctrl.searchQuery;
    if (query.isEmpty) return 0;
    final fr = _ctrl.fullyRead;
    if (fr == null || fr.isEmpty) return 0;
    final marker = _ctrl.events.indexWhere((e) => e.id == fr);
    if (marker <= 0) return 0;
    final unreadIds = _ctrl.events.take(marker).map((e) => e.id).toSet();
    var count = 0;
    for (final m in filterSearchResults(_ctrl.events, query)) {
      if (unreadIds.contains(m.id)) count++;
    }
    return count;
  }

  /// Number of loaded events that are thread replies, by the same real
  /// `m.thread` relation the thread-list sheet groups by
  /// ([loadedThreadReplyCount]) — not by a plain quote reply's
  /// `m.in_reply_to` target, which counted a different set than the
  /// sheet next to it showed. Used for the AppBar subtitle (#2874).
  int get _threadReplyCount => loadedThreadReplyCount(_ctrl.events);

  /// Fact-based participant count. The server's member_count was measured at
  /// 0 on a room the client is in — the stand's state is not trustworthy — so
  /// the count is taken from the facts the client holds: the local user
  /// (being in the room makes at least one participant) plus every distinct
  /// sender of the loaded timeline. This is the SINGLE source for the
  /// room's participant count everywhere it is shown: the header's '· N members'
  /// line, the header tooltip, and the empty-timeline room shape line.
  int get _participantCount {
    final senders = <String>{};
    for (final e in _ctrl.events) {
      final s = e.senderId;
      if (s != null && s.isNotEmpty) senders.add(s);
    }
    final me = _backend.userId;
    if (me != null && me.isNotEmpty) senders.add(me);
    // A freshly joined room has no messages yet: the sync-reported count is
    // the floor so the header does not say "1" with two people inside.
    // The synced joined-member count, when the core reported one, is the
    // truth: senders seen in the timeline include members who have since left.
    return _ctrl.memberCount > 0 ? _ctrl.memberCount : senders.length;
  }

  /// Muted '· N members' segment for the app-bar subtitle. Resolves the
  /// participant count from the client's own facts (see [_participantCount])
  /// and is omitted for direct chats, where the 'Direct message' label
  /// already conveys the room shape.
  String get _membersSuffix {
    for (final r in _backend.rooms) {
      if (r.id == widget.roomId) {
        if (r.isDirectChat) return '';
        final l10n = L10n.of(context);
        final joined = l10n.chatViewMembersSuffix(_participantCount);
        // The invited count is shown only while somebody is still invited.
        return _ctrl.invitedMemberCount > 0
            ? ' $joined ${l10n.chatViewInvitedSuffix(_ctrl.invitedMemberCount)}'
            : ' $joined';
      }
    }
    return '';
  }

  /// Muted one-line room summary shown in the empty timeline: participant count
  /// (by fact — see [_participantCount]) plus encryption state, or a 'Direct
  /// message' label for 1:1 chats. Uses only real room data and falls back to
  /// the room id while the room is not yet in the joined-room cache.
  String get _emptyRoomSummary {
    final l10n = L10n.of(context);
    for (final r in _backend.rooms) {
      if (r.id != widget.roomId) continue;
      // Encryption is said once, by the banner above the timeline.
      return r.isDirectChat
          ? l10n.chatViewDirectMessage
          : l10n.chatViewEmptyRoomShapeGroup(_participantCount);
    }
    return l10n.chatViewRoomFallback(widget.roomId);
  }

  /// Subtitle suffix: '· N msgs' plus a muted '· N replies' when any loaded
  /// event belongs to a thread.
  ///
  /// The '· N unread' part is THE unread counter of the chat screen — the one
  /// place the number is allowed to appear. The timeline's read-boundary pill
  /// and the 'jump to newest' pill both used to repeat it, so a room with 8
  /// unread messages showed the same 8 three times at once (UX audit 02.10,
  /// the same frame as the room-summary strip that ebd1af0 removed): a
  /// boundary marker and a scroll position are not a count, and they say so
  /// now.
  String get _subtitleSuffix {
    final l10n = L10n.of(context);
    // The localized segments carry their own '· ' separator; the first one
    // of the line has nothing before it.
    final base = l10n
        .chatViewMsgsCount(_ctrl.liveMessageCount)
        .replaceFirst(RegExp(r'^\s*·\s*'), '');
    final replies = _threadReplyCount;
    var suffix = replies == 0
        ? base
        : '$base ${l10n.chatViewRepliesCount(replies)}';
    suffix += _membersSuffix;
    if (_newCount > 0) suffix += l10n.chatViewUnreadCountSuffix(_newCount);
    return suffix;
  }

  /// Loaded media counts keyed by message type (events[0] is newest). Powers
  /// the muted media summary line in the app-bar header.
  Map<String, int> get _mediaCounts {
    final counts = <String, int>{
      'm.image': 0,
      'm.file': 0,
      'm.audio': 0,
      'm.video': 0,
    };
    for (final e in _ctrl.events) {
      final t = e.messageType;
      if (t != null &&
          (t == 'm.image' ||
              t == 'm.file' ||
              t == 'm.audio' ||
              t == 'm.video')) {
        counts[t] = (counts[t] ?? 0) + 1;
      }
    }
    return counts;
  }

  /// Human-readable per-type breakdown of [counts], e.g. '2 photos · 1 file'.
  String _mediaBreakdown(Map<String, int> counts) {
    final l10n = L10n.of(context);
    final parts = <String>[];
    void add(String type, String Function(int) label) {
      final n = counts[type] ?? 0;
      if (n > 0) parts.add(label(n));
    }

    add('m.image', l10n.chatViewPhotosCount);
    add('m.file', l10n.chatViewFilesCount);
    add('m.audio', l10n.chatViewVoicesCount);
    add('m.video', l10n.chatViewVideosCount);
    return parts.isEmpty ? l10n.chatViewNoMediaInRoom : parts.join(' · ');
  }

  /// True for the media message types tracked by the header media summary
  /// (photos, files, voice notes and videos).
  bool _isMediaEvent(BCEvent e) {
    final t = e.messageType;
    return t == 'm.image' || t == 'm.file' || t == 'm.audio' || t == 'm.video';
  }

  /// Compact 'Most active: A (12) · B (9) · C (4)' summary of the room's most
  /// frequent senders among the loaded messages. Reactions and state events
  /// are excluded (message events only), as is the local user's own
  /// activity. Returns '' when no other sender has sent anything loaded, so
  /// the item that reads it (the room-options menu's 'Jump to most active
  /// sender') simply disappears. It is NOT shown on the chat surface: a
  /// statistic about the room does not belong above the conversation, and it
  /// used to be the always-visible 'Most active' line the UX audit found
  /// there.
  String get _activeSendersSummary {
    final top = _topSenders(3);
    if (top.isEmpty) return '';
    final parts = top.map((e) => '${shortSenderId(e.$1)} (${e.$2})');
    return L10n.of(context).chatViewMostActivePrefix(parts.join(' · '));
  }

  /// The busiest senders among the loaded messages, most messages first, at
  /// most [limit] of them: counted, ranked and tie-broken by the core
  /// (barechat_top_senders), which skips reactions, events without a message
  /// type, empty senders and the local user.
  List<(String, int)> _topSenders(int limit) => RustSdkBackend.topSenders(
    [
      for (final e in _ctrl.events)
        {
          'sender': e.senderId,
          'event_type': e.eventType,
          'message_type': e.messageType,
        },
    ],
    _backend.userId ?? '',
    limit: limit,
  );

  /// The most frequent sender among the loaded messages (excluding the local
  /// user), or null when there is none. Used by the header 'Most active' tap
  /// target to jump to that sender's newest message. Shares the counting
  /// with [_activeSendersSummary] (both ask [_topSenders]).
  String? get _topSenderId => _topSenders(1).firstOrNull?.$1;

  /// Scroll to the newest loaded message from the room's most active sender,
  /// highlighting it (Ctrl+Shift+Y). No-op when nobody else has sent anything
  /// loaded. Mirrors the tap on the header 'Most active' line, which reuses
  /// this same helper so the tap and the shortcut can never drift apart.
  void _jumpToTopSender() {
    final top = _ctrl.events.where((e) {
      final t = e.messageType;
      return t != null &&
          t.isNotEmpty &&
          e.eventType != 'm.reaction' &&
          e.senderId == _topSenderId;
    }).firstOrNull;
    if (top != null) _scrollToEvent(top.id);
  }

  /// Scroll to the newest loaded media message (tap on the media summary).
  void _jumpToNewestMedia() {
    for (final e in _ctrl.events) {
      if (_isMediaEvent(e)) {
        _scrollToEvent(e.id);
        return;
      }
    }
  }

  /// Jump to the next media message below the viewport, wrapping to the
  /// newest media once the oldest is passed (Ctrl+Shift+PageDown). Mirrors
  /// [_jumpToNextMention]; media indices are computed over all loaded events
  /// since the timeline is newest-first (larger index = older).
  void _jumpToNextMedia() {
    if (!_scrollController.hasClients) return;
    final indices = <int>[];
    for (var i = 0; i < _ctrl.events.length; i++) {
      if (_isMediaEvent(_ctrl.events[i])) indices.add(i);
    }
    if (indices.isEmpty) return;
    final current = (_scrollController.position.pixels / 120).floor();
    var next = -1;
    for (final idx in indices) {
      if (idx > current) {
        next = idx;
        break;
      }
    }
    if (next < 0) next = indices.first;
    _scrollToEvent(_ctrl.events[next].id);
  }

  /// Jump to the previous media message above the viewport, wrapping to the
  /// oldest media once the newest is passed (Ctrl+Shift+PageUp). Mirrors
  /// [_jumpToNextMedia] in the opposite direction.
  void _jumpToPreviousMedia() {
    if (!_scrollController.hasClients) return;
    final indices = <int>[];
    for (var i = 0; i < _ctrl.events.length; i++) {
      if (_isMediaEvent(_ctrl.events[i])) indices.add(i);
    }
    if (indices.isEmpty) return;
    final current = (_scrollController.position.pixels / 120).floor();
    var prev = -1;
    for (var i = indices.length - 1; i >= 0; i--) {
      if (indices[i] < current) {
        prev = indices[i];
        break;
      }
    }
    if (prev < 0) prev = indices.last;
    _scrollToEvent(_ctrl.events[prev].id);
  }

  /// Compact muted 'icon + count' unit used by the media summary line.
  Widget _mediaTypeChip(BCGlyph icon, int count, String label) {
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;
    // Sits under the jump button's ExcludeSemantics, where a plain Tooltip
    // would orphan its overlay node (see withHoverTooltip).
    return withHoverTooltip(
      label,
      Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          BCIcon(icon, size: 11, color: muted),
          const SizedBox(width: 3),
          Text('$count', style: TextStyle(fontSize: 11, color: muted)),
          const SizedBox(width: 8),
        ],
      ),
    );
  }

  /// True while any loaded outgoing event is still being sent.
  bool get _isSending =>
      _ctrl.events.any((e) => e.status == BCEventStatus.sending);

  /// Muted 'Sending… ' prefix shown in the app-bar subtitle while any outgoing
  /// event is still being uploaded. The regular subtitle stays visible.
  String get _sendingPrefix =>
      _isSending ? '${L10n.of(context).chatViewSendingEllipsis} · ' : '';

  /// Muted 'Syncing… ' prefix shown in the app-bar subtitle while the first
  /// batch of messages is still loading.
  String get _syncingPrefix =>
      _ctrl.loading ? '${L10n.of(context).chatViewSyncingEllipsis} · ' : '';

  /// Whether the current room is pinned/favourite. Shows a small pin icon
  /// next to the room name in the app bar.
  bool get _isRoomPinned {
    for (final r in _backend.rooms) {
      if (r.id == widget.roomId) return r.isFavourite;
    }
    return false;
  }

  /// Whether this room is a 1:1 direct chat (uses a muted label in the
  /// app bar title row).
  bool get _isDirectRoom {
    for (final r in _backend.rooms) {
      if (r.id == widget.roomId) return r.isDirectChat;
    }
    return false;
  }

  /// Whether the current room's membership is 'leave'; shows a muted
  /// 'Left room' label in the app bar.
  bool get _isLeftRoom {
    for (final r in _backend.rooms) {
      if (r.id == widget.roomId) return r.membership == BCMembership.leave;
    }
    return false;
  }

  String? get _roomAlias {
    for (final r in _backend.rooms) {
      if (r.id == widget.roomId) return r.canonicalAlias;
    }
    return null;
  }

  /// Whether the local user dismissed the 'not end-to-end encrypted' banner
  /// for this room. Persisted per-room via AppState; the header lock state
  /// still reflects the real encryption status regardless of this flag.
  bool get _unencryptedBannerDismissed =>
      AppState().boolOf('dismiss_unencrypted_${widget.roomId}');

  /// Dismisses the 'not end-to-end encrypted' notice for this room and
  /// confirms it with a snackbar. Both doors into the action (the Semantics
  /// node and the InkWell) run this one method: they used to hold identical
  /// closures, so a fix applied to only one of them would leave the other
  /// path announced by tooltip alone.
  void _dismissUnencryptedBanner() {
    AppState().setBool('dismiss_unencrypted_${widget.roomId}', true);
    if (!mounted) return;
    setState(() {});
    final l10n = L10n.of(context);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        // The built-in close icon is a tooltip-only IconButton on a wide
        // window (SnackBarThemeData.showCloseIcon): a screen reader announces
        // it, but find.bySemanticsLabel and devctl activate cannot reach it.
        // Off here, and replaced by a close button with its own label and
        // bounds.
        showCloseIcon: false,
        content: Row(
          children: [
            Expanded(child: Text(l10n.chatViewUnencryptedWarningDismissed)),
            _LabeledSnackBarCloseButton(label: l10n.close),
          ],
        ),
      ),
    );
  }

  /// Favourite state shown by the app-bar heart: the room list value unless
  /// overridden locally this session (the override is applied optimistically
  /// while the server round-trip runs).
  bool get _isFavourite => _favouriteOverride ?? _isRoomPinned;

  /// Toggle the room's favourite state. Applies the change optimistically and
  /// mirrors it to the server via the m.favourite tag; on failure the local
  /// override is rolled back.
  void _toggleFavourite() {
    final next = !_isFavourite;
    setState(() => _favouriteOverride = next);
    AppState()
        .setFavourite(widget.roomId, next)
        .then((_) {
          final current = AppState().backend.rooms.any(
            (r) => r.id == widget.roomId && r.isFavourite == next,
          );
          if (mounted && !current) setState(() => _favouriteOverride = null);
        })
        .catchError((e) {
          // The heart icon was already flipped optimistically; rolling it back
          // with no explanation would look like the tap just didn't register,
          // so tell the user the change didn't actually stick.
          if (mounted) {
            setState(() => _favouriteOverride = null);
            showError(
              e,
              label: L10n.of(context).chatViewLabelFailedToUpdateFavourite,
            );
          }
        });
  }

  /// Tooltip for the app-bar subtitle: 'N members in this room' for rooms,
  /// 'Direct chat' for DMs. Falls back to '0 members' when the room isn't in
  /// the joined-room cache yet.
  String get _memberTooltip {
    final l10n = L10n.of(context);
    for (final r in _backend.rooms) {
      if (r.id == widget.roomId) {
        if (r.isDirectChat) return l10n.chatViewDirectChat;
        return l10n.chatViewMembersInRoomTooltip(_participantCount);
      }
    }
    return l10n.chatViewMembersInRoomTooltip(0);
  }

  /// Scroll-position indicator label on the 'jump to newest' pill: '● new'
  /// while messages are below, otherwise how far above the newest message we
  /// are. It states WHERE, never HOW MANY — the unread count has exactly one
  /// home on this screen, the app-bar subtitle's '· N unread'
  /// (see [_subtitleSuffix]), and this pill used to restate it as '● N new'
  /// while the same number was already in the header.
  String get _scrollLabel {
    final l10n = L10n.of(context);
    if (_newCount > 0 || _newBelow) return l10n.chatViewScrollNewOnly;
    return l10n.chatViewScrollPercent(_scrollPercent);
  }

  /// Compact 'Aug 2' label for the oldest visible day, shown by the sticky
  /// header pill when the chat is scrolled away from the latest day.
  String _stickyDayLabel(int ms) {
    final dt = DateTime.fromMillisecondsSinceEpoch(ms);
    // REQ-CHAT/l10n: locale-correct month name/order via intl's DateFormat
    // (same infrastructure utils.dart's own timestamp helpers already use)
    // instead of a hardcoded English month abbreviation array.
    return intl.DateFormat.MMMd(
      Localizations.localeOf(context).toString(),
    ).format(dt);
  }

  /// Tooltip for the 'Newest' scroll FAB: names the room and, when known, the
  /// newest sender.
  String get _newestTooltip {
    final shown = _ctrl.filteredEvents;
    final ev = shown.isNotEmpty ? shown.first : null;
    final sender = ev?.senderId;
    final room = _ctrl.roomName ?? widget.roomId;
    final l10n = L10n.of(context);
    final base = l10n.chatViewNewestTooltipBase(room);
    if (sender == null) return base;
    return '$base${l10n.chatViewNewestTooltipSuffix(shortSenderId(sender))}';
  }

  void _jumpToLatest() {
    setState(() => _newBelow = false);
    if (!_scrollController.hasClients) return;
    final max = _scrollController.position.maxScrollExtent;
    if (max > 0) {
      _scrollController.animateTo(
        0,
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeOutCubic,
      );
    } else {
      _scrollController.jumpTo(0);
    }
  }

  /// Jump to the most recently active joined room — the room whose newest
  /// message (latestEventTime) is the most recent — Ctrl+Shift+O. Stays put
  /// when the current room is already the newest or there is no other room.
  void _openNewestActiveRoom() {
    final rooms = _backend.rooms
        .where((r) => r.membership == BCMembership.join)
        .toList();
    if (rooms.length < 2) return;
    BCRoom? newest;
    for (final r in rooms) {
      if (r.id == widget.roomId) continue;
      if (newest == null || r.latestEventTime > newest.latestEventTime) {
        newest = r;
      }
    }
    if (newest == null) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          L10n.of(context).chatViewOpenedNewestRoom(newest.displayName),
        ),
        duration: const Duration(seconds: 1),
      ),
    );
    context.go(roomLocation(newest.id));
  }

  /// Switch to the previous/next joined room (Ctrl+Alt+ArrowLeft/Right).
  /// Mirrors the horizontal-swipe navigation in [build]'s GestureDetector:
  /// walks the joined-room list with wrap-around and lands in the adjacent
  /// room, naming it in a brief snackbar since keyboard navigation has no
  /// drag feedback. No-op when there is nothing to switch to.
  void _switchAdjacentRoom({required bool forward}) {
    final target = adjacentJoinedRoom(
      _backend.roomsInCoreOrder,
      widget.roomId,
      forward: forward,
    );
    if (target == null) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          L10n.of(context).chatViewSwitchedToRoom(target.displayName),
        ),
        duration: const Duration(seconds: 1),
      ),
    );
    context.go(roomLocation(target.id));
  }

  /// Jump to the first message sent today (the oldest loaded event of the
  /// current day, right where the 'Today' divider sits). Falls back to the
  /// newest message when nothing was sent today. Triggered by Ctrl+T.
  void _jumpToToday() {
    if (!_scrollController.hasClients) return;
    final events = _ctrl.filteredEvents;
    if (events.isEmpty) return;
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    // events[0] is newest, so iterate forward and keep the last index that is
    // still today — that is the boundary where the 'Today' divider appears.
    var todayIndex = -1;
    for (var i = 0; i < events.length; i++) {
      final dt = DateTime.fromMillisecondsSinceEpoch(events[i].originServerTs);
      if (dt.year == today.year &&
          dt.month == today.month &&
          dt.day == today.day) {
        todayIndex = i;
      } else {
        break;
      }
    }
    if (todayIndex < 0) {
      _jumpToLatest();
      return;
    }
    _scrollToEvent(events[todayIndex].id);
  }

  /// Jump to the oldest loaded message (Ctrl+Shift+ArrowUp).
  void _jumpToOldest() {
    if (!_scrollController.hasClients) return;
    final max = _scrollController.position.maxScrollExtent;
    if (max > 0) {
      _scrollController.animateTo(
        max,
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeOutCubic,
      );
    } else {
      _scrollController.jumpTo(0);
    }
  }

  /// Scroll to the next day divider ahead of the current viewport (older
  /// direction). Falls back to the oldest loaded message when no divider is
  /// ahead. Triggered by Ctrl+PageDown.
  void _scrollToNextDayDivider() {
    if (!_scrollController.hasClients) return;
    final events = _ctrl.filteredEvents;
    if (events.isEmpty) return;
    final current = _scrollController.position.pixels;
    int? targetIndex;
    for (var i = 0; i < events.length; i++) {
      final prev = i + 1 < events.length ? events[i + 1] : null;
      final isDivider =
          prev != null &&
          !isSameDay(prev.originServerTs, events[i].originServerTs);
      if (isDivider && 120.0 * i > current + 1) {
        targetIndex = i;
        break;
      }
    }
    if (targetIndex == null) {
      _scrollController.animateTo(
        _scrollController.position.maxScrollExtent,
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeOut,
      );
      return;
    }
    _scrollController.animateTo(
      120.0 * targetIndex,
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeOut,
    );
  }

  /// Scroll to the previous day divider ahead of the current viewport (newer
  /// direction, toward today). Falls back to the newest loaded message when
  /// no divider is ahead. Triggered by Ctrl+PageUp.
  void _scrollToPrevDayDivider() {
    if (!_scrollController.hasClients) return;
    final events = _ctrl.filteredEvents;
    if (events.isEmpty) return;
    final current = _scrollController.position.pixels;
    int? targetIndex;
    for (var i = 0; i < events.length; i++) {
      final prev = i + 1 < events.length ? events[i + 1] : null;
      final isDivider =
          prev != null &&
          !isSameDay(prev.originServerTs, events[i].originServerTs);
      // events[0] is newest, so keep the last divider above the viewport.
      if (isDivider && 120.0 * i < current - 1) {
        targetIndex = i;
      }
    }
    if (targetIndex == null) {
      _scrollController.animateTo(
        0,
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeOut,
      );
      return;
    }
    _scrollController.animateTo(
      120.0 * targetIndex,
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeOut,
    );
  }

  /// Scroll to the first unread event (the one just above the read marker).
  /// Shared by the read-marker pill and the "Scroll to unread" button.
  void _jumpToFirstUnreadFromMarker() {
    final fr = _ctrl.fullyRead;
    if (fr == null || fr.isEmpty) return;
    final marker = _ctrl.events.indexWhere((e) => e.id == fr);
    if (marker > 0) {
      _scrollToEvent(_ctrl.events[marker - 1].id);
    }
  }

  /// Scroll to the first event that comes after the read marker.
  void _jumpToFirstUnread() {
    final fr = _ctrl.fullyRead;
    if (fr == null || fr.isEmpty) return;
    final index = _ctrl.events.indexWhere((e) => e.id == fr);
    if (index < 0 || !_scrollController.hasClients) return;
    // index 0 is the newest event; unread messages sit at indices < read marker.
    final target = (index - 1).clamp(0, _ctrl.events.length - 1);
    final offset = index == 0 ? 0.0 : 120.0 * target;
    _scrollController.animateTo(
      offset,
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeOut,
    );
  }

  /// Jump to the first unread message from the app-bar 'N new' badge and
  /// Ctrl+G. Prefers the read-marker scroll, falling back to the first event
  /// after the read marker.
  void _jumpToUnread() {
    final fr = _ctrl.fullyRead;
    if (fr == null || fr.isEmpty) return;
    final index = _ctrl.events.indexWhere((e) => e.id == fr);
    if (index > 0) {
      _jumpToFirstUnreadFromMarker();
    } else {
      _jumpToFirstUnread();
    }
  }

  /// Jump to the next unread message, cycling newest-to-oldest through the
  /// events above the read marker (Ctrl+Shift+G). Unlike [Ctrl+G], which
  /// always lands on the first unread, each press advances one message so the
  /// user can review new messages in order. Wraps around to the newest unread.
  void _jumpToNextUnread() {
    final fr = _ctrl.fullyRead;
    if (fr == null || fr.isEmpty) return;
    final marker = _ctrl.events.indexWhere((e) => e.id == fr);
    if (marker <= 0) return;
    final unread = List<int>.generate(marker, (i) => i);
    if (unread.isEmpty) return;
    final target = unread[_unreadCycleIndex % unread.length];
    _unreadCycleIndex = (_unreadCycleIndex + 1) % unread.length;
    _scrollToEvent(_ctrl.events[target].id);
  }

  /// Jump to the previous unread message, walking back oldest-to-newest
  /// through the events above the read marker (Ctrl+Alt+Shift+G). Mirrors
  /// [_jumpToNextUnread] in the opposite direction, so alternating the two
  /// shortcuts walks through new messages forward and back; both share
  /// [_unreadCycleIndex] so 'next then previous' returns to the same message.
  void _jumpToPreviousUnread() {
    final fr = _ctrl.fullyRead;
    if (fr == null || fr.isEmpty) return;
    final marker = _ctrl.events.indexWhere((e) => e.id == fr);
    if (marker <= 0) return;
    final unread = List<int>.generate(marker, (i) => i);
    if (unread.isEmpty) return;
    _unreadCycleIndex = (_unreadCycleIndex - 1 + unread.length) % unread.length;
    _scrollToEvent(_ctrl.events[unread[_unreadCycleIndex]].id);
  }

  /// Scroll to a specific event (e.g. the original of a reply, FC #2378).
  void _scrollToEvent(String eventId) {
    if (!_scrollController.hasClients ||
        !_ctrl.events.any((e) => e.id == eventId)) {
      return;
    }
    // Where the row is comes from the row itself: a fixed height per message
    // lands a tall or short timeline somewhere else.
    _revealEventWhenBuilt(eventId);
    setState(() => _highlightedId = eventId);
    _highlightTimer?.cancel();
    _highlightTimer = Timer(const Duration(milliseconds: 2000), () {
      if (!mounted) return;
      setState(() => _highlightedId = null);
    });
  }

  /// Jump to the next in-chat search match, wrapping to the first match once
  /// the last one is reached. Triggered by Enter in the search field.
  void _jumpToNextSearchMatch() {
    final matches = filterSearchResults(_ctrl.events, _ctrl.searchQuery);
    if (matches.isEmpty || !_scrollController.hasClients) return;
    final event = matches[_searchMatchIndex % matches.length];
    _scrollToEvent(event.id);
    setState(
      () => _searchMatchIndex = (_searchMatchIndex + 1) % matches.length,
    );
  }

  /// Jump to the previous in-chat search match, wrapping to the last match once
  /// the first one is reached. Counterpart of [_jumpToNextSearchMatch].
  void _jumpToPreviousSearchMatch() {
    final matches = filterSearchResults(_ctrl.events, _ctrl.searchQuery);
    if (matches.isEmpty || !_scrollController.hasClients) return;
    final index = (_searchMatchIndex - 1 + matches.length) % matches.length;
    _scrollToEvent(matches[index].id);
    setState(() => _searchMatchIndex = index);
  }

  /// REQ-FIND-016: shows the extra matches [ChatController.historyMatches]
  /// found via the server's full-history search that aren't in the loaded
  /// timeline yet — tapping one closes this sheet and hands the event id to
  /// the SAME jump-to-context path a tapped matrix.to permalink or
  /// notification already uses ([jumpToEvent]): it pages further back
  /// (`_ctrl.loadMore()`) until that specific event is loaded, then scrolls
  /// to and highlights it, exactly like any other "jump to a specific
  /// message not currently on screen" action in this screen.
  void _showHistoryMatches(List<BCSearchResult> results) {
    final theme = Theme.of(context);
    showModalBottomSheet(
      context: context,
      showDragHandle: true,
      builder: (sheetCtx) => SafeArea(
        child: ListView.builder(
          shrinkWrap: true,
          itemCount: results.length,
          itemBuilder: (itemCtx, i) {
            final r = results[i];
            return ListTile(
              leading: const BCIcon(BCIcons.history),
              title: Text(r.body, maxLines: 2, overflow: TextOverflow.ellipsis),
              subtitle: Text(
                r.sender,
                style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
              ),
              onTap: () {
                Navigator.of(sheetCtx).pop();
                jumpToEvent(r.eventId);
              },
            );
          },
        ),
      ),
    );
  }

  /// Jump to the next message that mentions me, wrapping around to the first
  /// mention once the newest one is passed (Ctrl+J).
  void _jumpToNextMention() {
    final userId = _backend.userId;
    if (userId == null || !_scrollController.hasClients) return;
    final indices = <int>[];
    for (var i = 0; i < _ctrl.events.length; i++) {
      final body = _ctrl.events[i].body;
      if (body != null && body.contains('@$userId')) indices.add(i);
    }
    if (indices.isEmpty) return;
    // events[0] is newest; larger indices are older. Pick the first mention
    // below the current viewport, wrapping to the newest mention.
    final current = (_scrollController.position.pixels / 120).floor();
    var next = -1;
    for (final idx in indices) {
      if (idx > current) {
        next = idx;
        break;
      }
    }
    if (next < 0) next = indices.first;
    _scrollToEvent(_ctrl.events[next].id);
  }

  /// Jump to the previous message that mentions me, wrapping around to the
  /// last mention once the oldest one is passed (Ctrl+Shift+J). Mirrors
  /// [_jumpToNextMention] in the opposite direction.
  void _jumpToPreviousMention() {
    final userId = _backend.userId;
    if (userId == null || !_scrollController.hasClients) return;
    final indices = <int>[];
    for (var i = 0; i < _ctrl.events.length; i++) {
      final body = _ctrl.events[i].body;
      if (body != null && body.contains('@$userId')) indices.add(i);
    }
    if (indices.isEmpty) return;
    // events[0] is newest; larger indices are older. Pick the first mention
    // above the current viewport, wrapping to the oldest mention.
    final current = (_scrollController.position.pixels / 120).floor();
    var prev = -1;
    for (var i = indices.length - 1; i >= 0; i--) {
      if (indices[i] < current) {
        prev = indices[i];
        break;
      }
    }
    if (prev < 0) prev = indices.last;
    _scrollToEvent(_ctrl.events[prev].id);
  }

  /// Scroll to the most recent message sent by the local user, highlighting it
  /// (Ctrl+Shift+D). Falls back to the newest message when the user hasn't
  /// sent anything in this room. Mirrors [_jumpToLatest] but targets outgoing
  /// events only.
  void _jumpToMyLastMessage() {
    if (!_scrollController.hasClients) return;
    final userId = _backend.userId;
    if (userId != null) {
      for (final e in _ctrl.events) {
        if (e.senderId == userId) {
          _scrollToEvent(e.id);
          return;
        }
      }
    }
    _jumpToLatest();
  }

  Future<void> _markRoomRead() async {
    if (AppState().unreadRooms.contains(widget.roomId)) {
      AppState().toggleUnread(widget.roomId);
    }
    final latest = _ctrl.events.isNotEmpty ? _ctrl.events.first.id : null;
    // barechat_mark_read now sends a real public m.read receipt (not just
    // the private fully_read marker) — honor "Send read receipts" here too,
    // same as chat_controller.dart's own read-marking path. Clearing the
    // local unread flag above stays unconditional either way.
    if (latest != null && AppState().boolOf(SettingKeys.sendReadReceipts)) {
      await _backend.markRead(widget.roomId, latest);
    }
    if (mounted) {
      setState(() {});
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(L10n.of(context).chatViewMarkedAsRead)),
      );
    }
  }

  Future<void> _markRoomUnread() async {
    if (!AppState().unreadRooms.contains(widget.roomId)) {
      await AppState().toggleUnread(widget.roomId);
    }
    if (mounted) {
      setState(() {});
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(L10n.of(context).chatViewMarkedUnread)),
      );
    }
  }

  /// Mark the room as fully read from the selection toolbar: the room is
  /// considered read up to the newest loaded event.
  Future<void> _markSelectedRead() async {
    final latest = _ctrl.events.isNotEmpty ? _ctrl.events.first.id : null;
    // See _markRoomRead's comment: barechat_mark_read now sends a real
    // public m.read receipt, so this respects "Send read receipts" too.
    if (latest != null && AppState().boolOf(SettingKeys.sendReadReceipts)) {
      await _backend.markRead(widget.roomId, latest);
    }
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(L10n.of(context).chatViewMarkedRead)),
      );
    }
  }

  Future<void> _leaveRoom() async {
    final confirm = await confirmDialog(
      context,
      title: L10n.of(context).chatViewLeaveRoomTitle,
      message: L10n.of(context).areYouSure,
      confirmLabel: L10n.of(context).leave,
      destructive: true,
    );
    if (!confirm) return;
    try {
      await _backend.leaveRoom(widget.roomId);
      if (!mounted) return;
      closeChat(context);
    } catch (e) {
      if (mounted)
        showError(e, label: L10n.of(context).chatViewLabelFailedToLeave);
    }
  }

  /// Rejoin a room the local user has left (membership 'leave'). Shown as an
  /// app-bar action whenever [_isLeftRoom] is true. The app-bar button turns
  /// into a spinner and is disabled while a join is in flight, so repeated
  /// clicks (or Ctrl+Shift+L spam) can't fire overlapping joins.
  Future<void> _rejoinRoom() async {
    if (_joiningRoom) return;
    setState(() => _joiningRoom = true);
    try {
      await _backend.joinRoom(widget.roomId);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(L10n.of(context).chatViewRejoinedRoom)),
      );
      _ctrl.loadRoomInfo();
    } catch (e) {
      if (mounted)
        showError(e, label: L10n.of(context).chatViewLabelFailedToRejoin);
    } finally {
      if (mounted) setState(() => _joiningRoom = false);
    }
  }

  /// The current room's live info from the joined-room cache (member count,
  /// direct-chat flag) — same lookup [_membersSuffix]/[_emptyRoomSummary]
  /// already do, reused here to decide 1:1 WebRTC vs. group Jitsi handoff.
  BCRoom? get _currentRoom {
    for (final r in _backend.rooms) {
      if (r.id == widget.roomId) return r;
    }
    return null;
  }

  /// Ask before placing a call, then either navigate to BareChat's own 1:1
  /// call screen (REQ-CALL-001, real RTCPeerConnection) or, for a group
  /// room, hand off to Jitsi (REQ-CALL-003) — this app has no multi-party
  /// SFU/MCU of its own.
  Future<void> _confirmAndStartCall({required bool video}) async {
    final room = _currentRoom;
    if (room != null && !room.isDirectChat && room.memberCount > 2) {
      await _confirmAndStartGroupCall();
      return;
    }
    final l10n = L10n.of(context);
    final confirm = await confirmDialog(
      context,
      title: video
          ? l10n.chatViewStartVideoCallTitle
          : l10n.chatViewStartVoiceCallTitle,
      message: video
          ? l10n.chatViewStartVideoCallMessage
          : l10n.chatViewStartVoiceCallMessage,
      confirmLabel: l10n.notificationRuleCall,
      cancelLabel: l10n.cancel,
    );
    if (!confirm || !mounted) return;
    context.push(
      video
          ? roomLocation(widget.roomId, suffix: '/call?video=true')
          : roomLocation(widget.roomId, suffix: '/call'),
      extra: _callUseCase,
    );
  }

  /// REQ-CALL-003: group rooms (more than 2 members) hand off to an
  /// external Jitsi Meet room at the user-configured domain (Settings →
  /// Calls → Jitsi server domain, empty by default: with no domain set the
  /// handoff is off and the user is told to configure one) instead of
  /// BareChat's own peer-to-peer call screen. This is a real, working
  /// integration — it opens a genuine Jitsi Meet room every member can
  /// join — but it is deliberately an external-browser handoff, NOT an
  /// embedded native Jitsi widget (that would need a WebView/native SDK
  /// dependency this session didn't add); see the calls_voip audit for the
  /// honest scope of what "group calls load the Jitsi widget" means here.
  Future<void> _confirmAndStartGroupCall() async {
    final domain = AppState().stringOf(SettingKeys.jitsiDomain).trim();
    // No server configured: group calls are off until the user names their
    // own Jitsi domain. Never fall back to a third-party server.
    if (domain.isEmpty) {
      showError(
        L10n.of(context).settingNotSet,
        label: L10n.of(context).settingLabelJitsiDomain,
      );
      return;
    }
    // Deterministic per-room slug (not random) so every member's tap opens
    // the SAME Jitsi room for this Matrix room, without needing any
    // additional signaling to agree on a meeting name.
    final slug =
        'BareChat_${widget.roomId.replaceAll(RegExp(r'[^A-Za-z0-9]'), '')}';
    final confirm = await confirmDialog(
      context,
      title: L10n.of(context).chatViewStartGroupVideoCallTitle,
      message: L10n.of(context).chatViewGroupCallDisclosure(domain),
      confirmLabel: L10n.of(context).chatViewOpenJitsi,
    );
    if (!confirm || !mounted) return;
    final uri = Uri.parse('https://$domain/$slug');
    try {
      final launched = await launchUrl(
        uri,
        mode: LaunchMode.externalApplication,
      );
      if (!launched && mounted) {
        showError(
          L10n.of(context).chatViewCouldNotOpenJitsi,
          label: L10n.of(context).chatViewLabelGroupCall,
        );
      }
    } catch (e) {
      if (mounted)
        showError(e, label: L10n.of(context).chatViewLabelFailedToOpenJitsi);
    }
  }

  void _startReply(BCEvent event) {
    _ctrl.startReply(event);
    _focusNode.requestFocus();
  }

  Future<void> _replyPrivate(BCEvent event) async {
    final senderId = event.senderId;
    if (senderId == null) return;
    try {
      final dmId = await _backend.createRoom(
        isDm: true,
        inviteUserIds: [senderId],
      );
      if (!mounted) return;
      if (dmId != null) {
        context.push(roomLocation(dmId));
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(L10n.of(context).chatViewOpenedPrivateChat)),
        );
      }
    } catch (e) {
      if (mounted)
        showError(
          e,
          label: L10n.of(context).chatViewLabelFailedToOpenPrivateChat,
        );
    }
  }

  /// Name for the sender of a thread's newest reply: the event's own, else the
  /// room member's display name (a bundled `latest_event` has only an id).
  String? _threadLastSenderName(BCEvent root, List<BCEvent> loaded) {
    final last = threadLastReplyOf(root, loaded);
    if (last == null || last.senderName != null) return null;
    final id = last.senderId;
    return id == null ? null : _memberNames[id];
  }

  /// REQ-CHAT-058: open (or start) a thread rooted at [event].
  void _openThread(BCEvent event) {
    Navigator.of(context)
        .push(
          MaterialPageRoute(
            builder: (_) => BCThreadView(
              roomId: widget.roomId,
              rootEvent: event,
              controller: _ctrl,
              resolveMxc: _backend.resolveMxc,
              currentUserId: _backend.userId,
              isDirectRoom: _isDirectRoom,
              memberNames: _memberNames,
            ),
          ),
        )
        .then((_) {
          if (mounted) setState(() {});
        });
  }

  void _startEdit(BCEvent event) {
    // REQ-CHAT-042: save whatever draft was already in the composer before
    // it gets overwritten with the message being edited, below.
    _preEditDraft = _textController.text;
    _ctrl.startEdit(event);
    _editCtrl.text = event.body ?? '';
    _textController.text = event.body ?? '';
    _focusNode.requestFocus();
  }

  void _selectAll() {
    setState(() {
      for (final ev in _ctrl.filteredEvents) {
        _ctrl.selected.add(ev.id);
      }
    });
  }

  /// Copy the bodies of all selected messages to the clipboard, newest-first.
  /// Shared by the selection-toolbar Copy button and the Ctrl+C shortcut.
  Future<void> _copySelectedMessages() async {
    final messenger = ScaffoldMessenger.of(context);
    final l10n = L10n.of(context);
    final buf = StringBuffer();
    for (final id in _ctrl.selected) {
      final ev = _ctrl.events.where((e) => e.id == id).firstOrNull;
      if (ev != null && ev.body != null && ev.body!.isNotEmpty) {
        if (buf.isNotEmpty) buf.writeln();
        buf.write(ev.body);
      }
    }
    await Clipboard.setData(ClipboardData(text: buf.toString()));
    messenger.showSnackBar(
      SnackBar(
        content: Text(l10n.chatViewCopiedMessages(_ctrl.selected.length)),
      ),
    );
  }

  /// Confirm and bulk-delete the messages currently in the selection.
  /// Shared by the toolbar Delete button and the Delete/Backspace shortcut.
  Future<void> _confirmDeleteSelection() async {
    final n = _ctrl.selected.length;
    final confirm = await confirmDialog(
      context,
      title: L10n.of(context).chatViewDeleteMessagesTitle(n),
      message: L10n.of(context).chatViewDeleteMessageBody,
      confirmLabel: L10n.of(context).delete,
      cancelLabel: L10n.of(context).cancel,
      destructive: true,
    );
    if (!confirm || !mounted) return;
    for (final id in _ctrl.selected) {
      final ev = _ctrl.events.where((e) => e.id == id).firstOrNull;
      if (ev != null) {
        // a refused one comes back on screen; say why
        await _ctrl.deleteMessage(
          ev,
          onError: (e) {
            if (mounted) showError(e);
          },
        );
      }
    }
    _ctrl.exitSelection();
    _focusNode.requestFocus();
  }

  /// Word count of the current composer draft (whitespace-split), shown
  /// muted next to the character count.
  int get _composerWordCount {
    final text = _textController.text.trim();
    if (text.isEmpty) return 0;
    return text.split(RegExp(r'\s+')).length;
  }

  /// Total word count across all selected messages' bodies.
  int get _selectedWordCount {
    var count = 0;
    for (final id in _ctrl.selected) {
      final ev = _ctrl.events.where((e) => e.id == id).firstOrNull;
      final body = ev?.body;
      if (body == null || body.isEmpty) continue;
      count += body.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).length;
    }
    return count;
  }

  /// First selected event (in newest-first order), used for permalinks.
  String? get _firstSelectedEventId {
    for (final ev in _ctrl.events) {
      if (_ctrl.selected.contains(ev.id)) return ev.id;
    }
    return null;
  }

  void _cancelReply() => _ctrl.cancelReply();

  void _cancelEdit() {
    _ctrl.cancelEdit();
    _editCtrl.clear();
    // REQ-CHAT-042: restore the pre-edit draft instead of discarding it —
    // "press back or swipe to exit edit mode and confirm the original
    // message text is not lost from the composer".
    _textController.text = _preEditDraft ?? '';
    _preEditDraft = null;
  }

  void _showStickerPicker() {
    // REQ-EMOJI-009: this used to be a Dialog.fullscreen, covering the
    // entire screen (including the message list) — "the sticker picker
    // opens near the bottom of the screen without covering the message
    // list" was only true for the separate emoji picker's bottom sheet.
    // A tall, scroll-controlled bottom sheet gives the sticker grid/search/
    // packs UI plenty of room while still leaving the app bar and a slice
    // of the message list visible above it, like the emoji picker does.
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (_) => FractionallySizedBox(
        heightFactor: 0.75,
        child: BCStickerManager(
          roomId: widget.roomId,
          onSend: (mxcUrl) {
            // BCStickerManager closes its own sheet right after this call; a
            // second pop here took the chat page off the stack as well.
            _ctrl.sendSticker(mxcUrl);
          },
        ),
      ),
    );
  }

  void _showProfile(String? userId) {
    if (userId == null) return;
    showModalBottomSheet(
      context: context,
      builder: (ctx) => _ProfileSheet(
        backend: _backend,
        roomId: widget.roomId,
        userId: userId,
      ),
    );
  }

  void _showRoomTopic() {
    final topic = _ctrl.roomTopic;
    if (topic == null || topic.isEmpty) return;
    showModalBottomSheet(
      context: context,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(left: 12, bottom: 4),
                child: Text(
                  L10n.of(ctx).roomSettingsTopicLabel,
                  style: Theme.of(ctx).textTheme.titleMedium,
                ),
              ),
              SelectableText(topic, style: Theme.of(ctx).textTheme.bodyLarge),
              const SizedBox(height: 8),
              ListTile(
                leading: const BCIcon(BCIcons.copy),
                title: Text(L10n.of(ctx).chatViewCopyTopic),
                onTap: () {
                  Clipboard.setData(ClipboardData(text: topic));
                  Navigator.pop(ctx);
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text(L10n.of(context).chatViewTopicCopied),
                    ),
                  );
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _reportMessage(BCEvent event) async {
    final reasonCtrl = TextEditingController();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(L10n.of(ctx).reportMessage),
        content: withSemanticsId(
          DialogIds.reportReasonField,
          TextField(
            controller: reasonCtrl,
            decoration: InputDecoration(
              hintText: L10n.of(ctx).chatViewReportReasonHint,
              border: const OutlineInputBorder(),
            ),
            maxLines: 2,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(L10n.of(ctx).cancel),
          ),
          withSemanticsId(
            DialogIds.reportConfirm,
            FilledButton(
              key: DialogKeys.reportConfirm,
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(L10n.of(ctx).report),
            ),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await _ctrl.reportMessage(event, reasonCtrl.text.trim());
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(L10n.of(context).chatViewMessageReported)),
        );
      }
    } on ReportFailed {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(L10n.of(context).chatViewReportFailed)),
        );
      }
    } catch (e) {
      if (mounted) showError(e);
    }
  }

  /// Pin or unpin a message (FC #2776). Toggles based on current state.
  Future<void> _togglePin(String eventId) async {
    try {
      final nowPinned = await _ctrl.togglePin(eventId);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              nowPinned
                  ? L10n.of(context).chatViewPinned
                  : L10n.of(context).chatViewUnpinned,
            ),
            duration: const Duration(seconds: 1),
          ),
        );
      }
    } catch (e) {
      if (mounted)
        showError(e, label: L10n.of(context).chatViewLabelFailedToUpdatePin);
    }
  }

  Future<void> _showPinnedMessages() async {
    final items = <({String id, Map<String, dynamic> data})>[];
    for (final id in _ctrl.visiblePinnedEventIds.take(10)) {
      try {
        final json = await _backend.getEvent(widget.roomId, id);
        if (json != null && json.isNotEmpty) {
          final data = jsonDecode(json) as Map<String, dynamic>;
          if (data['body'] != null && data['body'].toString().isNotEmpty) {
            items.add((id: id, data: data));
          }
        }
      } catch (e) {
        // A per-item fetch failure just drops that one message from the
        // pinned list (indistinguishable here from a genuinely empty body),
        // which could read as "it got unpinned" when it didn't — leave a
        // trace since surfacing an error per pinned item would be noisy.
        debugPrint(
          'ChatView: fetching pinned event $id in room ${widget.roomId} failed: $e',
        );
      }
    }
    if (!mounted) return;
    showModalBottomSheet(
      context: context,
      builder: (ctx) => SafeArea(
        child: items.isEmpty
            ? Padding(
                padding: const EdgeInsets.all(24),
                child: Text(L10n.of(ctx).chatViewNoPinnedMessages),
              )
            : ListView(
                shrinkWrap: true,
                children: [
                  Padding(
                    padding: const EdgeInsets.all(12),
                    child: Text(
                      L10n.of(ctx).chatViewPinnedMessagesTitle,
                      style: Theme.of(ctx).textTheme.titleMedium,
                    ),
                  ),
                  ...items.map(
                    (item) => ListTile(
                      leading: const BCIcon(BCIcons.pin, size: 18),
                      title: Text(
                        item.data['body'].toString(),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(
                        item.data['sender'].toString(),
                        style: const TextStyle(fontSize: 11),
                      ),
                      onTap: () {
                        Navigator.pop(ctx);
                        _scrollToEvent(item.id);
                      },
                      trailing: IconButton(
                        icon: const BCIcon(BCIcons.pin, size: 18),
                        tooltip: L10n.of(ctx).unpin,
                        onPressed: () {
                          Navigator.pop(ctx);
                          _togglePin(item.id);
                        },
                      ),
                    ),
                  ),
                ],
              ),
      ),
    );
  }

  /// Export the loaded timeline to a text file (FC #2537).
  Future<void> _exportChat() async {
    final buf = StringBuffer();
    final events = _ctrl.events.reversed;
    for (final ev in events) {
      if (ev.body == null || ev.body!.isEmpty) continue;
      final time = ev.timestamp != null
          ? ev.timestamp!.toIso8601String().substring(0, 16)
          : '';
      buf.writeln(chatExportLine(time, ev, AppState().nicknames, _memberNames));
    }
    try {
      final dir = await AppDirs.downloads() ?? await AppDirs.documents();
      final file = File(
        '${dir.path}/chat_${DateTime.now().millisecondsSinceEpoch}.txt',
      );
      await file.writeAsString(buf.toString());
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(L10n.of(context).chatViewExportedTo(file.path)),
          ),
        );
      }
    } catch (e) {
      if (mounted)
        showError(e, label: L10n.of(context).chatViewLabelExportFailed);
    }
  }

  /// REQ-CHAT-024 (closing this ID's remaining voice gap): the actual
  /// upload+send is now owned by `ChatController.sendVoiceMessage` — it
  /// inserts a "sending" bubble up front and resolves it to `sent` or a
  /// persistent `error`-status bubble, the same pattern `sendText`/
  /// `sendMedia` already use, instead of the previous transient-SnackBar-
  /// only failure UI (which vanished with no trace if dismissed or timed
  /// out before the user tapped Retry). See `sendVoiceMessage`'s own doc
  /// comment.
  Future<void> _toggleRecording() async {
    if (_isRecording) {
      _recordingTimer?.cancel();
      _lastRecordingDurationMs = _recordElapsed * 1000;
      setState(() {
        _isRecording = false;
        _recordElapsed = 0;
      });
      await _ctrl.sendVoiceMessage(
        _voice,
        durationMs: _lastRecordingDurationMs,
      );
      if (mounted) setState(() {});
    } else {
      await (_voiceStarting ??= _beginRecording().whenComplete(
        () => _voiceStarting = null,
      ));
    }
  }

  /// The recorder while it is being started: a held press may be let go before.
  Future<void>? _voiceStarting;

  Future<void> _endVoiceHold() async {
    await _voiceStarting;
    if (_isRecording) await _toggleRecording();
  }

  Future<void> _beginRecording() async {
    if (!_voice.isSupported) {
      showError(L10n.of(context).chatViewVoiceNotSupported);
      return;
    }
    try {
      await _voice.startRecording();
    } catch (e) {
      // No microphone/audio source, a recorder backend failure or a denied
      // permission: stay out of the recording state and tell the user.
      debugPrint('ChatView: starting voice recording failed: $e');
      if (mounted) showError(L10n.of(context).chatViewVoiceStartFailed);
      return;
    }
    if (!mounted) return;
    setState(() {
      _isRecording = true;
      _recordElapsed = 0;
    });
    _recordingTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) _recordElapsed++;
    });
  }

  void _showEmojiPicker() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: FractionallySizedBox(
          heightFactor: 0.55,
          child: BCEmojiPicker(
            onSelected: (emoji) {
              Navigator.pop(ctx);
              final pos = _textController.selection.baseOffset;
              final text = _textController.text;
              if (pos < 0 || pos > text.length) {
                _textController.text = text + emoji;
              } else {
                _textController.text =
                    text.substring(0, pos) + emoji + text.substring(pos);
                _textController.selection = TextSelection.collapsed(
                  offset: pos + emoji.length,
                );
              }
              _focusNode.requestFocus();
            },
          ),
        ),
      ),
      // REQ-EMOJI-002: onSelected already reclaims focus, but ESC
      // (emoji_picker.dart's _onGridKey calls Navigator.maybePop, not
      // onSelected) and a tap-outside dismissal skip that entirely. The
      // sheet's future resolves on *any* dismissal path, so reclaiming
      // focus here covers ESC/backdrop-dismiss too; re-requesting it after
      // the select path already did is harmless.
    ).then((_) {
      if (mounted) _focusNode.requestFocus();
    });
  }

  // REQ-CHAT-081: on Linux desktop the key events of a typed burst reach the
  // framework ahead of the text the platform input method commits for them
  // (under load the gap is long enough for Return to land first). A send that
  // runs at that moment would take only the characters committed so far, clear
  // the composer, and the late characters would then pile up as an unsent
  // remainder. Every printable key event is counted when it is seen
  // ([_unarrivedChars]); the count shrinks as text lands in the composer. A
  // send asked while characters are still on their way waits until those
  // characters (a barrier fixed at the time of the request) have arrived, so
  // the line goes out whole and once. If the text of a key never arrives (the
  // input method swallowed it), a short fallback sends what is there.
  int _unarrivedChars = 0;
  final List<int> _sendBarriers = <int>[];
  Timer? _sendBarrierTimer;
  String _lastComposerText = '';
  static const Duration _sendBarrierFallback = Duration(milliseconds: 400);

  bool _countTypedKey(KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) return false;
    if (!_focusNode.hasFocus) return false;
    final ch = event.character;
    if (ch == null || ch.isEmpty) return false;
    final unit = ch.codeUnitAt(0);
    if (unit < 0x20 || unit == 0x7f) return false;
    final kb = HardwareKeyboard.instance;
    if (kb.isControlPressed || kb.isMetaPressed) return false;
    _unarrivedChars += ch.length;
    return false; // observe only
  }

  void _noteComposerTextForSendBarrier() {
    final text = _textController.text;
    final grew = text.length - _lastComposerText.length;
    _lastComposerText = text;
    if (grew <= 0 || _unarrivedChars == 0) return;
    _unarrivedChars = grew >= _unarrivedChars ? 0 : _unarrivedChars - grew;
    for (var i = 0; i < _sendBarriers.length; i++) {
      _sendBarriers[i] -= grew;
    }
    var due = 0;
    while (_sendBarriers.isNotEmpty && _sendBarriers.first <= 0) {
      _sendBarriers.removeAt(0);
      due++;
    }
    if (_sendBarriers.isEmpty) _sendBarrierTimer?.cancel();
    for (var i = 0; i < due; i++) {
      scheduleMicrotask(() {
        if (mounted) _sendMessageNow();
      });
    }
  }

  void _flushSendBarriers() {
    final n = _sendBarriers.length;
    _sendBarriers.clear();
    _unarrivedChars = 0;
    for (var i = 0; i < n; i++) {
      if (mounted) _sendMessageNow();
    }
  }

  Future<void> _sendMessage() async {
    if (_unarrivedChars > 0) {
      _sendBarriers.add(_unarrivedChars);
      _sendBarrierTimer?.cancel();
      _sendBarrierTimer = Timer(_sendBarrierFallback, _flushSendBarriers);
      return;
    }
    await _sendMessageNow();
  }

  Future<void> _sendMessageNow() async {
    final text = _textController.text.trim();
    final pendingImage = _pendingImage;
    final pendingFiles = _pendingFiles;
    if (pendingImage == null && pendingFiles.isEmpty && text.isEmpty) return;
    _textController.clear();
    // Listed at once, all of them: they go one by one, and an account switch
    // meanwhile must wait for them or keep them.
    final removeMetadata = _removeMetadata;
    final listed = <OutgoingFile>[];
    void expectFile(
      String name,
      String mime,
      List<int> bytes, [
      String caption = '',
    ]) => listed.add(
      OutgoingFiles.expect(
        OutgoingFile(
        widget.roomId,
        name,
        mime,
        () async => prepareOutgoingBytes(
          Uint8List.fromList(bytes),
          mime,
          removeMetadata: removeMetadata,
        ),
        caption: caption,
        ),
      ),
    );
    for (final att in pendingFiles) {
      expectFile(att.filename, att.mimeType, att.bytes);
    }
    if (pendingImage != null) {
      expectFile(
        pendingImage.filename,
        pendingImage.mimeType,
        pendingImage.bytes,
        text,
      );
    }
    // REQ-MEDIA-030/042: everything staged in the multi-file bar goes out
    // first, one message per file — there's no shared caption UI for a
    // batch (unlike the single-staged-image case below), so the typed text,
    // if any, still goes out afterward as its own separate message.
    if (pendingFiles.isNotEmpty) {
      setState(() {
        _pendingFiles = [];
        _uploading = true;
        _uploadTotal = pendingFiles.length;
        _uploadDone = 0;
      });
      try {
        for (final att in pendingFiles) {
          await _sendStaged(att);
          OutgoingFiles.drop(listed.removeAt(0));
          if (mounted) setState(() => _uploadDone++);
        }
      } finally {
        if (mounted)
          setState(() {
            _uploading = false;
            _uploadTotal = null;
          });
      }
    }
    // REQ-MEDIA-014/015/033/044: a pasted/staged image is staged, not
    // auto-sent — send it now, on the same Send action as any typed text.
    // Whatever's typed in the composer becomes that image's caption
    // (REQ-MEDIA-044) rather than going out as a second, separate text
    // message right after — the composer IS the "caption field" once an
    // image is staged above it (BCPendingAttachmentBar), there just wasn't
    // previously any code actually treating the typed text that way.
    if (pendingImage != null) {
      setState(() => _pendingImage = null);
      if (mounted) setState(() => _uploading = true);
      try {
        var bytes = pendingImage.bytes;
        final mimeType = pendingImage.mimeType;
        final filename = pendingImage.filename;
        // Original bytes, EXIF kept unless "Remove metadata" is on (D7).
        bytes = await prepareOutgoingBytes(
          bytes,
          mimeType,
          removeMetadata: _removeMetadata,
        );
        await _ctrl.sendMedia(
          bytes,
          mimeType,
          filename,
          msgTypeForMime(mimeType),
          caption: text.isEmpty ? null : text,
        );
        await _archiveSent(bytes);
      } catch (e) {
        if (mounted)
          showError(e, label: L10n.of(context).chatViewLabelUploadFailed);
      } finally {
        listed.forEach(OutgoingFiles.drop);
        if (mounted) setState(() => _uploading = false);
      }
      return;
    }
    if (text.isEmpty) return;
    if (text.startsWith('/') && await _handleSlashCommand(text)) {
      return;
    }
    _history.add(text);
    if (_history.length > 100) _history.removeAt(0);
    _historyIndex = _history.length;
    await _ctrl.sendText(text);
    final sendError = _ctrl.composerSendError;
    if (sendError != null) {
      _ctrl.composerSendError = null;
      if (mounted) {
        showError(sendError, label: L10n.of(context).chatViewNotSentTapToRetry);
      }
      return;
    }
    // REQ-CHAT-045 (#2945): an `@token` that looked like a mention attempt
    // but matched no room member is otherwise silently dropped from
    // `m.mentions` with no feedback at all — report it instead, once the
    // send itself has already gone out (this never blocks or delays
    // sending). Takes priority over the plain "Message sent" toast below
    // since it's actionable information, not just a confirmation.
    final unmatched = mounted
        ? await _ctrl.unmatchedMentions(text)
        : const <String>[];
    if (mounted && unmatched.isNotEmpty) {
      final list = unmatched.map((t) => '@$t').join(', ');
      final l10n = L10n.of(context);
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(
              unmatched.length == 1
                  ? l10n.chatViewUnmatchedMention(list)
                  : l10n.chatViewUnmatchedMentions(list),
            ),
            duration: const Duration(seconds: 4),
          ),
        );
    } else if (mounted &&
        _ctrl.filteredEvents.isNotEmpty &&
        _ctrl.filteredEvents.first.status == BCEventStatus.sent) {
      ChatViewSentToast.show(context);
    }
    _editCtrl.clear();
    // Scroll to the newest message after sending.
    if (_scrollController.hasClients) {
      _scrollController.animateTo(
        0,
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOut,
      );
    }
  }

  /// REQ-CHAT-047: pick a future date/time and queue the currently-typed
  /// message to auto-send then instead of now. See ScheduledSendUseCase for
  /// the local-only scheduling this relies on (fires while this app process
  /// is alive; not a server-side/push-triggered schedule).
  Future<void> _showScheduleSendSheet() async {
    final text = _textController.text.trim();
    if (text.isEmpty) return;
    // Whose message it is is settled before the pickers are shown.
    final account = _backend.userId;
    final now = DateTime.now();
    final date = await showDatePicker(
      context: context,
      initialDate: now,
      firstDate: now,
      lastDate: now.add(const Duration(days: 365)),
      helpText: L10n.of(context).chatViewSendLaterPickDate,
    );
    if (date == null || !mounted) return;
    final soon = now.add(const Duration(minutes: 5));
    final time = await showTimePicker(
      context: context,
      initialTime: soon.day == now.day
          ? TimeOfDay.fromDateTime(soon)
          : const TimeOfDay(hour: 23, minute: 59),
      helpText: L10n.of(context).chatViewSendLaterPickTime,
    );
    if (time == null || !mounted) return;
    final sendAt = DateTime(
      date.year,
      date.month,
      date.day,
      time.hour,
      time.minute,
    );
    if (sendAt.isBefore(DateTime.now())) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(L10n.of(context).chatViewPickFutureTime)),
        );
      }
      return;
    }
    try {
      await AppState().scheduledSend.schedule(
        widget.roomId,
        text,
        sendAt,
        account: account,
      );
    } on RecordsUnavailableException {
      // Not queued: the text stays in the field.
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(L10n.of(context).chatViewScheduleNotSaved)),
        );
      }
      return;
    }
    if (!mounted) return;
    _textController.clear();
    setState(() {});
    ChatViewSentToast.show(
      context,
      text: L10n.of(
        context,
      ).chatViewMessageWillSend(_fmtScheduleTime(context, sendAt)),
      duration: const Duration(seconds: 3),
    );
  }

  String _fmtScheduleTime(BuildContext context, DateTime dt) {
    final now = DateTime.now();
    final sameDay =
        dt.year == now.year && dt.month == now.month && dt.day == now.day;
    final h = dt.hour.toString().padLeft(2, '0');
    final m = dt.minute.toString().padLeft(2, '0');
    final l10n = L10n.of(context);
    return sameDay
        ? l10n.chatViewScheduleAt('$h:$m')
        : l10n.chatViewScheduleOn('${dt.day}/${dt.month}', '$h:$m');
  }

  /// REQ-CHAT-047: lists every message currently scheduled for this room,
  /// each with its own Cancel — the previous affordance could only ever
  /// cancel the single most-recently-scheduled entry, not an arbitrary one
  /// out of several.
  Future<void> _showScheduledSendList() async {
    await showModalBottomSheet(
      context: context,
      builder: (sheetContext) => AnimatedBuilder(
        animation: AppState().scheduledSend,
        builder: (context, _) {
          final scheduled = AppState().scheduledSend.forRoom(widget.roomId);
          final unavailable = AppState().scheduledSend.unavailable;
          return SafeArea(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                  child: Text(
                    L10n.of(context).chatViewScheduledMessagesTitle,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
                for (final account in unavailable)
                  withSemanticsId(
                    ChatIds.scheduledUnavailable,
                    ListTile(
                      leading: const BCIcon(BCIcons.lock),
                      title: Text(
                        account.isEmpty
                            ? L10n.of(context).chatViewScheduledUnavailable
                            : L10n.of(
                                context,
                              ).chatViewScheduledUnavailableOf(account),
                        key: ChatKeys.scheduledUnavailable(account),
                      ),
                    ),
                  ),
                if (scheduled.isEmpty && unavailable.isEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                    child: withSemanticsId(
                      ChatIds.scheduledEmpty,
                      Text(
                        L10n.of(context).chatViewNoScheduledMessages,
                        key: ChatKeys.scheduledEmpty,
                      ),
                    ),
                  )
                else if (scheduled.isNotEmpty)
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 320),
                    key: ChatKeys.scheduledList,
                    child: Semantics(identifier: ChatIds.scheduledList, explicitChildNodes: true, child: ListView(
                      shrinkWrap: true,
                      children: [
                        for (final m in scheduled)
                          Semantics(identifier: ChatIds.scheduledRow, explicitChildNodes: true, child: ListTile(
                            key: ChatKeys.scheduledRow(m.id),
                            leading: const Icon(Icons.schedule_send_outlined),
                            title: Text(
                              m.text,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            subtitle: _scheduledStatus(context, m),
                            trailing: withSemanticsId(ChatIds.scheduledCancel, IconButton(
                              key: ChatKeys.scheduledCancel(m.id),
                              icon: const BCIcon(BCIcons.x),
                              tooltip: L10n.of(
                                context,
                              ).chatViewCancelScheduledTooltip,
                              onPressed: () =>
                                  AppState().scheduledSend.cancel(m.id),
                            )),
                          )),
                      ],
                    )),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }

  /// When it goes, or what it waits for: another account, or the person's
  /// word on whose it is.
  Widget _scheduledStatus(BuildContext context, ScheduledMessage m) {
    final l10n = L10n.of(context);
    final queue = AppState().scheduledSend;
    final at = _fmtScheduleTime(
      context,
      DateTime.fromMillisecondsSinceEpoch(m.sendAtMs),
    );
    final account = m.account;
    final failure = m.failure;
    if (failure != null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(l10n.chatViewScheduledFailed(failure, at)),
          TextButton(
            onPressed: () => queue.retry(m.id),
            child: Text(l10n.retry),
          ),
        ],
      );
    }
    if (account == null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(l10n.chatViewScheduledNoAccount(at)),
          TextButton(
            onPressed: () => queue.sendFromOpenAccount(m.id),
            child: Text(l10n.chatViewScheduledSendFromThis),
          ),
        ],
      );
    }
    return Text(
      queue.sendsNow(m)
          ? l10n.chatViewSendsAt(at)
          : l10n.chatViewScheduledWaitsFor(account, at),
    );
  }

  /// Navigate the send history: [older] is Ctrl+Up, otherwise Ctrl+Down.
  /// `_historyIndex == _history.length` means the live (empty) draft.
  void _recallHistory({required bool older}) {
    if (_history.isEmpty) return;
    final next = _historyIndex + (older ? -1 : 1);
    if (next < 0 || next > _history.length) return;
    _historyIndex = next;
    if (_historyIndex == _history.length) {
      _textController.clear();
    } else {
      _textController.text = _history[_historyIndex];
      _textController.selection = TextSelection.collapsed(
        offset: _textController.text.length,
      );
    }
  }

  Future<void> _forwardEvent(BCEvent event) async {
    final rooms = _backend.roomsToPostInCoreOrder
        .where((r) => r.id != widget.roomId)
        .toList();
    if (rooms.isEmpty) {
      showError(L10n.of(context).chatViewNoOtherRoomsToForward);
      return;
    }
    final room = await showDialog<BCRoom>(
      context: context,
      builder: (ctx) => _ForwardRoomPicker(rooms: rooms),
    );
    if (room == null) return;
    // REQ-FIND-014: picking a row used to forward immediately with only a
    // post-hoc toast — a single mis-tap in the list had no way back. Ask
    // for an explicit, cancellable confirmation naming the destination
    // before anything actually sends.
    if (!mounted) return;
    final l10n = L10n.of(context);
    final confirmed = await confirmDialog(
      context,
      title: l10n.chatViewForwardMessageTitle,
      message: l10n.chatViewForwardMessageBody(room.displayName),
      confirmLabel: l10n.forward,
    );
    if (!confirmed) return;
    try {
      await _ctrl.forwardMessage(event, room.id);
      if (mounted) showError(l10n.chatViewForwardedTo(room.displayName));
    } catch (e) {
      showError(e);
    }
  }

  Future<void> _translateEvent(BCEvent event) async {
    final text = event.body;
    if (text == null || text.isEmpty) return;
    final b = _backend;
    final backend = b.isInitialized ? b.backend : null;
    final translator = Translator(
      fetch: backend is RustSdkBackend ? backend.agentHttp : null,
    );
    String translated;
    try {
      translated = await translator.translate(text);
    } catch (e) {
      // Translator.translate() used to swallow every failure and return
      // `text` unchanged, which this method then read as "already in the
      // target language" and stayed silent — a failed translate tap looked
      // exactly like a no-op. Now it throws, so a real failure gets a real
      // message instead of quiet nothing.
      if (mounted)
        showError(e, label: L10n.of(context).chatViewTranslateFailedMessage);
      return;
    }
    if (mounted && translated != text) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          duration: const Duration(seconds: 5),
          content: Text(translated),
          action: SnackBarAction(label: L10n.of(context).ok, onPressed: () {}),
        ),
      );
    }
  }

  /// "Delete for me": confirm, then hide the message on this device only.
  Future<void> _hideForMe(BCEvent event) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(L10n.of(ctx).chatViewHideForMeTitle),
        content: Text(L10n.of(ctx).chatViewHideForMeBody),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(L10n.of(ctx).cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(L10n.of(ctx).chatViewHideForMeAction),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await _ctrl.hideForMe(event);
  }

  Future<void> _deleteMessage(BCEvent event) async {
    final reasonCtrl = TextEditingController();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(L10n.of(ctx).chatViewDeleteMessageTitle),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(L10n.of(ctx).chatViewDeleteMessageBody),
            const SizedBox(height: 12),
            TextField(
              controller: reasonCtrl,
              decoration: InputDecoration(
                hintText: L10n.of(ctx).chatViewReportReasonHint,
                border: const OutlineInputBorder(),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(L10n.of(ctx).cancel),
          ),
          withSemanticsId(
            ChatIds.chatDeleteConfirm,
            FilledButton(
              key: ChatKeys.chatDeleteConfirm,
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(L10n.of(ctx).delete),
            ),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    final ok = await _ctrl.deleteMessage(
      event,
      reason: reasonCtrl.text.trim().isEmpty ? null : reasonCtrl.text.trim(),
    );
    // REQ-MOD-003: deleting another member's message now reaches here too
    // (see BCMessageBubble.canRedactOthers) — the homeserver, not this
    // client, is the real permission check, and `false` means it said no
    // (most commonly: insufficient power level to redact someone else's
    // event). That must be visible, not silently swallowed.
    if (!ok && mounted) {
      showError(
        L10n.of(context).chatViewNoPermissionToDelete,
        label: L10n.of(context).chatViewLabelDeleteFailed,
      );
    }
  }

  /// Wrap the composer with a quiet focus indicator (one 1dp line under the
  /// row while focused); see [ComposerFocusRing].
  Widget _withComposerFocusRing(Widget child) =>
      ComposerFocusRing(focusNode: _focusNode, child: child);

  /// REQ-CHAT-052: power-user/developer dialog to send a well-formed custom
  /// Matrix *state* event to this room — event type, state key (empty is
  /// valid) and a JSON content object, validated before it's sent via
  /// `BareChatBackend.sendStateEvent`.
  /// REQ-CHAT-055: "Create a new poll ... with multiple answer options" —
  /// previously there was no UI entry point for this at all (only voting on
  /// an existing poll was implemented). A question field plus a dynamically
  /// growable list of answer fields (2 minimum, matching "multiple answer
  /// options"), each removable once there are more than 2.
  Future<void> _showCreatePollDialog() async {
    final questionCtrl = TextEditingController();
    final answerCtrls = [TextEditingController(), TextEditingController()];
    String? error;
    await showDialog<void>(
      context: context,
      builder: (dialogCtx) => StatefulBuilder(
        builder: (dialogCtx, setDialogState) {
          final l10n = L10n.of(dialogCtx);
          return AlertDialog(
            title: Text(l10n.chatViewCreatePollTitle),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TextField(
                    controller: questionCtrl,
                    decoration: InputDecoration(
                      labelText: l10n.chatViewQuestionLabel,
                    ),
                    autofocus: true,
                  ),
                  const SizedBox(height: 12),
                  for (var i = 0; i < answerCtrls.length; i++)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: answerCtrls[i],
                              decoration: InputDecoration(
                                labelText: l10n.chatViewAnswerLabel(i + 1),
                              ),
                            ),
                          ),
                          if (answerCtrls.length > 2)
                            IconButton(
                              icon: const BCIcon(BCIcons.minusCircle),
                              tooltip: l10n.chatViewRemoveAnswerTooltip,
                              onPressed: () =>
                                  setDialogState(() => answerCtrls.removeAt(i)),
                            ),
                        ],
                      ),
                    ),
                  TextButton.icon(
                    icon: const BCIcon(BCIcons.plus),
                    label: Text(l10n.chatViewAddAnswer),
                    onPressed: () => setDialogState(
                      () => answerCtrls.add(TextEditingController()),
                    ),
                  ),
                  if (error != null) ...[
                    const SizedBox(height: 8),
                    Text(
                      error!,
                      style: TextStyle(
                        color: Theme.of(dialogCtx).colorScheme.error,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogCtx),
                child: Text(l10n.cancel),
              ),
              FilledButton(
                onPressed: () async {
                  final question = questionCtrl.text.trim();
                  final answers = answerCtrls
                      .map((c) => c.text.trim())
                      .where((a) => a.isNotEmpty)
                      .toList();
                  if (question.isEmpty) {
                    setDialogState(() => error = l10n.chatViewQuestionRequired);
                    return;
                  }
                  if (answers.length < 2) {
                    setDialogState(
                      () => error = l10n.chatViewAddAtLeast2Answers,
                    );
                    return;
                  }
                  Navigator.pop(dialogCtx);
                  try {
                    await _ctrl.createPoll(question, answers);
                    if (mounted) setState(() {});
                  } catch (e) {
                    if (mounted)
                      showError(
                        e,
                        label: L10n.of(context).chatViewLabelFailedToCreatePoll,
                      );
                  }
                },
                child: Text(l10n.create),
              ),
            ],
          );
        },
      ),
    );
  }

  Future<void> _showSendCustomStateEventDialog() async {
    final typeCtrl = TextEditingController();
    final keyCtrl = TextEditingController();
    final contentCtrl = TextEditingController(text: '{}');
    String? error;
    await showDialog<void>(
      context: context,
      builder: (dialogCtx) => StatefulBuilder(
        builder: (dialogCtx, setDialogState) {
          final l10n = L10n.of(dialogCtx);
          return AlertDialog(
            title: Text(l10n.chatViewSendCustomStateEventTitle),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    l10n.chatViewCustomStateEventDesc,
                    style: const TextStyle(fontSize: 12),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: typeCtrl,
                    decoration: InputDecoration(
                      labelText: l10n.chatViewEventTypeLabel,
                      hintText: 'e.g. com.example.custom',
                    ),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: keyCtrl,
                    decoration: InputDecoration(
                      labelText: l10n.chatViewStateKeyLabel,
                    ),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: contentCtrl,
                    maxLines: 5,
                    style: const TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 13,
                    ),
                    decoration: InputDecoration(
                      labelText: l10n.chatViewContentJsonLabel,
                    ),
                  ),
                  if (error != null) ...[
                    const SizedBox(height: 8),
                    Text(
                      error!,
                      style: TextStyle(
                        color: Theme.of(dialogCtx).colorScheme.error,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogCtx),
                child: Text(l10n.cancel),
              ),
              FilledButton(
                onPressed: () async {
                  final eventType = typeCtrl.text.trim();
                  if (eventType.isEmpty) {
                    setDialogState(
                      () => error = l10n.chatViewEventTypeRequired,
                    );
                    return;
                  }
                  Map<String, dynamic> content;
                  try {
                    final decoded = jsonDecode(contentCtrl.text);
                    if (decoded is! Map<String, dynamic>) {
                      setDialogState(
                        () => error = l10n.chatViewContentMustBeJsonObject,
                      );
                      return;
                    }
                    content = decoded;
                  } catch (e) {
                    setDialogState(
                      () => error = l10n.chatViewInvalidJson('$e'),
                    );
                    return;
                  }
                  Navigator.pop(dialogCtx);
                  try {
                    await _backend.sendStateEvent(
                      widget.roomId,
                      eventType,
                      keyCtrl.text.trim(),
                      jsonEncode(content),
                    );
                    if (mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(
                            L10n.of(context).chatViewCustomStateEventSent,
                          ),
                        ),
                      );
                    }
                  } catch (e) {
                    if (mounted)
                      showError(
                        e,
                        label: L10n.of(
                          context,
                        ).chatViewLabelFailedToSendStateEvent,
                      );
                  }
                },
                child: Text(l10n.send),
              ),
            ],
          );
        },
      ),
    );
  }

  /// Modal list of the chat's keyboard shortcuts, opened with Ctrl+Shift+? (or
  /// Ctrl+/). Mirrors the live bindings in [build]'s onKeyEvent handler — keep
  /// the two in sync when adding shortcuts.
  void _showShortcutHelp() {
    final l10n = L10n.of(context);
    final rows = <(String, String)>[
      ('Ctrl+F', l10n.chatViewShortcutSearchChat),
      ('Ctrl+Shift+F', l10n.chatViewShortcutCopyPermalink),
      ('Ctrl+G', l10n.chatViewShortcutFirstUnread),
      ('Ctrl+Shift+G', l10n.chatViewShortcutNextUnread),
      ('Ctrl+Alt+Shift+G', l10n.chatViewShortcutPreviousUnread),
      ('Ctrl+T', l10n.chatViewShortcutFirstMessageToday),
      ('Ctrl+End', l10n.chatViewShortcutNewestMessage),
      ('Ctrl+Shift+End', l10n.chatViewShortcutSelectNewestMessage),
      ('Ctrl+Home', l10n.chatViewShortcutOldestMessage),
      ('Ctrl+J', l10n.chatViewShortcutNextMention),
      ('Ctrl+Shift+J', l10n.chatViewShortcutPreviousMention),
      ('Ctrl+Shift+D', l10n.chatViewShortcutMyLastMessage),
      ('Ctrl+Shift+Y', l10n.chatViewShortcutMostActiveSender),
      ('Ctrl+PgUp / Ctrl+PgDn', l10n.chatViewShortcutDayDivider),
      ('Ctrl+Shift+PgUp', l10n.chatViewShortcutPreviousMedia),
      ('Ctrl+Shift+PgDn', l10n.chatViewShortcutNextMedia),
      ('Ctrl+Shift+O', l10n.chatViewShortcutNewestRoom),
      ('Ctrl+Alt+Left / Ctrl+Alt+Right', l10n.chatViewShortcutAdjacentRoom),
      ('Ctrl+Shift+L', l10n.chatViewShortcutRejoinLeftRoom),
      ('Ctrl+Shift+H', l10n.chatViewShortcutBackToRooms),
      ('Ctrl+H', l10n.chatViewShortcutToggleHeader),
      ('Ctrl+Shift+P', l10n.chatViewPinnedMessagesTitle),
      ('Ctrl+P', l10n.roomSettingsTitle),
      ('Ctrl+E', l10n.chatViewShortcutToggleSelection),
      ('Ctrl+Shift+A', l10n.chatViewShortcutSelectAll),
      ('Ctrl+C', l10n.chatViewShortcutCopySelected),
      ('Ctrl+Shift+V', l10n.chatViewShortcutCopyEventJson),
      ('Ctrl+Shift+E', l10n.chatViewShortcutExportChat),
      ('Ctrl+Alt+R', l10n.chatViewShortcutReplyNewest),
      ('Ctrl+Shift+S', l10n.chatViewShortcutSendDraft),
      ('Ctrl+Space', l10n.chatViewShortcutSendDraft),
      ('Ctrl+Shift+M', l10n.chatViewShortcutMuteRoom),
      ('Ctrl+Alt+M', l10n.chatViewShortcutMarkUnread),
      ('Ctrl+Alt+N', l10n.chatViewShortcutMarkUnread),
      ('Ctrl+Shift+R', l10n.chatViewShortcutMarkRead),
      ('Ctrl+Shift+C', l10n.chatViewShortcutCopyRoomName),
      ('Ctrl+I', l10n.chatViewShortcutCopyRoomId),
      ('Ctrl+Shift+I', l10n.chatViewShortcutItalic),
      ('Ctrl+B', l10n.chatViewShortcutBold),
      ('Ctrl+U', l10n.chatViewShortcutUnderline),
      ('Ctrl+K', l10n.chatViewShortcutSlashCommand),
      ('Ctrl+L', l10n.chatViewShortcutFocusComposer),
      ('Ctrl+Up / Ctrl+Down', l10n.chatViewShortcutMessageHistory),
      ('Ctrl+Shift+?', l10n.chatViewShortcutThisHelp),
    ];
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: FractionallySizedBox(
          heightFactor: 0.75,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  l10n.chatViewShortcutsTitle,
                  style: Theme.of(ctx).textTheme.titleMedium,
                ),
                const SizedBox(height: 12),
                Expanded(
                  child: ListView(
                    children: [
                      for (final row in rows)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 3),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              SizedBox(
                                width: 190,
                                child: Text(
                                  row.$1,
                                  style: const TextStyle(
                                    fontFamily: 'monospace',
                                    fontWeight: FontWeight.w600,
                                    fontSize: 12,
                                  ),
                                ),
                              ),
                              Expanded(
                                child: Text(
                                  row.$2,
                                  style: TextStyle(
                                    fontSize: 13,
                                    color: Theme.of(
                                      ctx,
                                    ).colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      Padding(
                        padding: const EdgeInsets.only(top: 10),
                        child: Text(
                          l10n.chatViewSwipeBetweenRooms,
                          style: TextStyle(
                            fontSize: 12,
                            fontStyle: FontStyle.italic,
                            color: Theme.of(ctx).colorScheme.onSurfaceVariant,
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
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // The session can end underneath an open room: logout drops the backend
    // handle, and a logout whose at-rest key could not be dropped (no secret
    // service on the machine) leaves it dropped for the rest of the run. This
    // room then has nothing left to render against, which used to be a hard
    // null check on `BareChatBackend().backend` and a red screen. Say what
    // happened and let the user go back to the room list instead.
    if (!BareChatBackend().isInitialized) {
      return Scaffold(
        appBar: AppBar(title: Text(widget.roomId)),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Text(
              L10n.of(context).loginErrorSessionExpired,
              textAlign: TextAlign.center,
            ),
          ),
        ),
      );
    }
    final theme = Theme.of(context);
    final l10n = L10n.of(context);
    final reactions = _ctrl.groupedReactions();
    final events = _ctrl.filteredEvents;
    final c = _ctrl;
    // REQ-CHAT-058: real m.thread groups — the same relation
    // `_threadReplyCount` above counts for the subtitle — computed once per
    // build, not per row, since it scans every loaded event.
    final threadGroups = _ctrl.groupedThreadReplies();
    final showTs = AppState().boolOf(SettingKeys.showTimestamps);
    final readReceipts = AppState().boolOf(SettingKeys.sendReadReceipts);
    // T0.2 seam-1 fix: was reading a global, never-declared 'mentionsOnly'
    // settings-style key (see the matching write fix below) instead of the
    // real per-room state that room_settings.dart and chat_list.dart's own
    // "mentions only" toggles already read/write via isMentionsOnly/
    // setMentionsOnly — a room's overflow-menu checkmark was showing a
    // value nothing else in the app ever consulted for filtering
    // (AppState.shouldNotify gates on isMentionsOnly(roomId), never on the
    // global flag).
    final mentionsOnly = AppState().isMentionsOnly(widget.roomId);
    final compactMode = AppState().boolOf(SettingKeys.compactMode);
    final bg = AppState().doubleOf(SettingKeys.chatBackground).toInt();
    final bgColor = bg == 0 ? null : Color(bg);
    // REQ-MEDIA-012 (FC #783/#282): a custom wallpaper image, when set, wins
    // over the plain color tint above — checked for existence every build
    // (cheap, local `stat`) so a wallpaper file removed outside the app
    // (e.g. storage cleanup) falls back to the tint instead of erroring.
    final wallpaperPath = AppState().wallpaperPath;
    final wallpaperFile = wallpaperPath != null ? File(wallpaperPath) : null;
    final hasWallpaper = wallpaperFile != null && wallpaperFile.existsSync();
    final matchEvents = c.searchQuery.isNotEmpty
        ? filterSearchResults(c.events, c.searchQuery)
        : const <BCEvent>[];
    final media = _mediaCounts;
    final mediaTotal =
        media['m.image']! +
        media['m.file']! +
        media['m.audio']! +
        media['m.video']!;
    // Read above the Scaffold below: it strips the inset it consumed from
    // its body's MediaQuery, so the composer wrapper inside the body could
    // never see the keyboard from there.
    final keyboardInset = MediaQuery.viewInsetsOf(context).bottom;
    final screenHeight = MediaQuery.sizeOf(context).height;
    // REQ-FIND-005 (#57): "Tab moves focus between search results" — the
    // only pre-existing Tab handler in the app was the composer's mention/
    // emoji-autocomplete popup, a different feature entirely; this search
    // field fell through to Flutter's default focus traversal instead.
    // Tab now cycles to the next match (Shift+Tab to the previous one),
    // the same jump used by Enter/the up-down arrow buttons next to the
    // match counter — only when there's a match to jump to, so an empty
    // search still tabs away normally.
    final searchField = Focus(
      // REQ-PLAT-056: same reasoning as chat_input.dart's composer
      // `Focus(includeSemantics: false, ...)` wrapper — this `Focus` exists
      // only to intercept Tab/Shift+Tab ahead of the search TextField
      // below (which already owns `_searchFocusNode` and its own real
      // semantics); left at the default, it added a second, redundant
      // focusable semantics node stacked directly above the field's own.
      includeSemantics: false,
      onKeyEvent: (node, event) {
        final action = searchTabAction(
          isTabKeyDown:
              event is KeyDownEvent &&
              event.logicalKey == LogicalKeyboardKey.tab,
          hasMatches: matchEvents.isNotEmpty,
          shiftPressed: HardwareKeyboard.instance.isShiftPressed,
        );
        switch (action) {
          case SearchTabAction.ignore:
            return KeyEventResult.ignored;
          case SearchTabAction.next:
            _jumpToNextSearchMatch();
            return KeyEventResult.handled;
          case SearchTabAction.previous:
            _jumpToPreviousSearchMatch();
            return KeyEventResult.handled;
        }
      },
      child: TextField(
        controller: _searchCtrl,
        focusNode: _searchFocusNode,
        decoration: InputDecoration(
          hintText: l10n.chatViewSearchMessagesHint,
          prefixIcon: Tooltip(
            message: l10n.chatViewSearchThisChatTooltip,
            child: const BCIcon(BCIcons.search, size: 20),
          ),
          helperText: l10n.chatViewSearchHelperText,
          helperStyle: TextStyle(
            fontSize: 11,
            color: theme.colorScheme.onSurfaceVariant,
          ),
          isDense: true,
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(20)),
          suffixIcon: c.searchQuery.isNotEmpty
              ? Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        icon: const BCIcon(BCIcons.x, size: 18),
                        tooltip: l10n.clearSearch,
                        onPressed: () {
                          setState(() {
                            _searchCtrl.clear();
                            c.setSearch('');
                          });
                        },
                      ),
                      Tooltip(
                        message: matchEvents.isEmpty
                            ? l10n.chatViewNoMatches
                            : l10n.chatViewSearchingMatchOf(
                                _searchMatchIndex + 1,
                                matchEvents.length,
                              ),
                        child: Text(
                          matchEvents.isEmpty
                              ? l10n.chatViewNoMatches
                              : l10n.chatViewMatchOfCompact(
                                  _searchMatchIndex + 1,
                                  matchEvents.length,
                                ),
                          style: TextStyle(
                            fontSize: 12,
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                      IconButton(
                        icon: const BCIcon(BCIcons.chevU, size: 20),
                        tooltip: l10n.chatViewPreviousMatchTooltip,
                        visualDensity: VisualDensity.compact,
                        onPressed: matchEvents.isEmpty
                            ? null
                            : _jumpToPreviousSearchMatch,
                      ),
                      IconButton(
                        icon: const BCIcon(BCIcons.chevD, size: 20),
                        tooltip: l10n.chatViewNextMatchTooltip,
                        visualDensity: VisualDensity.compact,
                        onPressed: matchEvents.isEmpty
                            ? null
                            : _jumpToNextSearchMatch,
                      ),
                    ],
                  ),
                )
              : null,
        ),
        onChanged: (v) {
          _searchMatchIndex = 0;
          c.setSearch(v);
        },
        onSubmitted: (_) => _jumpToNextSearchMatch(),
      ),
    );
    // FC #2931: composer hint. BCInputBar hardcodes 'Message...'; wrap it in a
    // Tooltip when replying since a BCReplyBar already sits above the input.
    final composer = BCInputBar(
      controller: _textController,
      focusNode: _focusNode,
      onSend: _sendMessage,
      onPickMedia: _pickAndSendMedia,
      onEmoji: _showEmojiPicker,
      onVoice: _toggleRecording,
      onVoiceHoldEnd: _endVoiceHold,
      isRecording: _isRecording,
      preparingFiles: _preparing.visible,
      onSticker: _showStickerPicker,
      onPasteImage: _pasteImageFromClipboard,
      hasPendingAttachment: _pendingImage != null || _pendingFiles.isNotEmpty,
      captionableAttachment: _pendingImage != null,
      onScheduleSend: _showScheduleSendSheet,
      selfDestructTimer: c.selfDestructTimer,
      onSelfDestructTimerChanged: c.setSelfDestructTimer,
    );

    // ux-finding: the AppBar's custom `leading` Row carries three controls
    // (back, spaces-jump REQ-ROOM-010, room avatar) ~132dp at the default
    // chatAvatarSize — AppBar clamps its leading slot to `leadingWidth`
    // (default 56) with TIGHT constraints, so that row overflowed ~76-84px
    // there (the "known, accepted" overflow the chat_view_* tests drained —
    // accepted no longer). Size the slot for what it actually holds; the
    // same arithmetic feeds the narrow-layout actions tray budget below.
    // The room name is measured with the style it is drawn in; the slot grows to
    // fit it, capped so the actions keep their room.
    final roomHeaderNamePainter = TextPainter(
      text: TextSpan(
        text: c.roomName ?? widget.roomId,
        style: (Theme.of(context).textTheme.bodyMedium ?? const TextStyle())
            .merge(const TextStyle(fontWeight: FontWeight.w600)),
      ),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    )..layout();
    final roomHeaderNameWidth = (roomHeaderNamePainter.width + 12).clamp(
      48.0,
      MediaQuery.sizeOf(context).width * 0.4,
    );
    roomHeaderNamePainter.dispose();
    // The leading slot holds back + avatar; the name moved into the title.
    // Beside the chat list there is nothing to go back to: the leading slot
    // is the avatar alone and the bar is the reference's 64.
    final wideHeader = FluffyThemes.isColumnMode(context);
    final headerHeight = wideHeader ? _wideHeaderHeight : null;
    final roomHeaderLeadingWidth = wideHeader ? 48.0 + 16.0 : 48.0 + 48.0;
    // ux-finding: below this viewport width the room-header actions move
    // into a horizontally-scrollable tray (see the actions: site below).
    final roomHeaderNarrow = MediaQuery.sizeOf(context).width < 600;
    final roomHeaderRawBudget =
        MediaQuery.sizeOf(context).width -
        roomHeaderLeadingWidth -
        roomHeaderNameWidth -
        120;
    // Three 48dp actions (search, select, room options) always fit: a
    // narrower tray scrolls the room-options menu out of a mouse's reach.
    final roomHeaderActionsBudget = roomHeaderRawBudget < 144.0
        ? 144.0
        : roomHeaderRawBudget;
    // The AppBar's `actions:` widgets, extracted verbatim so the narrow
    // layout can wrap the same list in a scrollable tray (actions: site
    // below) without duplicating it.
    final roomHeaderActions = <Widget>[
      // A2: selection mode is a TOOLBAR, not the room header with
      // extra buttons on it. Before this, entering selection left every
      // room action in place and stacked the selection actions on top —
      // which is the twenty-icon header the audit measured. The room
      // actions step aside for the duration and come back when it ends.
      if (c.selectionMode)
        IconButton(
          icon: const Icon(Icons.select_all_outlined),
          tooltip: l10n.chatViewShortcutSelectAll,
          onPressed: _selectAll,
        ),
      if (c.selectionMode && c.selected.isNotEmpty)
        IconButton(
          icon: const BCIcon(BCIcons.copy),
          tooltip: l10n.chatViewCopySelectedTextTooltip,
          onPressed: _copySelectedMessages,
        ),
      if (c.selectionMode && c.selected.isNotEmpty)
        IconButton(
          icon: const BCIcon(BCIcons.hash),
          tooltip: l10n.chatViewCopyIdTooltip,
          onPressed: () async {
            final ev = c.events
                .where((e) => c.selected.contains(e.id))
                .firstOrNull;
            if (ev == null) return;
            final messenger = ScaffoldMessenger.of(context);
            await Clipboard.setData(ClipboardData(text: ev.id));
            messenger.showSnackBar(
              SnackBar(content: Text(l10n.chatViewEventIdCopied)),
            );
          },
        ),
      if (c.selectionMode && c.selected.isNotEmpty)
        IconButton(
          icon: const BCIcon(BCIcons.user),
          tooltip: l10n.chatViewCopySenderTooltip,
          onPressed: () async {
            final ev = c.events
                .where((e) => c.selected.contains(e.id))
                .firstOrNull;
            if (ev == null || ev.senderId == null) return;
            final messenger = ScaffoldMessenger.of(context);
            await Clipboard.setData(ClipboardData(text: ev.senderId!));
            messenger.showSnackBar(
              SnackBar(content: Text(l10n.chatViewUserCopied)),
            );
          },
        ),
      if (c.selectionMode && c.selected.isNotEmpty)
        IconButton(
          icon: const BCIcon(BCIcons.at),
          tooltip: l10n.chatViewCopySenderMentionTooltip,
          onPressed: () async {
            final ev = c.events
                .where((e) => c.selected.contains(e.id))
                .firstOrNull;
            if (ev == null || ev.senderId == null) return;
            final messenger = ScaffoldMessenger.of(context);
            await Clipboard.setData(ClipboardData(text: '@${ev.senderId}'));
            messenger.showSnackBar(
              SnackBar(content: Text(l10n.chatViewMentionCopied)),
            );
          },
        ),
      if (c.selectionMode && c.selected.isNotEmpty)
        IconButton(
          icon: const BCIcon(BCIcons.link),
          tooltip: l10n.chatViewCopyLinkTooltip,
          onPressed: () async {
            final eventId = _firstSelectedEventId;
            if (eventId == null) return;
            final messenger = ScaffoldMessenger.of(context);
            await Clipboard.setData(
              ClipboardData(text: permalinkFor(widget.roomId, eventId)),
            );
            messenger.showSnackBar(
              SnackBar(content: Text(l10n.chatViewPermalinkCopied)),
            );
          },
        ),
      if (c.selectionMode && c.selected.isNotEmpty)
        IconButton(
          icon: const BCIcon(BCIcons.quote),
          tooltip: l10n.chatViewQuoteSelectedTooltip,
          onPressed: () {
            final ev = c.events
                .where((e) => c.selected.contains(e.id))
                .firstOrNull;
            if (ev == null) return;
            c.startReply(ev);
            _focusNode.requestFocus();
            ScaffoldMessenger.of(
              context,
            ).showSnackBar(SnackBar(content: Text(l10n.chatViewQuoteSet)));
          },
        ),
      if (c.selectionMode && c.selected.isNotEmpty)
        IconButton(
          constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
          icon: const BCIcon(BCIcons.forward),
          tooltip: l10n.chatViewForwardSelectedTooltip,
          onPressed: () async {
            final messenger = ScaffoldMessenger.of(context);
            final rooms = _backend.roomsToPostInCoreOrder
                .where((r) => r.id != widget.roomId)
                .toList();
            if (rooms.isEmpty) {
              showError(l10n.chatViewNoOtherRoomsToForward);
              return;
            }
            final room = await showDialog<BCRoom>(
              context: context,
              builder: (ctx) => _ForwardRoomPicker(rooms: rooms),
            );
            if (room == null) return;
            // REQ-FIND-014: same "confirm the destination before
            // sending" gap as the single-message forward path.
            if (!context.mounted) return;
            final selectedCount = c.selected.length;
            final confirmed = await confirmDialog(
              context,
              title: l10n.chatViewForwardMessagesTitle(selectedCount),
              message: l10n.chatViewSendMessagesTo(
                selectedCount,
                room.displayName,
              ),
              confirmLabel: l10n.forward,
            );
            if (!confirmed) return;
            try {
              var sent = 0;
              for (final id in c.selected) {
                final ev = c.events.where((e) => e.id == id).firstOrNull;
                if (ev == null) continue;
                // REQ-MEDIA-038: use the same forwardMessage the
                // single-message "Forward" action uses — it spreads the
                // source event's own content (url/file/info/msgtype), so
                // a selected image/video/file message keeps its
                // attachment instead of degrading to a text-only
                // message with just the filename as its body.
                await _ctrl.forwardMessage(ev, room.id);
                sent++;
              }
              messenger.showSnackBar(
                SnackBar(
                  content: Text(l10n.chatViewForwardedMessagesCount(sent)),
                ),
              );
            } catch (e) {
              if (context.mounted)
                showError(
                  e,
                  label: L10n.of(context).chatViewLabelForwardFailed,
                );
            }
          },
        ),
      if (c.selectionMode && c.selected.isNotEmpty)
        IconButton(
          constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
          icon: const BCIcon(BCIcons.trash),
          tooltip: l10n.chatViewDeleteSelectedTooltip,
          onPressed: _confirmDeleteSelection,
        ),
      if (c.selectionMode && c.selected.isNotEmpty)
        IconButton(
          constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
          icon: const BCIcon(BCIcons.chatCheck),
          tooltip: l10n.chatViewMarkAllReadTooltip,
          onPressed: _markSelectedRead,
        ),
      if (c.selectionMode && c.selected.isNotEmpty)
        const SizedBox(height: 24, child: VerticalDivider(width: 12)),
      if (!c.selectionMode)
        withHoverTooltip(
          l10n.chatViewSearchCtrlFTooltip,
          Semantics(
            button: true,
            // REQ-THEME-036: the tooltip stays "Search (Ctrl+F)" in both
            // states (pre-existing, out of this requirement's scope), but
            // the label tracks the icon's actual current action.
            label: c.searchMode
                ? l10n.chatViewCloseSearchLabel
                : l10n.chatViewSearchMessagesTooltip2,
            tooltip: l10n.chatViewSearchCtrlFTooltip,
            excludeSemantics: true,
            // REQ-PLAT-058: `excludeSemantics: true` above drops the
            // descendant's OWN tap action along with its label, so without an
            // explicit onTap this node is named and reachable but inert --
            // worse than unnamed, and invisible to any check that only looks
            // for missing names. Measured live: all nine of these controls
            // reported actions=- in the semantics tree, and activating one
            // by name failed with "exposes no tap/longPress action". The
            // action below is the SAME closure the child runs, so the two
            // cannot drift apart.
            onTap: _toggleMessageSearch,
            child: IconButton(
              constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
              icon: BCIcon(c.searchMode ? BCIcons.x : BCIcons.search),
              tooltip: l10n.chatViewSearchCtrlFTooltip,
              onPressed: _toggleMessageSearch,
            ),
          ),
        ),
      // A2: three controls left the bar. The refresh button: live sync
      // already does it, so the action is gone entirely. Copying your own
      // user ID was already an overflow item (`copy_user_id`), so the
      // header carried a second door to the same door — for a slot the
      // header does not have.
      if (!c.selectionMode)
        withHoverTooltip(
          l10n.chatViewSelectMessagesTooltip,
          Semantics(
            button: true,
            label: l10n.chatViewSelectMessagesTooltip,
            tooltip: l10n.chatViewSelectMessagesTooltip,
            excludeSemantics: true,
            onTap: _toggleSelectionMode,
            child: SizedBox(
              width: 48,
              height: 48,
              child: IconButton(
                icon: const BCIcon(BCIcons.checklist),
                tooltip: l10n.chatViewSelectMessagesTooltip,
                onPressed: _toggleSelectionMode,
              ),
            ),
          ),
        ),
      if (!c.selectionMode)
        withHoverTooltip(
          l10n.chatViewRoomOptionsTooltip,
          // START_ROOM_OPTIONS_A11Y
          /// purpose: The room-options overflow button carries its schema
          ///   semantics id and generated key, so the harness opens it by key
          ///   instead of by caption.
          // END_ROOM_OPTIONS_A11Y
          Semantics(
            key: ChatKeys.roomOptions,
            identifier: ChatIds.roomOptions,
            button: true,
            label: l10n.chatViewRoomOptionsTooltip,
            tooltip: l10n.chatViewRoomOptionsTooltip,
            excludeSemantics: true,
            // REQ-PLAT-058: `excludeSemantics: true` above drops the
            // descendant's OWN tap action along with its label, so without an
            // explicit onTap this node is named and reachable but inert --
            // worse than unnamed, and invisible to any check that only looks
            // for missing names. Measured live: all nine of these controls
            // reported actions=- in the semantics tree, and activating one
            // by name failed with "exposes no tap/longPress action". The
            // action below is the SAME closure the child runs, so the two
            // cannot drift apart.
            //
            // `PopupMenuButton` exposes no controller in this Flutter version,
            // so the menu is opened through its own State's documented entry
            // point instead: `PopupMenuButtonState.showButtonMenu()`, reached
            // by the key attached below.
            onTap: () => _roomOptionsMenuKey.currentState?.showButtonMenu(),
            child: PopupMenuButton<String>(
              key: _roomOptionsMenuKey,
              style: ButtonStyle(
                minimumSize: WidgetStateProperty.all(const Size(48, 48)),
                tapTargetSize: MaterialTapTargetSize.padded,
              ),
              icon: const BCIcon(BCIcons.moreV),
              tooltip: l10n.chatViewRoomOptionsTooltip,
              onSelected: (v) {
                switch (v) {
                  // Moved from the header row into the overflow menu
                  // (plan 512 p.4 regrouping).
                  case 'rejoin_room':
                    if (!_joiningRoom) _rejoinRoom();
                  case 'voice_call':
                    _confirmAndStartCall(video: false);
                  case 'unmute':
                    storeChoice(
                      context,
                      () => AppState().setMuted(widget.roomId, false),
                    );
                    if (mounted) setState(() {});
                  case 'clear_unread':
                    AppState().toggleUnread(widget.roomId);
                    if (mounted) setState(() {});
                  // A2: these four used to be their own buttons in the header.
                  // The audit measured a header with more icons than the row
                  // could hold, and each of them was reachable from exactly one
                  // place — the overflow menu — without losing anything but a
                  // shortcut to itself.
                  case 'toggle_favourite':
                    _toggleFavourite();
                  case 'toggle_header':
                    setState(() => _headerExpanded = !_headerExpanded);
                  case 'select_messages':
                    _toggleSelectionMode();
                  case 'video_call':
                    _confirmAndStartCall(video: true);
                  case 'jump_top_sender':
                    _jumpToTopSender();
                  case 'copy_room_name':
                    Clipboard.setData(
                      ClipboardData(text: _ctrl.roomName ?? widget.roomId),
                    );
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text(l10n.chatViewRoomNameCopied)),
                    );
                  case 'copy_room_link':
                    Clipboard.setData(
                      ClipboardData(
                        text: 'https://matrix.to/#/${widget.roomId}',
                      ),
                    );
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text(l10n.chatViewRoomLinkCopied)),
                    );
                  case 'copy_room_alias':
                    final alias = _roomAlias;
                    if (alias != null && alias.isNotEmpty) {
                      Clipboard.setData(ClipboardData(text: alias));
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text(l10n.roomSettingsAliasCopied)),
                      );
                    }
                  case 'copy_room_mention':
                    Clipboard.setData(ClipboardData(text: widget.roomId));
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text(l10n.chatViewRoomMentionCopied)),
                    );
                  case 'copy_user_id':
                    Clipboard.setData(
                      ClipboardData(text: _backend.userId ?? ''),
                    );
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text(l10n.memberListUserIdCopied)),
                    );
                  case 'copy_topic':
                    Clipboard.setData(
                      ClipboardData(text: _ctrl.roomTopic ?? ''),
                    );
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text(l10n.chatViewTopicCopied)),
                    );
                  case 'members':
                    context.push(
                      roomLocation(widget.roomId, suffix: '/members'),
                    );
                  case 'show_unencrypted':
                    AppState().setBool(
                      'dismiss_unencrypted_${widget.roomId}',
                      false,
                    );
                    if (mounted) {
                      setState(() {});
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(l10n.chatViewUnencryptedWarningShown),
                        ),
                      );
                    }
                  case 'room_settings':
                    context.push(
                      roomLocation(widget.roomId, suffix: '/settings'),
                    );
                  case 'user_settings':
                    context.push('/bc/settings');
                  case 'mute':
                    storeChoice(
                      context,
                      () => AppState().setMuted(
                        widget.roomId,
                        !AppState().isMuted(widget.roomId),
                      ),
                    );
                  case 'mentions_only':
                    final app = AppState();
                    // T0.2 seam-1 fix: was toggling a global, never-declared
                    // 'mentionsOnly' key (see the read fix above) instead of
                    // this room's real, per-room, persisted+server-synced
                    // state — a no-op bug: the menu item claimed success via
                    // its snackbar, but AppState.shouldNotify (the only code
                    // that actually filters notifications) never looked at
                    // that global key, so nothing changed.
                    final next = !app.isMentionsOnly(widget.roomId);
                    storeChoice(
                      context,
                      () => app.setMentionsOnly(widget.roomId, next),
                    );
                    if (mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(
                            next
                                ? l10n.chatViewMentionsOnlyOn
                                : l10n.chatViewMentionsOnlyOff,
                          ),
                        ),
                      );
                    }
                  case 'compact_mode':
                    final app2 = AppState();
                    final compactNext = !app2.boolOf(SettingKeys.compactMode);
                    app2.setBool(SettingKeys.compactMode, compactNext);
                    if (mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(
                            compactNext
                                ? l10n.chatViewCompactModeOn
                                : l10n.chatViewCompactModeOff,
                          ),
                        ),
                      );
                    }
                  case 'pin':
                    context.push(
                      roomLocation(widget.roomId, suffix: '/settings'),
                    );
                  case 'markread':
                    _markRoomRead();
                  case 'markunread':
                    _markRoomUnread();
                  case 'export':
                    _exportChat();
                  case 'timestamps':
                    final app = AppState();
                    final next = !app.boolOf(SettingKeys.showTimestamps);
                    app.setBool(SettingKeys.showTimestamps, next);
                    // REQ-CHAT-027: message_bubble.dart now actually reads
                    // this setting on every build (like discordTimestamps
                    // already did) — no restart needed, so this no longer
                    // claims one is.
                    if (mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(
                            next
                                ? l10n.chatViewTimestampsAlwaysShown
                                : l10n.chatViewTimestampsHiddenUntilTapped,
                          ),
                        ),
                      );
                    }
                  case 'read_receipts':
                    final app = AppState();
                    final next = !app.boolOf(SettingKeys.sendReadReceipts);
                    app.setBool(SettingKeys.sendReadReceipts, next);
                    if (mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(
                            next
                                ? l10n.chatViewReadReceiptsOn
                                : l10n.chatViewReadReceiptsOff,
                          ),
                        ),
                      );
                    }
                  case 'leave':
                    _leaveRoom();
                  case 'shortcuts':
                    _showShortcutHelp();
                  case 'custom_state_event':
                    _showSendCustomStateEventDialog();
                  case 'create_poll':
                    _showCreatePollDialog();
                  case 'threads':
                    showThreadListSheet(
                      context,
                      roomId: widget.roomId,
                      controller: _ctrl,
                      resolveMxc: _backend.resolveMxc,
                      currentUserId: _backend.userId,
                      isDirectRoom: _isDirectRoom,
                      memberNames: _memberNames,
                    );
                }
              },
              itemBuilder: (ctx) => [
                PopupMenuItem(
                  value: 'copy_room_name',
                  child: ListTile(
                    leading: const BCIcon(BCIcons.copy),
                    title: Text(l10n.chatViewShortcutCopyRoomName),
                  ),
                ),
                PopupMenuItem(
                  value: 'copy_room_link',
                  child: ListTile(
                    leading: const BCIcon(BCIcons.link),
                    title: Text(l10n.roomDirectoryCopyLinkTooltip),
                  ),
                ),
                if (_roomAlias != null && _roomAlias!.isNotEmpty)
                  PopupMenuItem(
                    value: 'copy_room_alias',
                    child: ListTile(
                      leading: const BCIcon(BCIcons.at),
                      title: Text(l10n.chatViewCopyRoomAliasItem),
                    ),
                  ),
                PopupMenuItem(
                  value: 'copy_room_mention',
                  child: Tooltip(
                    message: l10n.chatViewCopyRoomIdTooltip2,
                    child: ListTile(
                      leading: const BCIcon(BCIcons.at),
                      title: Text(l10n.chatViewCopyRoomMentionItem),
                    ),
                  ),
                ),
                PopupMenuItem(
                  value: 'copy_user_id',
                  child: ListTile(
                    leading: const BCIcon(BCIcons.user),
                    title: Text(l10n.chatViewCopyMyUserIdTooltip),
                  ),
                ),
                if (_ctrl.roomTopic != null && _ctrl.roomTopic!.isNotEmpty)
                  PopupMenuItem(
                    value: 'copy_topic',
                    child: ListTile(
                      leading: const BCIcon(BCIcons.folderLines),
                      title: Text(l10n.chatViewCopyTopic),
                    ),
                  ),
                PopupMenuItem(
                  value: 'members',
                  child: Tooltip(
                    message: l10n.chatViewPeopleInRoomTooltip,
                    child: ListTile(
                      leading: const BCIcon(BCIcons.users),
                      title: Text(l10n.chatViewMembersItem),
                    ),
                  ),
                ),
                if (c.isConfirmedUnencrypted && _unencryptedBannerDismissed)
                  PopupMenuItem(
                    value: 'show_unencrypted',
                    child: ListTile(
                      leading: const BCIcon(BCIcons.lockOpen),
                      title: Text(l10n.chatViewShowUnencryptedWarningItem),
                    ),
                  ),
                PopupMenuItem(
                  key: ChatKeys.menuRoomSettings,
                  value: 'room_settings',
                  child: withSemanticsIdAndTooltip(
                    ChatIds.menuRoomSettings,
                    l10n.chatViewConfigureRoomTooltip,
                    ListTile(
                      leading: const BCIcon(BCIcons.gear),
                      title: Text(l10n.roomSettingsTitle),
                    ),
                  ),
                ),
                PopupMenuItem(
                  value: 'user_settings',
                  child: ListTile(
                    leading: const BCIcon(BCIcons.user),
                    title: Text(l10n.chatViewProfileItem),
                  ),
                ),
                PopupMenuItem(
                  value: 'mute',
                  child: Tooltip(
                    message: l10n.chatViewMuteRoomTooltip,
                    child: ListTile(
                      leading: BCIcon(
                        _muted ? BCIcons.bellOff : BCIcons.bell,
                      ),
                      title: Text(
                        _muted
                            ? l10n.chatViewUnmuteItem
                            : l10n.chatViewMuteItem,
                      ),
                    ),
                  ),
                ),
                PopupMenuItem(
                  value: 'mentions_only',
                  child: ListTile(
                    leading: BCStateIcon(
                      on: mentionsOnly,
                      child: const BCIcon(BCIcons.at),
                    ),
                    title: Text(l10n.chatViewMentionsOnlyItem),
                    trailing: mentionsOnly ? const BCIcon(BCIcons.check) : null,
                  ),
                ),
                PopupMenuItem(
                  value: 'pin',
                  child: ListTile(
                    leading: const BCIcon(BCIcons.pin),
                    title: Text(l10n.chatViewPinUnpinItem),
                  ),
                ),
                PopupMenuItem(
                  value: 'markread',
                  child: ListTile(
                    leading: const BCIcon(BCIcons.checks),
                    title: Text(l10n.markAsRead),
                  ),
                ),
                PopupMenuItem(
                  value: 'markunread',
                  child: ListTile(
                    leading: const BCIcon(BCIcons.envelopeDot),
                    title: Text(l10n.chatViewMarkUnreadCtrlItem),
                  ),
                ),
                PopupMenuItem(
                  value: 'export',
                  child: Semantics(
                    button: true,
                    // The action used to sit as a clickable line under the composer with
                    // exactly these two affordances; they moved here with it, so the
                    // menu entry is what a screen reader announces and hovers.
                    label: l10n.chatViewExportTimelineTooltip,
                    child: Tooltip(
                      message: l10n.chatViewExportTimelineTooltip,
                      child: ListTile(
                        leading: const BCIcon(BCIcons.download),
                        title: Text(l10n.chatViewExportChatItem),
                      ),
                    ),
                  ),
                ),
                PopupMenuItem(
                  value: 'timestamps',
                  child: ListTile(
                    leading: BCStateIcon(
                      on: showTs,
                      child: const BCIcon(BCIcons.clock),
                    ),
                    title: Text(
                      showTs
                          ? l10n.chatViewHideTimestampsItem
                          : l10n.chatViewShowTimestampsItem,
                    ),
                    trailing: showTs ? const BCIcon(BCIcons.check) : null,
                  ),
                ),
                PopupMenuItem(
                  value: 'read_receipts',
                  child: ListTile(
                    leading: BCStateIcon(
                      on: readReceipts,
                      child: const BCIcon(BCIcons.checks),
                    ),
                    title: Text(
                      readReceipts
                          ? l10n.chatViewDontSendReadReceiptsItem
                          : l10n.sendReadReceipts,
                    ),
                    trailing: readReceipts ? const BCIcon(BCIcons.check) : null,
                  ),
                ),
                PopupMenuItem(
                  value: 'compact_mode',
                  child: ListTile(
                    leading: BCStateIcon(
                      on: compactMode,
                      child: const BCIcon(BCIcons.dashboard),
                    ),
                    title: Text(
                      compactMode
                          ? l10n.chatViewNormalSpacingItem
                          : l10n.chatViewCompactSpacingItem,
                    ),
                    trailing: compactMode ? const BCIcon(BCIcons.check) : null,
                  ),
                ),
                PopupMenuItem(
                  value: 'leave',
                  child: ListTile(
                    leading: const BCIcon(BCIcons.logout),
                    title: Text(l10n.chatViewLeaveRoomTitle),
                  ),
                ),
                if (_isLeftRoom)
                  PopupMenuItem(
                    value: 'rejoin_room',
                    child: ListTile(
                      leading: _joiningRoom
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const BCIcon(BCIcons.login),
                      title: Text(l10n.chatViewRejoinRoomTooltip),
                    ),
                  ),
                PopupMenuItem(
                  value: 'voice_call',
                  child: ListTile(
                    leading: const BCIcon(BCIcons.handset),
                    title: Text(l10n.voiceCall),
                  ),
                ),
                if (_muted)
                  PopupMenuItem(
                    value: 'unmute',
                    child: ListTile(
                      leading: const BCIcon(BCIcons.bell),
                      title: Text(l10n.chatViewRoomUnmuted),
                    ),
                  ),
                if (AppState().unreadRooms.contains(widget.roomId))
                  PopupMenuItem(
                    value: 'clear_unread',
                    child: ListTile(
                      leading: const BCIcon(BCIcons.chatCheck),
                      title: Text(l10n.chatViewMarkedUnread),
                    ),
                  ),
                PopupMenuItem(
                  value: 'toggle_favourite',
                  child: ListTile(
                    leading: BCIcon(
                      _isFavourite ? BCIcons.starFill : BCIcons.star,
                    ),
                    title: Text(
                      _isFavourite
                          ? l10n.chatViewRemoveFromFavourites
                          : l10n.chatViewAddToFavourites,
                    ),
                  ),
                ),
                PopupMenuItem(
                  value: 'toggle_header',
                  child: ListTile(
                    leading: BCIcon(
                      _headerExpanded ? BCIcons.unfoldLess : BCIcons.unfoldMore,
                    ),
                    title: Text(
                      _headerExpanded
                          ? l10n.chatViewCollapseHeaderTooltip
                          : l10n.chatViewExpandHeaderTooltip,
                    ),
                  ),
                ),
                PopupMenuItem(
                  value: 'select_messages',
                  child: ListTile(
                    leading: const BCIcon(BCIcons.checklist),
                    title: Text(l10n.chatViewSelectMessagesTooltip),
                  ),
                ),
                PopupMenuItem(
                  value: 'video_call',
                  child: ListTile(
                    leading: const BCIcon(BCIcons.video),
                    title: Text(l10n.videoCall),
                  ),
                ),
                // The 'Most active' line that used to sit permanently under the
                // room name moved here rather than being dropped: the statistic
                // itself is the room's, not a message of the conversation, but
                // the jump it offered is worth keeping and this is where an
                // on-demand read of it belongs.
                if (_activeSendersSummary.isNotEmpty)
                  PopupMenuItem(
                    value: 'jump_top_sender',
                    child: ListTile(
                      leading: const Icon(Icons.trending_up_outlined),
                      title: Text(l10n.chatViewShortcutMostActiveSender),
                      subtitle: Text(
                        _activeSendersSummary,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ),
                PopupMenuDivider(),
                PopupMenuItem(
                  value: 'shortcuts',
                  child: ListTile(
                    leading: const BCIcon(BCIcons.keyboard),
                    title: Text(l10n.chatViewShortcutsTitle),
                    subtitle: const Text('Ctrl+Shift+?'),
                  ),
                ),
                // REQ-CHAT-052: power-user/developer affordance — send a
                // well-formed custom Matrix *state* event to this room.
                PopupMenuItem(
                  value: 'custom_state_event',
                  child: Tooltip(
                    message: l10n.chatViewCustomStateEventTooltip,
                    child: ListTile(
                      leading: const Icon(Icons.developer_mode_outlined),
                      title: Text(l10n.chatViewSendCustomStateEventTitle),
                    ),
                  ),
                ),
                // REQ-CHAT-055: compose a new poll (question + answer options).
                PopupMenuItem(
                  value: 'create_poll',
                  child: ListTile(
                    leading: const Icon(Icons.poll_outlined),
                    title: Text(l10n.chatViewCreatePollTitle),
                  ),
                ),
                // REQ-CHAT-058: lists every thread among currently-loaded
                // messages ("a feature to list all threads is accessible").
                PopupMenuItem(
                  value: 'threads',
                  child: ListTile(
                    leading: const BCIcon(BCIcons.thread),
                    title: Text(l10n.threadViewSheetTitle),
                  ),
                ),
              ],
            ),
          ),
        ),
    ];
    final room = Focus(
      autofocus: true,
      onKeyEvent: (node, event) {
        final hasSuggestions =
            _mentionResults.isNotEmpty || _emojiSuggestions.isNotEmpty;
        if (hasSuggestions && event is KeyDownEvent) {
          switch (event.logicalKey) {
            case LogicalKeyboardKey.arrowUp:
              if (_suggestionIndex > 0) {
                setState(() => _suggestionIndex--);
                return KeyEventResult.handled;
              }
              break;
            case LogicalKeyboardKey.arrowDown:
              final total = _mentionResults.length + _emojiSuggestions.length;
              if (_suggestionIndex < total - 1) {
                setState(() => _suggestionIndex++);
                return KeyEventResult.handled;
              }
              break;
            case LogicalKeyboardKey.tab:
            case LogicalKeyboardKey.enter:
              // REQ-ROOM-012: two separate lists of different types now
              // (MentionSuggestion vs. plain emoji String) rather than one
              // combined `List<String>`, so each is accepted via its own
              // function instead of a single shared `list[index]` lookup.
              if (_mentionResults.isNotEmpty) {
                _acceptSuggestion(
                  _mentionResults[_suggestionIndex.clamp(
                    0,
                    _mentionResults.length - 1,
                  )],
                );
                return KeyEventResult.handled;
              } else if (_emojiSuggestions.isNotEmpty) {
                _acceptEmojiSuggestion(
                  _emojiSuggestions[_suggestionIndex.clamp(
                    0,
                    _emojiSuggestions.length - 1,
                  )],
                );
                return KeyEventResult.handled;
              }
              break;
            case LogicalKeyboardKey.escape:
              if (_mentionResults.isNotEmpty)
                setState(() => _mentionResults = []);
              if (_emojiSuggestions.isNotEmpty)
                setState(() {
                  _emojiSuggestions = [];
                  _suggestionIndex = 0;
                });
              return KeyEventResult.handled;
            default:
          }
        }
        if (event is KeyDownEvent &&
            event.logicalKey == LogicalKeyboardKey.escape &&
            !HardwareKeyboard.instance.isControlPressed &&
            !HardwareKeyboard.instance.isShiftPressed &&
            !HardwareKeyboard.instance.isAltPressed) {
          if (c.replyTo != null && !c.selectionMode && !c.searchMode) {
            _ctrl.cancelReply();
            return KeyEventResult.handled;
          }
          if (c.selectionMode) {
            c.exitSelection();
            _focusNode.requestFocus();
            return KeyEventResult.handled;
          }
          if (c.searchMode) {
            _searchCtrl.clear();
            _ctrl.toggleSearch();
            // Closing the search from the keyboard must leave the caret
            // somewhere the user can type: the composer. Without this the
            // focus fell out of the room's subtree entirely, which is the
            // same dead end the selection-mode branch above avoids.
            _focusNode.requestFocus();
            return KeyEventResult.handled;
          }
          if (_textController.text.isNotEmpty && _focusNode.hasFocus) {
            _textController.clear();
            return KeyEventResult.handled;
          }
          // REQ-CHAT-048: with no reply/selection/search/composer-draft to
          // dismiss first, Esc closes the chat and returns to the room
          // list — the same action as the app bar's back button
          // (`closeChat(context)`, used consistently for "leave this
          // room" everywhere else in this file).
          closeChat(context);
          return KeyEventResult.handled;
        }
        if (event is KeyDownEvent &&
            (event.logicalKey == LogicalKeyboardKey.delete ||
                event.logicalKey == LogicalKeyboardKey.backspace) &&
            !HardwareKeyboard.instance.isControlPressed &&
            !HardwareKeyboard.instance.isShiftPressed &&
            !HardwareKeyboard.instance.isAltPressed) {
          if (c.selectionMode && c.selected.isNotEmpty) {
            _confirmDeleteSelection();
            return KeyEventResult.handled;
          }
        }
        // REQ-CHAT-030: on web/desktop, Up Arrow on an EMPTY composer edits
        // the user's own last sent message — a common chat-app convention
        // (Slack/Discord/WhatsApp Web) — without having to find and
        // long-press it. Gated to an empty, otherwise-idle composer (no
        // reply/edit/selection/search already in progress) so it never
        // hijacks ordinary cursor-navigation Up Arrow inside typed text, and
        // never fires while the mention/emoji-suggestion list is consuming
        // Up Arrow itself (handled, and returned, above).
        if (event is KeyDownEvent &&
            event.logicalKey == LogicalKeyboardKey.arrowUp &&
            !HardwareKeyboard.instance.isControlPressed &&
            !HardwareKeyboard.instance.isShiftPressed &&
            !HardwareKeyboard.instance.isAltPressed &&
            !hasSuggestions &&
            _focusNode.hasFocus &&
            _textController.text.isEmpty &&
            c.editing == null &&
            c.replyTo == null &&
            !c.selectionMode &&
            !c.searchMode) {
          final lastOwn = c.upArrowEditTarget();
          if (lastOwn != null) {
            _startEdit(lastOwn);
            return KeyEventResult.handled;
          }
        }
        if (event is KeyDownEvent &&
            HardwareKeyboard.instance.isControlPressed) {
          final shiftPressed = HardwareKeyboard.instance.isShiftPressed;
          switch (event.logicalKey) {
            case LogicalKeyboardKey.keyF:
              if (shiftPressed) {
                Clipboard.setData(
                  ClipboardData(text: 'https://matrix.to/#/${widget.roomId}'),
                );
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(content: Text(l10n.chatViewPermalinkCopied)),
                );
                return KeyEventResult.handled;
              }
              if (_ctrl.searchMode) {
                _searchCtrl.clear();
                _ctrl.toggleSearch();
                // Same hand-back as the Escape branch: closing the search
                // puts the caret back in the composer.
                _focusNode.requestFocus();
              } else {
                _ctrl.toggleSearch();
                // FC: focus the search field as soon as it mounts.
                _searchFocusNode.requestFocus();
              }
              return KeyEventResult.handled;
            case LogicalKeyboardKey.keyE:
              if (shiftPressed) {
                _exportChat();
                return KeyEventResult.handled;
              }
              setState(() {
                c.selectionMode = !c.selectionMode;
                c.selected.clear();
              });
              return KeyEventResult.handled;
            case LogicalKeyboardKey.keyG:
              if (HardwareKeyboard.instance.isAltPressed && shiftPressed) {
                _jumpToPreviousUnread();
                return KeyEventResult.handled;
              }
              if (shiftPressed) {
                _jumpToNextUnread();
              } else {
                _jumpToUnread();
              }
              return KeyEventResult.handled;
            case LogicalKeyboardKey.keyA:
              if (shiftPressed) {
                if (_ctrl.filteredEvents.isNotEmpty) {
                  setState(() => c.selectionMode = true);
                  _selectAll();
                }
                return KeyEventResult.handled;
              }
              if (_focusNode.hasFocus) {
                _textController.selection = TextSelection(
                  baseOffset: 0,
                  extentOffset: _textController.text.length,
                );
                return KeyEventResult.handled;
              }
              break;
            case LogicalKeyboardKey.keyB:
              if (_focusNode.hasFocus) {
                _toggleWrapSelection('**', '**');
                return KeyEventResult.handled;
              }
              break;
            case LogicalKeyboardKey.keyH:
              if (shiftPressed) {
                closeChat(context);
                return KeyEventResult.handled;
              }
              setState(() => _headerExpanded = !_headerExpanded);
              return KeyEventResult.handled;
            case LogicalKeyboardKey.keyI:
              if (_focusNode.hasFocus) {
                _toggleWrapSelection('_', '_');
                return KeyEventResult.handled;
              }
              Clipboard.setData(ClipboardData(text: widget.roomId));
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(content: Text(l10n.chatViewRoomIdCopied)),
              );
              return KeyEventResult.handled;
            case LogicalKeyboardKey.keyC:
              if (shiftPressed) {
                final draft = _textController.text;
                if (draft.trim().isNotEmpty) {
                  Clipboard.setData(ClipboardData(text: draft));
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text(l10n.chatViewDraftCopied)),
                  );
                  return KeyEventResult.handled;
                }
                Clipboard.setData(
                  ClipboardData(text: _ctrl.roomName ?? widget.roomId),
                );
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(content: Text(l10n.chatViewRoomNameCopied)),
                );
                return KeyEventResult.handled;
              }
              // Ctrl+C: copy the selected messages while in selection mode.
              if (c.selectionMode && c.selected.isNotEmpty) {
                _copySelectedMessages();
                return KeyEventResult.handled;
              }
              break;
            case LogicalKeyboardKey.keyD:
              if (shiftPressed) {
                _jumpToMyLastMessage();
                return KeyEventResult.handled;
              }
              break;
            case LogicalKeyboardKey.keyV:
              if (shiftPressed) {
                if (c.selected.isEmpty) break;
                final ev = c.events
                    .where((e) => c.selected.contains(e.id))
                    .firstOrNull;
                if (ev == null) break;
                final content = ev.content;
                Clipboard.setData(
                  ClipboardData(
                    text: content != null ? jsonEncode(content) : '{}',
                  ),
                );
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(content: Text(l10n.chatViewEventCopied)),
                );
                return KeyEventResult.handled;
              }
              break;
            case LogicalKeyboardKey.keyR:
              if (HardwareKeyboard.instance.isAltPressed) {
                final newest = c.events.isNotEmpty ? c.events.first : null;
                if (newest != null) {
                  c.startReply(newest);
                  _focusNode.requestFocus();
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text(l10n.chatViewReplyingToNewest)),
                  );
                }
                return KeyEventResult.handled;
              }
              if (shiftPressed) {
                _markRoomRead();
                return KeyEventResult.handled;
              }
              break;
            case LogicalKeyboardKey.keyS:
              if (shiftPressed) {
                if (_textController.text.trim().isNotEmpty) {
                  _sendMessage();
                  return KeyEventResult.handled;
                }
              }
              break;
            case LogicalKeyboardKey.keyT:
              if (shiftPressed) {
                // Ctrl+Shift+T: toggle compact message spacing in this and
                // all other rooms (shared 'compactMode' setting). Real effect
                // on chat_view's list padding and message_bubble spacing.
                final app = AppState();
                final next = !app.boolOf(SettingKeys.compactMode);
                app.setBool(SettingKeys.compactMode, next);
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text(
                      next
                          ? l10n.chatViewCompactModeOn
                          : l10n.chatViewCompactModeOff,
                    ),
                    duration: const Duration(seconds: 1),
                  ),
                );
                return KeyEventResult.handled;
              }
              _jumpToToday();
              return KeyEventResult.handled;
            case LogicalKeyboardKey.space:
              if (_textController.text.trim().isNotEmpty) {
                _sendMessage();
                return KeyEventResult.handled;
              }
              break;
            case LogicalKeyboardKey.keyU:
              if (shiftPressed) {
                _textController.clear();
                return KeyEventResult.handled;
              }
              if (_focusNode.hasFocus) {
                _toggleWrapSelection('<u>', '</u>');
                return KeyEventResult.handled;
              }
              break;
            case LogicalKeyboardKey.keyM:
              if (shiftPressed) {
                storeChoice(
                  context,
                  () => AppState().setMuted(
                    widget.roomId,
                    !AppState().isMuted(widget.roomId),
                  ),
                );
                return KeyEventResult.handled;
              }
              if (HardwareKeyboard.instance.isAltPressed) {
                _markRoomUnread();
                return KeyEventResult.handled;
              }
              break;
            case LogicalKeyboardKey.keyN:
              if (HardwareKeyboard.instance.isAltPressed) {
                _markRoomUnread();
                return KeyEventResult.handled;
              }
              if (shiftPressed) {
                _markRoomRead();
                return KeyEventResult.handled;
              }
              context.push('/bc/directory');
              return KeyEventResult.handled;
            case LogicalKeyboardKey.keyJ:
              if (shiftPressed) {
                _jumpToPreviousMention();
                return KeyEventResult.handled;
              }
              _jumpToNextMention();
              return KeyEventResult.handled;
            case LogicalKeyboardKey.keyY:
              // Ctrl+Shift+Y: jump to the newest message from the room's most
              // active sender — the same [_jumpToTopSender] the room-options
              // menu item runs. The tap target that used to sit under the room
              // name ('Most active') is gone; the action is not.
              if (shiftPressed) {
                _jumpToTopSender();
                return KeyEventResult.handled;
              }
              break;
            case LogicalKeyboardKey.keyK:
              if (shiftPressed) {
                // Ctrl+Shift+K: clear the in-chat search query while searching.
                if (c.searchMode) {
                  _searchCtrl.clear();
                  c.setSearch('');
                  return KeyEventResult.handled;
                }
                break;
              }
              _textController.text = '${_textController.text}/';
              _textController.selection = TextSelection.collapsed(
                offset: _textController.text.length,
              );
              _focusNode.requestFocus();
              return KeyEventResult.handled;
            case LogicalKeyboardKey.keyL:
              if (shiftPressed) {
                // Ctrl+Shift+L: rejoin the room when the local user left it.
                if (_isLeftRoom) {
                  _rejoinRoom();
                  return KeyEventResult.handled;
                }
                break;
              }
              _focusNode.requestFocus();
              if (_focusNode.context != null) {
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (!mounted || !_focusNode.hasFocus) return;
                  final ctx = _focusNode.context;
                  if (ctx != null && ctx.mounted) {
                    Scrollable.ensureVisible(
                      ctx,
                      alignment: 0.5,
                      duration: const Duration(milliseconds: 150),
                    );
                  }
                });
              }
              return KeyEventResult.handled;
            case LogicalKeyboardKey.keyO:
              if (shiftPressed) {
                _openNewestActiveRoom();
                return KeyEventResult.handled;
              }
              break;
            case LogicalKeyboardKey.enter:
              if (shiftPressed) {
                final text = _textController.text;
                final pos = _textController.selection.isValid
                    ? _textController.selection.end
                    : text.length;
                _textController.text =
                    '${text.substring(0, pos)}\n${text.substring(pos)}';
                _textController.selection = TextSelection.collapsed(
                  offset: pos + 1,
                );
                _focusNode.requestFocus();
                return KeyEventResult.handled;
              }
              if (_textController.text.trim().isNotEmpty) {
                _sendMessage();
                return KeyEventResult.handled;
              }
              break;
            case LogicalKeyboardKey.keyP:
              // Ctrl+Shift+P: open the pinned-messages list instead of room
              // settings (the non-shift binding).
              if (shiftPressed) {
                _showPinnedMessages();
                return KeyEventResult.handled;
              }
              context.push(roomLocation(widget.roomId, suffix: '/settings'));
              return KeyEventResult.handled;
            case LogicalKeyboardKey.keyQ:
              if (shiftPressed) {
                if (c.replyTo != null) {
                  _ctrl.cancelReply();
                  return KeyEventResult.handled;
                }
                break;
              }
              if (c.selectionMode && c.selected.isNotEmpty) {
                final ev = c.events
                    .where((e) => c.selected.contains(e.id))
                    .firstOrNull;
                if (ev != null) {
                  c.startReply(ev);
                  _focusNode.requestFocus();
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text(l10n.chatViewQuoteSet)),
                  );
                }
                return KeyEventResult.handled;
              }
              break;
            case LogicalKeyboardKey.arrowUp:
              if (shiftPressed) {
                _jumpToOldest();
                return KeyEventResult.handled;
              }
              _recallHistory(older: true);
              return KeyEventResult.handled;
            case LogicalKeyboardKey.arrowDown:
              if (shiftPressed) {
                _jumpToLatest();
                return KeyEventResult.handled;
              }
              _recallHistory(older: false);
              return KeyEventResult.handled;
            case LogicalKeyboardKey.end:
              if (shiftPressed) {
                final newest = c.events.isNotEmpty ? c.events.first.id : null;
                if (newest != null) {
                  setState(() {
                    c.selectionMode = true;
                    c.selected.add(newest);
                  });
                  _scrollToEvent(newest);
                }
                return KeyEventResult.handled;
              }
              _jumpToLatest();
              return KeyEventResult.handled;
            case LogicalKeyboardKey.home:
              if (_scrollController.hasClients) {
                final max = _scrollController.position.maxScrollExtent;
                if (max > 0) {
                  _scrollController.animateTo(
                    max,
                    duration: const Duration(milliseconds: 300),
                    curve: Curves.easeOutCubic,
                  );
                } else {
                  _scrollController.jumpTo(0);
                }
              }
              return KeyEventResult.handled;
            case LogicalKeyboardKey.pageUp:
              if (shiftPressed) {
                _jumpToPreviousMedia();
                return KeyEventResult.handled;
              }
              _scrollToPrevDayDivider();
              return KeyEventResult.handled;
            case LogicalKeyboardKey.pageDown:
              if (shiftPressed) {
                _jumpToNextMedia();
                return KeyEventResult.handled;
              }
              _scrollToNextDayDivider();
              return KeyEventResult.handled;
            case LogicalKeyboardKey.arrowLeft:
              if (HardwareKeyboard.instance.isAltPressed) {
                _switchAdjacentRoom(forward: false);
                return KeyEventResult.handled;
              }
              break;
            case LogicalKeyboardKey.arrowRight:
              if (HardwareKeyboard.instance.isAltPressed) {
                _switchAdjacentRoom(forward: true);
                return KeyEventResult.handled;
              }
              break;
            case LogicalKeyboardKey.backspace:
              if (c.selectionMode) break;
              if (shiftPressed) {
                final text = _textController.text;
                final sel = _textController.selection;
                if (!sel.isValid) return KeyEventResult.handled;
                final end = sel.end;
                final after = text.substring(end);
                var skip = 0;
                while (skip < after.length && after[skip] == ' ') skip++;
                var wordEnd = skip;
                while (wordEnd < after.length && after[wordEnd] != ' ')
                  wordEnd++;
                _textController.text =
                    text.substring(0, end) + after.substring(wordEnd);
                _textController.selection = TextSelection.collapsed(
                  offset: end,
                );
                return KeyEventResult.handled;
              }
              final text = _textController.text;
              final sel = _textController.selection;
              if (!sel.isValid) return KeyEventResult.handled;
              final end = sel.end;
              var start = sel.start;
              if (sel.isCollapsed) {
                if (start <= 0) return KeyEventResult.handled;
                while (start > 0 && text[start - 1] == ' ') start--;
                while (start > 0 && text[start - 1] != ' ') start--;
              } else if (start <= 0) {
                return KeyEventResult.handled;
              }
              _textController.text =
                  text.substring(0, start) + text.substring(end);
              _textController.selection = TextSelection.collapsed(
                offset: start,
              );
              return KeyEventResult.handled;
            case LogicalKeyboardKey.slash:
              // Ctrl+? / Ctrl+Shift+?: show the keyboard shortcuts sheet.
              _showShortcutHelp();
              return KeyEventResult.handled;
            default:
          }
        }
        return KeyEventResult.ignored;
      },
      // REQ-THEME-019: deliberately NOT converted to Semantics(button)/InkWell
      // like the tap targets elsewhere in this file — this GestureDetector has
      // no onTap/onLongPress at all, only onHorizontalDragStart/End, wrapping
      // the *entire* Scaffold (whole-screen edge-swipe-to-room-list and
      // swipe-to-switch-room gestures). It's a continuous drag, not a
      // discrete actionable target, so the Semantics(button)/Material/InkWell
      // pattern used everywhere else in this pass doesn't apply (same
      // reasoning message_bubble.dart's Wave 7 pass used to skip the audio
      // scrub bar's onTapDown-based seek). Both actions already have full
      // keyboard parity elsewhere: switching rooms is Alt+Left/Alt+Right
      // (`_switchAdjacentRoom`, handled a few lines up in this same
      // `Focus(onKeyEvent: ...)` block), and returning to the room list is
      // the AppBar's own back `IconButton` (already keyboard-focusable) a
      // few hundred lines below. Wrapping a screen-spanning InkWell around
      // the whole Scaffold would also be a large, high-risk change to every
      // other interactive widget's hit-testing/gesture-arena behavior on
      // this screen for a gesture that already has a keyboard equivalent.
      child: GestureDetector(
        onHorizontalDragStart: (details) {
          _edgeSwipeStartDx = details.globalPosition.dx;
          _edgeSwipeDx = 0;
        },
        onHorizontalDragUpdate: (details) => _edgeSwipeDx += details.delta.dx,
        onHorizontalDragEnd: (details) {
          final startDx = _edgeSwipeStartDx;
          _edgeSwipeStartDx = null;
          final travelled = _edgeSwipeDx;
          _edgeSwipeDx = 0;
          if (details.primaryVelocity == null) return;
          // FC #718: a rightward drag that started within the left-edge
          // strip exits to the room list — takes priority over the
          // room-switch swipe below, which can start anywhere on screen.
          if (startDx != null &&
              startDx <= _edgeSwipeZone &&
              details.primaryVelocity! > 0) {
            closeChat(context);
            return;
          }
          // A mouse click with 1-2 px of jitter on the composer or on the
          // snackbar above it already starts this drag (a mouse's drag slop
          // is 1 px) and ends with velocity ~0; that must not switch rooms.
          if (!isDeliberateRoomSwipe(
            velocity: details.primaryVelocity!,
            distance: travelled,
          )) {
            return;
          }
          final target = adjacentJoinedRoom(
            _backend.roomsInCoreOrder,
            widget.roomId,
            forward: details.primaryVelocity! < 0,
          );
          if (target == null) return;
          context.go(roomLocation(target.id));
        },
        child: Scaffold(
          appBar: AppBar(
            // The expanded header stacks a 48dp room-name target over a
            // 48dp topic target (plus alias/typing/media lines); a fixed 56dp
            // toolbar centred that column and pushed the room name above the
            // screen edge. Grow the toolbar to hold it.
            backgroundColor: BCPalette.of(context).sur,
            shape: Border(
              bottom: BorderSide(color: BCPalette.of(context).bd),
            ),
            toolbarHeight: c.selectionMode || !_headerExpanded
                ? headerHeight
                : () {
                    var h = 48.0;
                    if (_roomAlias != null &&
                        _roomAlias!.isNotEmpty &&
                        _roomAlias != c.roomName) {
                      h += 16;
                    }
                    if (c.typingUserIds.isNotEmpty) {
                      h += 16;
                    } else if (c.roomTopic != null && c.roomTopic!.isNotEmpty) {
                      h += 48;
                    } else if (_syncingPrefix.isNotEmpty ||
                        _sendingPrefix.isNotEmpty) {
                      h += 16;
                    }
                    if (mediaTotal > 0) h += 32;
                    final base = headerHeight ?? kToolbarHeight;
                    return h < base ? base : h;
                  }(),
            title: Semantics(
              header: true,
              child: c.selectionMode
                  ? Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        // REQ-ROOM-026 (#2438): guard this line the same way as
                        // the subtitle right below it — a long room name/high
                        // event count previously had no maxLines/overflow at all,
                        // unlike every other AppBar title Text in this file.
                        Text(
                          l10n.chatViewSelectionTitle(
                            c.selected.length,
                            c.roomName ?? widget.roomId,
                            c.events.length,
                            _selectedWordCount,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        Text(
                          l10n.chatViewTapToSelectHint,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: BCTokens.meta.copyWith(
                            color: Theme.of(
                              context,
                            ).colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    )
                  : Tooltip(
                      message: l10n.chatViewRoomHeaderTooltip,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          // The room name sits in the title column, directly above
                          // the subtitle, so both share one left edge.
                          Semantics(
                            button: true,
                            label: l10n.chatViewRoomSettingsLabel(
                              c.roomName ?? widget.roomId,
                            ),
                            child: Material(
                              type: MaterialType.transparency,
                              child: InkWell(
                                onTap: () => context.push(
                                  roomLocation(
                                    widget.roomId,
                                    suffix: '/settings',
                                  ),
                                ),
                                // Name and subtitle are one tap area, at least 48dp tall.
                                child: ConstrainedBox(
                                  constraints: const BoxConstraints(
                                    minWidth: 160,
                                    minHeight: 48,
                                  ),
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      withSemanticsId(
                                        ChatIds.chatHeaderRoomName,
                                        Text(
                                          c.roomName ?? widget.roomId,
                                          key: ChatKeys.chatHeaderRoomName,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: BCTokens.title,
                                        ),
                                      ),
                                      // One subtitle line: member count, message count, unread, encryption.
                                      withSemanticsId(
                                        ChatIds.chatHeaderSubtitle,
                                        Text(
                                          _subtitleSuffix,
                                          key: ChatKeys.chatHeaderSubtitle,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: BCTokens.meta.copyWith(
                                            color: theme
                                                .colorScheme
                                                .onSurfaceVariant,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                          if (_headerExpanded) ...[
                            if (_roomAlias != null &&
                                _roomAlias!.isNotEmpty &&
                                _roomAlias != c.roomName)
                              Tooltip(
                                message: l10n.chatViewRoomAliasTooltip,
                                child: Semantics(
                                  button: true,
                                  label: l10n.chatViewRoomAliasLabel(
                                    _roomAlias!,
                                  ),
                                  child: Material(
                                    type: MaterialType.transparency,
                                    child: InkWell(
                                      onTap: () {
                                        Clipboard.setData(
                                          ClipboardData(text: _roomAlias!),
                                        );
                                        ScaffoldMessenger.of(
                                          context,
                                        ).showSnackBar(
                                          SnackBar(
                                            content: Text(
                                              l10n.roomSettingsAliasCopied,
                                            ),
                                          ),
                                        );
                                      },
                                      child: ExcludeSemantics(
                                        child: Text(
                                          l10n.roomSettingsAliasLabel(
                                            _roomAlias!,
                                          ),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: BCTokens.meta.copyWith(
                                            color: theme
                                                .colorScheme
                                                .onSurfaceVariant,
                                            fontStyle: FontStyle.italic,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            if (c.typingUserIds.isNotEmpty)
                              // REQ-THEME-040: who's-typing changes without the user
                              // re-requesting it — announce it via a live region.
                              Semantics(
                                liveRegion: true,
                                child: Tooltip(
                                  message: l10n.chatViewTypingTooltip(
                                    c.typingUserIds.join(', '),
                                  ),
                                  // REQ-CHAT-059: an animated "..." (BCTypingDots) replaces
                                  // the old static ellipsis so the indicator visibly
                                  // animates, not just appears/disappears.
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Flexible(
                                        child: Text(
                                          l10n.chatViewTypingIndicator(
                                            _typingLabel(c.typingUserIds),
                                          ),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: BCTokens.meta.copyWith(
                                            color: Theme.of(
                                              context,
                                            ).colorScheme.primary,
                                          ),
                                        ),
                                      ),
                                      BCTypingDots(
                                        style: BCTokens.meta.copyWith(
                                          color: Theme.of(
                                            context,
                                          ).colorScheme.primary,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              )
                            else if (c.roomTopic != null &&
                                c.roomTopic!.isNotEmpty)
                              Tooltip(
                                message: l10n.chatViewTapToViewFullTopic,
                                child: Semantics(
                                  button: true,
                                  label: l10n.chatViewRoomTopicLabel(
                                    c.roomTopic ?? '',
                                  ),
                                  child: Material(
                                    type: MaterialType.transparency,
                                    child: InkWell(
                                      onTap: _showRoomTopic,
                                      // REQ-THEME-037: the topic line was tappable at ~20px tall
                                      // (TAP TARGET TOO SMALL in chat_view captures) -- same shape
                                      // as the room name above: force the 48dp minimum.
                                      child: SizedBox(
                                        height: 48,
                                        child: ConstrainedBox(
                                          constraints: const BoxConstraints(
                                            minWidth: 48,
                                          ),
                                          child: ExcludeSemantics(
                                            child: Text(
                                              '$_syncingPrefix$_sendingPrefix${c.roomTopic}',
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: BCTokens.meta.copyWith(
                                                color: Theme.of(
                                                  context,
                                                ).colorScheme.onSurfaceVariant,
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              )
                            else if (_syncingPrefix.isNotEmpty ||
                                _sendingPrefix.isNotEmpty)
                              Semantics(
                                container: true,
                                tooltip: _memberTooltip,
                                child: Tooltip(
                                  message: _memberTooltip,
                                  excludeFromSemantics: true,
                                  child: Text(
                                    '$_syncingPrefix$_sendingPrefix',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: BCTokens.meta.copyWith(
                                      color: Theme.of(
                                        context,
                                      ).colorScheme.onSurfaceVariant,
                                    ),
                                  ),
                                ),
                              ),
                            if (mediaTotal > 0)
                              Padding(
                                padding: const EdgeInsets.only(top: 2),
                                child: withHoverTooltip(
                                  l10n.chatViewMediaJumpTooltip(
                                    _mediaBreakdown(media),
                                  ),
                                  Semantics(
                                    button: true,
                                    label: l10n.chatViewMediaJumpLabel(
                                      _mediaBreakdown(media),
                                    ),
                                    child: Material(
                                      type: MaterialType.transparency,
                                      child: InkWell(
                                        onTap: _jumpToNewestMedia,
                                        child: ExcludeSemantics(
                                          child: Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              if (media['m.image']! > 0)
                                                _mediaTypeChip(
                                                  BCIcons.image,
                                                  media['m.image']!,
                                                  l10n.chatViewPhotosCount(
                                                    media['m.image']!,
                                                  ),
                                                ),
                                              if (media['m.file']! > 0)
                                                _mediaTypeChip(
                                                  BCIcons.file,
                                                  media['m.file']!,
                                                  l10n.chatViewFilesCount(
                                                    media['m.file']!,
                                                  ),
                                                ),
                                              if (media['m.audio']! > 0)
                                                _mediaTypeChip(
                                                  BCIcons.mic,
                                                  media['m.audio']!,
                                                  l10n.chatViewVoicesCount(
                                                    media['m.audio']!,
                                                  ),
                                                ),
                                              if (media['m.video']! > 0)
                                                _mediaTypeChip(
                                                  BCIcons.video,
                                                  media['m.video']!,
                                                  l10n.chatViewVideosCount(
                                                    media['m.video']!,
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
                          ],
                          if (c.editing != null) ...[
                            const SizedBox(width: 8),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: Theme.of(
                                  context,
                                ).colorScheme.primaryContainer,
                                borderRadius: BorderRadius.circular(12),
                              ),
                              // REQ-MEDIA-044: matches the "Edit caption" vs "Edit"
                              // action-sheet wording (message_bubble.dart) — a media
                              // message's edit only ever changes its caption.
                              child: Text(
                                kMediaEditMsgTypes.contains(
                                      c.editing!.messageType,
                                    )
                                    ? l10n.chatViewEditingCaption
                                    : l10n.chatViewEditingLabel,
                                style: BCTokens.meta.copyWith(
                                  color: Theme.of(
                                    context,
                                  ).colorScheme.onPrimaryContainer,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
            ),
            // This AppBar's custom `leading` Row carries TWO
            // controls (back, room avatar) ≈ 84dp at the default chatAvatarSize.
            leadingWidth: roomHeaderLeadingWidth,
            leading: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (wideHeader)
                  const SizedBox(width: 16)
                else
                  withHoverTooltip(
                    l10n.chatViewShortcutBackToRooms,
                    Semantics(
                      button: true,
                      // REQ-THEME-036: no shortcut text to preserve, so the label
                      // reuses the tooltip's own words.
                      label: l10n.chatViewShortcutBackToRooms,
                      tooltip: l10n.chatViewShortcutBackToRooms,
                      excludeSemantics: true,
                      // REQ-PLAT-058: `excludeSemantics: true` above drops the
                      // descendant's OWN tap action along with its label, so without an
                      // explicit onTap this node is named and reachable but inert -- worse
                      // than unnamed, and invisible to any check that only looks for
                      // missing names. Measured on a running desktop build: this control
                      // reported actions=- and `activate "Back to rooms"` failed with
                      // "exposes no tap/longPress action". The action below is the SAME
                      // call the child runs, so the two cannot drift apart.
                      onTap: () => closeChat(context),
                      child: SizedBox(
                        width: 48,
                        height: 48,
                        child: IconButton(
                          icon: const BCIcon(BCIcons.arrowL),
                          tooltip: l10n.chatViewShortcutBackToRooms,
                          onPressed: () => closeChat(context),
                        ),
                      ),
                    ),
                  ),
                Tooltip(
                  message: l10n.chatViewOpenRoomSettingsTooltip,
                  child: Semantics(
                    button: true,
                    label: l10n.chatViewRoomAvatarSettingsLabel,
                    child: Material(
                      type: MaterialType.transparency,
                      shape: const CircleBorder(),
                      child: InkWell(
                        customBorder: const CircleBorder(),
                        onTap: () => context.push(
                          roomLocation(widget.roomId, suffix: '/settings'),
                        ),
                        // The room avatar is a control (it opens room
                        // settings) but measured 36x32dp — the visible
                        // circle — where Material requires 48dp. The
                        // hit-test area is forced to the minimum; the
                        // circle itself stays at the configured size.
                        child: SizedBox(
                          width: 48,
                          height: 48,
                          child: Center(
                            child: ExcludeSemantics(
                              child: BCAvatar(
                                // REQ-THEME-030 (FC #3299): user-configurable chat avatar
                                // size instead of a hardcoded radius.
                                radius: AppState().doubleOf(
                                  SettingKeys.chatAvatarSize,
                                ),
                                avatarUrl: c.roomAvatar,
                                name: c.roomName,
                                resolveMxc: _backend.resolveMxc,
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
            // ux-finding: with every always-on action present this header held
            // NINE fixed-48dp actions = 432dp in the AppBar-internal actions
            // Row — 72px of overflow on a 360dp phone (the third and largest
            // overflow in this header; the on-device report predated the
            // title/leading fixes and showed the same striped banner). Same
            // "scroll, not clip" remedy as the title row above and the
            // composer in chat_input.dart: below 600dp the actions are served
            // as ONE horizontally-scrollable tray, sized to leave the leading
            // slot plus ~120dp of title visible; at/above 600dp the list is
            // passed through exactly as it always was.
            actions: roomHeaderNarrow
                ? <Widget>[
                    SizedBox(
                      width: roomHeaderActionsBudget,
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: roomHeaderActions,
                        ),
                      ),
                    ),
                  ]
                : roomHeaderActions,
          ),
          body: Container(
            color: hasWallpaper ? null : bgColor,
            decoration: hasWallpaper
                ? BoxDecoration(
                    image: DecorationImage(
                      image: FileImage(wallpaperFile),
                      fit: BoxFit.cover,
                    ),
                  )
                : null,
            // REQ-PLAT-030: the wallpaper/background fill above bleeds
            // edge-to-edge (deliberately not SafeArea'd — that's the
            // desired look, matching Android's own edge-to-edge guidance),
            // but the actual message content must not sit under a display
            // cutout or a 3-button nav bar relocated to a side edge in
            // landscape (#2375) — Scaffold's `body` is not auto-inset by
            // system padding on its own (top is already excluded here since
            // an AppBar is present, hence `top: false`), so SafeArea is
            // needed on the content itself, not just the composer below it.
            child: SafeArea(
              top: false,
              child: Column(
                children: [
                  if (c.isEncrypted && !c.selectionMode)
                    _EncryptionStrip(wide: wideHeader),
                      c.isConfirmedUnencrypted && !_unencryptedBannerDismissed
                        ? Semantics(
                          container: true,
                          explicitChildNodes: true,
                          child: Padding(
                            padding: EdgeInsets.zero,
                            child: Tooltip(
                              message: l10n.chatViewUnencryptedBannerText,
                              child: Container(
                                width: double.infinity,
                                constraints: const BoxConstraints(
                                  minHeight: 48,
                                ),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 12,
                                ),
                                decoration: BoxDecoration(
                                  // REQ-THEME-037 (desktop audit): this banner's background
                                  // was half transparent, so the timeline scrolling
                                  // underneath showed through it and the notice read as
                                  // lying ON TOP of the first message -- the top of the
                                  // bubble looked cut in half by it. A notice about the room
                                  // is not a scrim over the conversation, so it is opaque now.
                                  color:
                                      theme.colorScheme.surfaceContainerHighest,
                                  border: Border(
                                    bottom: BorderSide(
                                      color: theme.dividerColor,
                                    ),
                                  ),
                                ),
                                child: Row(
                                  children: [
                                    BCIcon(
                                      BCIcons.lockOpen,
                                      size: 14,
                                      color: theme.colorScheme.onSurfaceVariant,
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Text(
                                        l10n.chatViewUnencryptedBannerText,
                                        style: TextStyle(
                                          fontSize: 11,
                                          color: theme
                                              .colorScheme
                                              .onSurfaceVariant,
                                        ),
                                      ),
                                    ),
                                    Semantics(
                                      label: l10n.chatViewGotIt,
                                      button: true,
                                      onTap: _dismissUnencryptedBanner,
                                      excludeSemantics: true,
                                      child: InkWell(
                                        onTap: _dismissUnencryptedBanner,
                                        borderRadius: BorderRadius.circular(8),
                                        child: ConstrainedBox(
                                          constraints: const BoxConstraints(
                                            minWidth: 48,
                                            minHeight: 48,
                                          ),
                                          child: Center(
                                            child: Padding(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                    horizontal: 6,
                                                  ),
                                              child: ExcludeSemantics(
                                                child: Text(
                                                  l10n.chatViewGotIt,
                                                  style: TextStyle(
                                                    fontSize: 11,
                                                    fontWeight: FontWeight.w600,
                                                    color: theme
                                                        .colorScheme
                                                        .primary,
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
                              ),
                            ),
                          ),
                        )
                        : const SizedBox.shrink(),
                  Expanded(child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 800),
                  child: Column(
                    children: [
                      // REQ-ROOM-014: `m.room.tombstone` — a clear, easy-to-find button
                      // to follow the room upgrade to its successor, rather than a
                      // buried setting or nothing at all.
                      if (c.tombstoneReplacementRoomId != null)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
                          child: Tooltip(
                            message: l10n.chatViewTombstoneTooltip,
                            child: Container(
                              width: double.infinity,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 8,
                              ),
                              decoration: BoxDecoration(
                                color: theme.colorScheme.errorContainer
                                    .withValues(alpha: 0.5),
                                borderRadius: BorderRadius.circular(12),
                              ),
                              child: Row(
                                children: [
                                  Icon(
                                    Icons.upgrade_outlined,
                                    size: 16,
                                    color: theme.colorScheme.onErrorContainer,
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      c.tombstoneMessage?.isNotEmpty == true
                                          ? c.tombstoneMessage!
                                          : l10n.chatViewTombstoneFallback,
                                      style: TextStyle(
                                        fontSize: 12,
                                        color:
                                            theme.colorScheme.onErrorContainer,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  FilledButton.tonal(
                                    onPressed: () async {
                                      // REQ-CHAT-085: a failed join shows the
                                      // error and does not navigate.
                                      String? target;
                                      try {
                                        target = await c.followRoomUpgrade();
                                      } catch (e) {
                                        if (mounted) showError(e);
                                        return;
                                      }
                                      if (!context.mounted) return;
                                      if (target != null)
                                        context.go(roomLocation(target));
                                    },
                                    style: FilledButton.styleFrom(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 12,
                                      ),
                                      minimumSize: Size.zero,
                                    ),
                                    child: Text(
                                      l10n.chatViewGoToNewRoom,
                                      style: const TextStyle(fontSize: 12),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      // REQ-MISC-026: the timeline below was recovered from the local
                      // event cache because the live /messages fetch failed (e.g.
                      // offline) — say so, rather than letting it look like an
                      // ordinary, fully up-to-date load. Low-emphasis (not the error
                      // color used for the tombstone banner above): this is a
                      // successful, if stale, load, not a failure.
                      if (c.showingCachedMessages && c.events.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
                          child: Container(
                            width: double.infinity,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 8,
                            ),
                            decoration: BoxDecoration(
                              color: theme.colorScheme.surfaceContainerHighest,
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Row(
                              children: [
                                BCIcon(
                                  BCIcons.cloudOff,
                                  size: 16,
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    l10n.chatViewShowingCachedMessages,
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: theme.colorScheme.onSurfaceVariant,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      if (c.searchMode)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
                          // The field is built in ONE shape for the whole time the search
                          // panel is open. Swapping the subtree on the first typed
                          // character — Tooltip while empty, bare field afterwards —
                          // rebuilt the TextField's element, and the IME connection
                          // behind it died with the old one: measured on Android, nine
                          // characters sent with `adb input text` left four in the field
                          // (`PROB`) and then stopped accepting keys while the field
                          // still reported focus. A widget whose identity changes on the
                          // first keystroke is a widget that loses the keyboard it was
                          // already talking to, the same failure the login wizard had
                          // (dd44703). The tooltip now hangs off the empty state below
                          // instead, which changes nothing about this element's shape.
                          child: searchField,
                        ),
                      if (c.searchMode)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(8, 2, 8, 0),
                          child: Text(
                            l10n.chatViewSearchingLoadedCount(
                              _ctrl.events.length,
                            ),
                            style: TextStyle(
                              fontSize: 11,
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                      if (c.searchMode)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(8, 2, 8, 0),
                          child: Text(
                            l10n.chatViewRoomPrefixed(
                              _roomAlias ?? c.roomName ?? widget.roomId,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11,
                              fontStyle: FontStyle.italic,
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                      if (c.searchMode)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(8, 2, 8, 0),
                          child: Text(
                            l10n.chatViewMatchesInChat(matchEvents.length),
                            style: TextStyle(
                              fontSize: 11,
                              fontStyle: FontStyle.italic,
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                      if (c.searchMode &&
                          matchEvents.isNotEmpty &&
                          _unreadSearchMatchCount > 0)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(8, 2, 8, 0),
                          child: Text(
                            l10n.chatViewUnreadMatchesHint(
                              _unreadSearchMatchCount,
                              matchEvents.length,
                            ),
                            style: TextStyle(
                              fontSize: 11,
                              fontStyle: FontStyle.italic,
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                      // REQ-FIND-016: the local search above only ever covers the
                      // currently-loaded page(s) of timeline. This row surfaces what
                      // the server's own full-history search additionally found —
                      // never shown for an encrypted room (ChatController.isEncrypted;
                      // see historyMatches's own doc comment for why) — and degrades to
                      // nothing at all, not an error, when the homeserver doesn't
                      // support server-side search.
                      if (c.searchMode &&
                          c.searchQuery.isNotEmpty &&
                          !c.isEncrypted)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(8, 2, 8, 0),
                          child: c.historySearchLoading
                              ? Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    SizedBox(
                                      width: 10,
                                      height: 10,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 1.5,
                                        color:
                                            theme.colorScheme.onSurfaceVariant,
                                      ),
                                    ),
                                    const SizedBox(width: 6),
                                    Text(
                                      l10n.chatViewSearchingHistory,
                                      style: TextStyle(
                                        fontSize: 11,
                                        fontStyle: FontStyle.italic,
                                        color:
                                            theme.colorScheme.onSurfaceVariant,
                                      ),
                                    ),
                                  ],
                                )
                              : c.historyMatches.isNotEmpty
                              ? InkWell(
                                  onTap: () =>
                                      _showHistoryMatches(c.historyMatches),
                                  child: Text(
                                    l10n.chatViewHistoryMatchesCount(
                                      c.historyMatches.length,
                                    ),
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w600,
                                      decoration: TextDecoration.underline,
                                      color: theme.colorScheme.primary,
                                    ),
                                  ),
                                )
                              : const SizedBox.shrink(),
                        ),
                      // The banner may only appear once this room has synced at least
                      // once. Before the first successful sync the room simply has not
                      // connected yet — the initial sync window — and `_syncOnline` starts
                      // false, so an ungated check printed "Sending disabled · offline" at
                      // ~+2s and hid it again at ~+27s when the first sync landed, with the
                      // network never down. `_initialSyncDone` is set by the first sync, so it
                      // is exactly the "we have been online at least once" gate. There is
                      // deliberately no "synced just now" counterpart: a status that is
                      // true all the time is noise, only a real lapse is shown.
                      // It stands ABOVE the message list, not by the composer. The
                      // list is bottom-anchored (reverse), so a line that comes or
                      // goes under it moves every bubble: the connection dropped
                      // just as "Cancel upload" was pressed, the bubble jumped up
                      // by the height of this line and the press missed the
                      // button. Above the list only the far edge of the viewport
                      // moves and the bubbles stay under the pointer.
                      if (!_syncOnline &&
                          !_ctrl.loading &&
                          _initialSyncDone &&
                          !_resyncPending)
                        // REQ-THEME-040: sync status flips between this and the
                        // "synced" line below without the user re-requesting it.
                        Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          child: Material(
                            color: theme.colorScheme.surfaceContainerLowest,
                            borderRadius: BorderRadius.circular(12),
                            child: Semantics(
                              liveRegion: true,
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 4,
                                ),
                                child: Align(
                                  alignment: Alignment.centerLeft,
                                  child: Tooltip(
                                    message: l10n.chatViewNoSyncActivityTooltip,
                                    child: Text(
                                      l10n.chatViewSendingDisabledOffline,
                                      style: TextStyle(
                                        fontSize: 11,
                                        color:
                                            theme.colorScheme.onSurfaceVariant,
                                        fontStyle: FontStyle.italic,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      Expanded(
                        key: ChatKeys.timelineBox,
                        child: Stack(
                          children: [
                            Positioned.fill(
                              child: c.events.isEmpty && c.loading
                                  ? Center(
                                      child: Column(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          const CircularProgressIndicator(),
                                          const SizedBox(height: 12),
                                          Text(l10n.loadingMessages),
                                        ],
                                      ),
                                    )
                                  // REQ-ROOM-014: a failed load (e.g. an unsupported/unknown
                                  // room version) previously rendered the exact same "No
                                  // messages yet" empty state as a genuinely-empty room —
                                  // this branch shows what actually went wrong instead.
                                  : events.isEmpty &&
                                        c.loadError != null &&
                                        c.searchQuery.isEmpty
                                  ? Center(
                                      child: Column(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          BCIcon(
                                            BCIcons.alert,
                                            size: 48,
                                            color: theme.colorScheme.error,
                                          ),
                                          const SizedBox(height: 8),
                                          Padding(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 24,
                                            ),
                                            child: Text(
                                              c.loadError!,
                                              textAlign: TextAlign.center,
                                              style: TextStyle(
                                                color: theme
                                                    .colorScheme
                                                    .onSurfaceVariant,
                                              ),
                                            ),
                                          ),
                                          const SizedBox(height: 8),
                                          TextButton.icon(
                                            onPressed: c.loadMessages,
                                            icon: const BCIcon(
                                              BCIcons.refresh,
                                              size: 16,
                                            ),
                                            label: Text(l10n.retry),
                                          ),
                                        ],
                                      ),
                                    )
                                  : events.isEmpty
                                  ? Center(
                                      child: Column(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          BCIcon(
                                            c.searchQuery.isNotEmpty
                                                ? BCIcons.searchOff
                                                : BCIcons.thread,
                                            size: 48,
                                            color: theme
                                                .colorScheme
                                                .onSurfaceVariant,
                                          ),
                                          const SizedBox(height: 8),
                                          Text(
                                            c.searchQuery.isNotEmpty
                                                ? l10n.chatViewNoResults
                                                : l10n.chatViewNoMessagesYetSayHi,
                                            style: TextStyle(
                                              color: theme
                                                  .colorScheme
                                                  .onSurfaceVariant,
                                            ),
                                          ),
                                          const SizedBox(height: 4),
                                          Text(
                                            c.searchQuery.isNotEmpty
                                                ? l10n.chatViewTryFewerWords
                                                : l10n.chatViewTypeMessageBelowHint,
                                            style: TextStyle(
                                              fontSize: 12,
                                              color: theme
                                                  .colorScheme
                                                  .onSurfaceVariant,
                                            ),
                                          ),
                                          if (c.searchQuery.isEmpty) ...[
                                            const SizedBox(height: 8),
                                            Text(
                                              _emptyRoomSummary,
                                              style: TextStyle(
                                                fontSize: 12,
                                                color: theme
                                                    .colorScheme
                                                    .onSurfaceVariant,
                                              ),
                                            ),
                                            if (_isDirectRoom) ...[
                                              const SizedBox(height: 8),
                                              Text(
                                                l10n.chatViewInviteSomeoneToJoin,
                                                style: TextStyle(
                                                  fontSize: 12,
                                                  color: theme
                                                      .colorScheme
                                                      .onSurfaceVariant,
                                                ),
                                              ),
                                            ],
                                          ],
                                        ],
                                      ),
                                    )
                                  : ShaderMask(
                                      // A bubble scrolled half under the header
                                      // would leave its lower strip as a blank
                                      // card on the page: the top edge of the
                                      // list fades out instead.
                                      blendMode: BlendMode.dstIn,
                                      shaderCallback: (bounds) =>
                                          const LinearGradient(
                                            begin: Alignment.topCenter,
                                            end: Alignment.bottomCenter,
                                            colors: [
                                              Color(0x00000000),
                                              Color(0xFFFFFFFF),
                                            ],
                                            stops: [0.0, 1.0],
                                          ).createShader(
                                            Rect.fromLTWH(
                                              bounds.left,
                                              bounds.top,
                                              bounds.width,
                                              bounds.height < 24
                                                  ? bounds.height
                                                  : 24,
                                            ),
                                          ),
                                      child: Semantics(
                                        identifier: ChatIds.messageList,
                                        container: true,
                                        child: BCFirstFrameList(
                                          generation: widget.roomId,
                                          controller: _scrollController,
                                          // Full-size media previews are tall:
                                          // the default 250px cache kept the
                                          // first of several off the build
                                          // window, so its semantics never
                                          // existed for a screen reader.
                                          cacheExtent: 2000,
                                          findChildIndexCallback: (key) {
                                            if (key is! ValueKey<String>)
                                              return null;
                                            final i = events.indexWhere(
                                              (e) => e.id == key.value,
                                            );
                                            return i < 0 ? null : i;
                                          },
                                          padding: compactMode
                                              ? const EdgeInsets.only(
                                                  top: 2,
                                                  bottom: 2,
                                                )
                                              : const EdgeInsets.only(
                                                  top: 8,
                                                  bottom: 8,
                                                ),
                                          itemCount:
                                              events.length +
                                              (c.loadingMore || c.hasMore
                                                  ? 1
                                                  : 0),
                                          itemBuilder: (context, index) {
                                            if (index == events.length) {
                                              if (c.loadingMore) {
                                                return Padding(
                                                  padding: const EdgeInsets.all(
                                                    16,
                                                  ),
                                                  child: Center(
                                                    child: Column(
                                                      mainAxisSize:
                                                          MainAxisSize.min,
                                                      children: [
                                                        const SizedBox(
                                                          width: 24,
                                                          height: 24,
                                                          child:
                                                              CircularProgressIndicator(
                                                                strokeWidth: 2,
                                                              ),
                                                        ),
                                                        const SizedBox(
                                                          height: 8,
                                                        ),
                                                        Text(
                                                          l10n.chatViewLoadingEarlier,
                                                        ),
                                                      ],
                                                    ),
                                                  ),
                                                );
                                              }
                                              return Padding(
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                      vertical: 8,
                                                    ),
                                                child: Column(
                                                  children: [
                                                    Tooltip(
                                                      message: l10n
                                                          .chatViewLoadMoreHistoryTooltip,
                                                      child: TextButton.icon(
                                                        onPressed: c.loadMore,
                                                        icon: const BCIcon(
                                                          BCIcons.history,
                                                          size: 16,
                                                        ),
                                                        label: Text(
                                                          l10n.chatViewLoadEarlier,
                                                        ),
                                                      ),
                                                    ),
                                                    const SizedBox(height: 2),
                                                    Text(
                                                      l10n.chatViewMessagesLoadAutomatically,
                                                      style: TextStyle(
                                                        fontSize: 11,
                                                        fontStyle:
                                                            FontStyle.italic,
                                                        color: theme
                                                            .colorScheme
                                                            .onSurfaceVariant,
                                                      ),
                                                    ),
                                                  ],
                                                ),
                                              );
                                            }
                                            final event = events[index];
                                            final outgoing = c.isOutgoing(
                                              event,
                                            );
                                            final eventReactions =
                                                reactions[event.id] ?? [];
                                            final isImage =
                                                event.messageType ==
                                                    'm.image' ||
                                                event.messageType ==
                                                    'm.sticker';
                                            final imageUrlRaw = event
                                                .content?['url']
                                                ?.toString();
                                            final imageUrl = imageUrlRaw != null
                                                ? _backend.resolveMxc(
                                                    imageUrlRaw,
                                                  )
                                                : null;
                                            // Encrypted attachment (content.file) instead of a
                                            // plain content.url — see BCMessageBubble.imageFile.
                                            final imageFileRaw =
                                                event.content?['file'];
                                            final imageFile =
                                                imageFileRaw is Map
                                                ? Map<String, dynamic>.from(
                                                    imageFileRaw,
                                                  )
                                                : null;

                                            final prevEvent =
                                                index + 1 < events.length
                                                ? events[index + 1]
                                                : null;
                                            final showDayDivider =
                                                prevEvent != null &&
                                                !isSameDay(
                                                  prevEvent.originServerTs,
                                                  event.originServerTs,
                                                );
                                            final grouped =
                                                prevEvent != null &&
                                                prevEvent.senderId ==
                                                    event.senderId &&
                                                !outgoing &&
                                                event.originServerTs -
                                                        prevEvent
                                                            .originServerTs <
                                                    15 * 60 * 1000;
                                            final showReadMarker =
                                                c.fullyRead != null &&
                                                event.id == c.fullyRead;
                                            final stickerSize = AppState()
                                                .doubleOf(
                                                  SettingKeys.stickerSize,
                                                );
                                            final size = stickerSize > 0
                                                ? stickerSize
                                                : 100.0;
                                            final bubble = BCMessageBubble(
                                              event: event,
                                              roomId: widget.roomId,
                                              outgoing: outgoing,
                                              encrypted: c.eventIsEncrypted(
                                                event,
                                              ),
                                              deliveryState: outgoing
                                                  ? deliveryStateOf(
                                                      event,
                                                      c.events,
                                                      ownId: c.userId,
                                                      readUpToEventId:
                                                          c.readUpToEventId,
                                                    )
                                                  : BCDeliveryState.sent,
                                              canRedactOthers:
                                                  c.canRedactOthers,
                                              isDirectRoom: _isDirectRoom,
                                              // REQ-EMOJI-006/REQ-EMOJI-019: this room's
                                              // MSC2545 custom-emoji pack (loaded proactively
                                              // by ChatController.loadRoomInfo, not only when
                                              // the sticker picker happens to be opened), so
                                              // a `:shortcode:` in this message's body can
                                              // resolve to a real inline image.
                                              customEmoji: c.customEmoji,
                                              grouped: grouped,
                                              selected: c.selected.contains(
                                                event.id,
                                              ),
                                              reactions: eventReactions,
                                              onMessageTap: c.selectionMode
                                                  ? () => c.toggleSelection(
                                                      event.id,
                                                    )
                                                  : null,
                                              // REQ-CHAT-033: hover checkbox — enters
                                              // selection mode and selects this message in
                                              // one action. Only offered while not already
                                              // in selection mode (onMessageTap above is
                                              // then non-null, and BCMessageBubble ignores
                                              // onHoverSelect whenever it is).
                                              onHoverSelect: c.selectionMode
                                                  ? null
                                                  : () {
                                                      setState(
                                                        () => c.selectionMode =
                                                            true,
                                                      );
                                                      c.toggleSelection(
                                                        event.id,
                                                      );
                                                    },
                                              onPollVote:
                                                  event.eventType ==
                                                      'm.poll.start'
                                                  ? (answerId) async {
                                                      // REQ-CHAT-085
                                                      try {
                                                        await c.votePoll(
                                                          event,
                                                          answerId,
                                                        );
                                                      } catch (e) {
                                                        if (mounted)
                                                          showError(e);
                                                      }
                                                    }
                                                  : null,
                                              // A failed own send is held by the core:
                                              // Retry is offered only for a `queued-<txn>`
                                              // bubble the core marked can_retry, and is
                                              // the core's retry of that txn; the app
                                              // never resends a copy itself.
                                              onRetry:
                                                  event.status !=
                                                      BCEventStatus.error
                                                  ? null
                                                  : event.id.startsWith(
                                                      'queued-',
                                                    )
                                                  // A wedged send the core still
                                                  // holds: Retry is the core's call
                                                  // (canRetry), and it re-sends the
                                                  // same queue request, never a
                                                  // second copy.
                                                  ? (event.canRetry
                                                        ? () => c.retryPending(
                                                            event.id.substring(
                                                              'queued-'.length,
                                                            ),
                                                          )
                                                        : null)
                                                  : null,
                                              onReport: () =>
                                                  _reportMessage(event),
                                              onViewProfile: () =>
                                                  _showProfile(event.senderId),
                                              searchHighlight: c.searchMode
                                                  ? c.searchQuery
                                                  : null,
                                              isImage: isImage,
                                              imageUrl: imageUrl,
                                              imageFile: imageFile,
                                              autoLoadImage: AppState().boolOf(
                                                SettingKeys.autoImages,
                                              ),
                                              showCaptions: AppState().boolOf(
                                                SettingKeys.showCaptions,
                                              ),
                                              senderAvatarUrl:
                                                  _memberAvatars[event
                                                      .senderId],
                                              senderDisplayName:
                                                  _memberNames[event.senderId],
                                              memberNames: _memberNames,
                                              senderPresence:
                                                  _memberPresence[event
                                                      .senderId],
                                              // REQ-CHAT-056: every link in the message gets its
                                              // own preview card, not just the first.
                                              ogDataList:
                                                  AppState().boolOf(
                                                    SettingKeys.linkPreviews,
                                                  )
                                                  ? (c.ogCache[event.id] ??
                                                        const [])
                                                  : const [],
                                              resolveMxc: _backend.resolveMxc,
                                              // REQ-EMOJI-005: toggleReaction adds the reaction on the
                                              // first tap and redacts the user's own matching one on the
                                              // second, instead of always sending a duplicate.
                                              onReact: (r) => c.toggleReaction(
                                                event.id,
                                                r,
                                                onError: showError,
                                              ),
                                              // Discard of a failed own send goes to the
                                              // core (abort by txn); no redaction.
                                              onDelete:
                                                  event.status ==
                                                      BCEventStatus.error
                                                  ? () => c.discardFailedSend(
                                                      event,
                                                    )
                                                  : () => _deleteMessage(event),
                                              onCancelUpload:
                                                  outgoing &&
                                                      isAttachmentMsgtype(
                                                        event.messageType,
                                                      ) &&
                                                      (event.status ==
                                                              BCEventStatus
                                                                  .sending ||
                                                          event.status ==
                                                              BCEventStatus
                                                                  .queued)
                                                  ? () => c.cancelUpload(event)
                                                  : null,
                                              onReply: () => _startReply(event),
                                              onReplyPrivate: () =>
                                                  _replyPrivate(event),
                                              onEdit: () => _startEdit(event),
                                              onForward: () =>
                                                  _forwardEvent(event),
                                              onTranslate: () =>
                                                  _translateEvent(event),
                                              onPin: () => _togglePin(event.id),
                                              onHideForMe: () =>
                                                  _hideForMe(event),
                                              // REQ-CHAT-023: per-message pinned badge — see
                                              // BCMessageBubble.isPinned's doc comment for
                                              // why this didn't exist before.
                                              isPinned: c.visiblePinnedEventIds
                                                  .contains(event.id),
                                              threadReplyCount:
                                                  threadReplyCountOf(
                                                    event,
                                                    threadGroups[event.id] ??
                                                        const [],
                                                  ),
                                              threadLastReply:
                                                  threadLastReplyOf(
                                                    event,
                                                    threadGroups[event.id] ??
                                                        const [],
                                                  ),
                                              threadLastReplySenderName:
                                                  _threadLastSenderName(
                                                    event,
                                                    threadGroups[event.id] ??
                                                        const [],
                                                  ),
                                              threadUnreadCount:
                                                  threadUnreadCountOf(
                                                    total: threadReplyCountOf(
                                                      event,
                                                      threadGroups[event.id] ??
                                                          const [],
                                                    ),
                                                    seen: ThreadSeen.seenCount(
                                                      event.id,
                                                    ),
                                                    participated: event
                                                        .threadSummaryParticipated,
                                                  ),
                                              onOpenThread: () =>
                                                  _openThread(event),
                                              // Touch entry point into the selection mode that the
                                              // app bar's button already toggles: long press stays
                                              // with reactions, and selecting comes from the same
                                              // sheet. The long-pressed message is pre-selected, so
                                              // the mode opens on something rather than on an empty
                                              // header.
                                              onStartSelection: () {
                                                if (!c.selectionMode) {
                                                  setState(() {
                                                    c.selectionMode = true;
                                                    c.selected.clear();
                                                  });
                                                }
                                                c.toggleSelection(event.id);
                                                _focusNode.requestFocus();
                                              },
                                              lookupEvent: (id) {
                                                for (final e in c.events) {
                                                  if (e.id == id) return e;
                                                }
                                                return null;
                                              },
                                              onReplyTap: _scrollToEvent,
                                              // REQ-CHAT-039: a matrix.to permalink tapped
                                              // inside a message, naming an event in this same
                                              // room, jumps (with pagination if needed)
                                              // instead of navigating — see
                                              // BCMessageBubble.onJumpToEvent's own doc
                                              // comment for why this has to be re-armable
                                              // rather than routed through context.go().
                                              onJumpToEvent: jumpToEvent,
                                              stickerMaxExtent: size,
                                            );
                                            Widget messageWidget = bubble;
                                            if (event.id == _highlightedId) {
                                              messageWidget = Container(
                                                decoration: BoxDecoration(
                                                  color: theme
                                                      .colorScheme
                                                      .primary
                                                      .withValues(alpha: 0.15),
                                                  borderRadius:
                                                      BorderRadius.circular(12),
                                                ),
                                                child: messageWidget,
                                              );
                                            }
                                            if (outgoing) {
                                              messageWidget = Container(
                                                decoration: BoxDecoration(
                                                  color:
                                                      theme.colorScheme.surface,
                                                  borderRadius:
                                                      BorderRadius.horizontal(
                                                        left: Radius.circular(
                                                          4,
                                                        ),
                                                      ),
                                                ),
                                                child: messageWidget,
                                              );
                                            }
                                            if (showDayDivider) {
                                              messageWidget = Container(
                                                decoration: BoxDecoration(
                                                  color: theme
                                                      .colorScheme
                                                      .primary
                                                      .withValues(alpha: 0.05),
                                                  borderRadius:
                                                      BorderRadius.circular(12),
                                                ),
                                                child: messageWidget,
                                              );
                                            }
                                            // Keyed by event id, not by index: indices shift
                                            // whenever a page is prepended, and a jump that
                                            // resolved to the wrong row would be worse than one
                                            // that did not resolve at all.
                                            //
                                            // The row's identity in the list is a ValueKey (with
                                            // [findChildIndexCallback] below), not the GlobalKey:
                                            // a GlobalKey row re-inserted at a shifted index moved
                                            // its semantics nodes under a different parent, which
                                            // the Windows accessibility bridge does not survive.
                                            // The GlobalKey for jumping sits on the row's inner
                                            // Column, so it never leaves its row.
                                            return KeyedSubtree(
                                              key: ValueKey<String>(event.id),
                                              // B4: this timeline row is full width (a
                                              // ListView gives each item a tight cross-axis
                                              // constraint), so aligning the row's children by
                                              // `outgoing` lands an outgoing bubble on the
                                              // right edge and an incoming one on the left,
                                              // instead of both floating in the middle of a
                                              // centred row.
                                              child: Column(
                                                key: _timelineRowKeys
                                                    .putIfAbsent(
                                                      event.id,
                                                      GlobalKey.new,
                                                    ),
                                                crossAxisAlignment: outgoing
                                                    ? CrossAxisAlignment.end
                                                    : CrossAxisAlignment.start,
                                                children: [
                                                  if (showDayDivider)
                                                    _dayDivider(event),
                                                  if (showReadMarker)
                                                    Column(
                                                      children: [
                                                        // Same `_jumpToFirstUnreadFromMarker` action as the
                                                        // already-keyboard-accessible InkWell pill just below
                                                        // (a sibling, not a nested ancestor/descendant of it —
                                                        // unlike the marked-unread pill's skipped case above,
                                                        // there's no nested-focusable concern here).
                                                        Semantics(
                                                          button: true,
                                                          label: l10n
                                                              .chatViewReadUpToHereLabel,
                                                          child: Material(
                                                            type: MaterialType
                                                                .transparency,
                                                            child: InkWell(
                                                              onTap:
                                                                  _jumpToFirstUnreadFromMarker,
                                                              child: ExcludeSemantics(
                                                                child: Tooltip(
                                                                  message: l10n
                                                                      .chatViewReadUpToHereTooltip,
                                                                  child:
                                                                      BCReadMarkerDivider(),
                                                                ),
                                                              ),
                                                            ),
                                                          ),
                                                        ),
                                                        Center(
                                                          child: Tooltip(
                                                            message: l10n
                                                                .chatViewJumpFirstUnreadFullTooltip,
                                                            child: Material(
                                                              color: theme
                                                                  .colorScheme
                                                                  .surfaceContainerHigh
                                                                  .withValues(
                                                                    alpha: 0.9,
                                                                  ),
                                                              borderRadius:
                                                                  BorderRadius.circular(
                                                                    14,
                                                                  ),
                                                              child: InkWell(
                                                                borderRadius:
                                                                    BorderRadius.circular(
                                                                      14,
                                                                    ),
                                                                onTap:
                                                                    _jumpToFirstUnreadFromMarker,
                                                                child: Padding(
                                                                  padding:
                                                                      const EdgeInsets.symmetric(
                                                                        horizontal:
                                                                            10,
                                                                        vertical:
                                                                            4,
                                                                      ),
                                                                  child: Row(
                                                                    mainAxisSize:
                                                                        MainAxisSize
                                                                            .min,
                                                                    children: [
                                                                      BCIcon(
                                                                        BCIcons.arrowD,
                                                                        size:
                                                                            14,
                                                                        color: theme
                                                                            .colorScheme
                                                                            .primary,
                                                                      ),
                                                                      const SizedBox(
                                                                        width:
                                                                            4,
                                                                      ),
                                                                      Text(
                                                                        // No count
                                                                        // here: the
                                                                        // unread
                                                                        // number has
                                                                        // ONE home on
                                                                        // this screen,
                                                                        // the app-bar
                                                                        // subtitle's
                                                                        // '· N unread'
                                                                        // ([_subtitleSuffix]).
                                                                        // This pill is a
                                                                        // marker and a
                                                                        // jump target,
                                                                        // so it says
                                                                        // where the
                                                                        // boundary is,
                                                                        // not how many
                                                                        // messages sit
                                                                        // above it.
                                                                        l10n.chatViewNewMessageTooltip,
                                                                        style: TextStyle(
                                                                          fontSize:
                                                                              11,
                                                                          color: theme
                                                                              .colorScheme
                                                                              .primary,
                                                                          fontWeight:
                                                                              FontWeight.w600,
                                                                        ),
                                                                      ),
                                                                    ],
                                                                  ),
                                                                ),
                                                              ),
                                                            ),
                                                          ),
                                                        ),
                                                      ],
                                                    ),
                                                  HoverReactionBar(
                                                    outgoing: outgoing,
                                                    reactingToBody:
                                                        event.caption ??
                                                        event.body,
                                                    // REQ-EMOJI-005: toggleReaction adds the reaction on the
                                                    // first tap and redacts the user's own matching one on the
                                                    // second, instead of always sending a duplicate.
                                                    onReact: (r) =>
                                                        c.toggleReaction(
                                                          event.id,
                                                          r,
                                                          onError: showError,
                                                        ),
                                                    onReply: () =>
                                                        _startReply(event),
                                                    onReplyPrivate: () =>
                                                        _replyPrivate(event),
                                                    onCopy: () {
                                                      final body = event.body;
                                                      if (body != null &&
                                                          body.isNotEmpty) {
                                                        Clipboard.setData(
                                                          ClipboardData(
                                                            text: body,
                                                          ),
                                                        );
                                                        ScaffoldMessenger.of(
                                                          context,
                                                        ).showSnackBar(
                                                          SnackBar(
                                                            content: Text(
                                                              l10n.chatViewMessageCopied,
                                                            ),
                                                          ),
                                                        );
                                                      } else {
                                                        Clipboard.setData(
                                                          ClipboardData(
                                                            text: permalinkFor(
                                                              widget.roomId,
                                                              event.id,
                                                            ),
                                                          ),
                                                        );
                                                        ScaffoldMessenger.of(
                                                          context,
                                                        ).showSnackBar(
                                                          SnackBar(
                                                            content: Text(
                                                              l10n.chatViewPermalinkCopied,
                                                            ),
                                                          ),
                                                        );
                                                      }
                                                    },
                                                    child: messageWidget,
                                                  ),
                                                ],
                                              ),
                                            );
                                          },
                                        ),
                                      ),
                                    ),
                            ),
                            // REQ-CHAT-040: the sticky-day label and the scroll-%
                            // FAB are Positioned inside the list Stack, so without
                            // a substrate they render directly over message bubbles
                            // and the text merges into the bubble underneath.  The
                            // panel below is painted first (i.e. behind the two
                            // pills) and gives them a solid backdrop so neither the
                            // "▲ N%" label nor the sticky day label ever overlaps
                            // bubble content.
                            if (_showScrollFab && c.filteredEvents.isNotEmpty)
                              Positioned(
                                top: 6,
                                left: 0,
                                right: 0,
                                child: Center(
                                  child: Material(
                                    color: theme
                                        .colorScheme
                                        .surfaceContainerLowest,
                                    elevation: 2,
                                    shadowColor: theme.colorScheme.shadow
                                        .withValues(alpha: 0.15),
                                    borderRadius: BorderRadius.circular(18),
                                    child: const SizedBox(
                                      width: 220,
                                      height: 52,
                                    ),
                                  ),
                                ),
                              ),
                            if (_showScrollFab && c.filteredEvents.isNotEmpty)
                              Positioned(
                                top: 8,
                                left: 0,
                                right: 0,
                                child: Center(
                                  child: Material(
                                    color:
                                        theme.colorScheme.surfaceContainerHigh,
                                    borderRadius: BorderRadius.circular(14),
                                    child: Semantics(
                                      button: true,
                                      label: _stickyDayLabel(
                                        _ctrl.events.first.originServerTs,
                                      ),
                                      child: InkWell(
                                        borderRadius: BorderRadius.circular(14),
                                        onTap: () => _scrollToEvent(
                                          _ctrl.events.first.id,
                                        ),
                                        child: ConstrainedBox(
                                          constraints: const BoxConstraints(
                                            minWidth: 48,
                                            minHeight: 48,
                                          ),
                                          child: Padding(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 12,
                                              vertical: 4,
                                            ),
                                            child: Text(
                                              _stickyDayLabel(
                                                _ctrl
                                                    .events
                                                    .first
                                                    .originServerTs,
                                              ),
                                              style: TextStyle(
                                                fontSize: 11,
                                                color: theme
                                                    .colorScheme
                                                    .onSurfaceVariant,
                                                fontWeight: FontWeight.w600,
                                                letterSpacing: 0.2,
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            if (_showScrollFab)
                              Positioned(
                                top: 44,
                                left: 0,
                                right: 0,
                                child: Center(
                                  child: Semantics(
                                    label: _scrollLabel,
                                    button: true,
                                    onTap: _jumpToLatest,
                                    child: Material(
                                      color: theme.colorScheme.inverseSurface,
                                      borderRadius: BorderRadius.circular(14),
                                      child: ConstrainedBox(
                                        constraints: const BoxConstraints(
                                          minHeight: 48,
                                          minWidth: 48,
                                        ),
                                        child: ExcludeSemantics(
                                          child: InkWell(
                                            borderRadius: BorderRadius.circular(
                                              14,
                                            ),
                                            onTap: _jumpToLatest,
                                            child: Padding(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                    horizontal: 12,
                                                    vertical: 6,
                                                  ),
                                              // BCHoverTip: a Tooltip under ExcludeSemantics
                                              // has no node, so its overlay node would be
                                              // sent without a parent (engine NOT_IN_TREE).
                                              child: BCHoverTip(
                                                message: l10n
                                                    .chatViewUnreadMessagesBelowTooltip,
                                                child: ExcludeSemantics(
                                                  child: Text(
                                                    _scrollLabel,
                                                    style: TextStyle(
                                                      fontSize: 12,
                                                      color: theme
                                                          .colorScheme
                                                          .onInverseSurface,
                                                      fontWeight:
                                                          FontWeight.w600,
                                                    ),
                                                  ),
                                                ),
                                              ),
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
                      ),
                      if (c.typingUserIds.isNotEmpty)
                        // REQ-THEME-040: same live-region reasoning as the app-bar
                        // subtitle instance above — this text changes without the user
                        // re-requesting it.
                        Semantics(
                          liveRegion: true,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 16,
                              vertical: 4,
                            ),
                            // REQ-CHAT-059: animated dots (BCTypingDots), same reasoning as
                            // the app-bar subtitle instance above.
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Flexible(
                                  child: Text(
                                    l10n.chatViewTypingIndicator(
                                      _typingLabel(c.typingUserIds),
                                    ),
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: theme.colorScheme.onSurfaceVariant,
                                      fontStyle: FontStyle.italic,
                                    ),
                                  ),
                                ),
                                BCTypingDots(
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: theme.colorScheme.onSurfaceVariant,
                                    fontStyle: FontStyle.italic,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      if (_mentionResults.isNotEmpty ||
                          _emojiSuggestions.isNotEmpty)
                        Container(
                          height: 120,
                          color: theme.colorScheme.surfaceContainerHigh,
                          child: ListView(
                            children: [
                              if (_mentionResults.isNotEmpty)
                                for (final m in _mentionResults)
                                  // REQ-ROOM-012: same ListTile-per-row pattern this
                                  // list always used, extended with a leading
                                  // kind-specific icon and a trailing "Person"/"Room"/
                                  // "Space"/"Everyone" pill (_mentionKindPill) — a
                                  // room/space suggestion also shows its alias/id as a
                                  // subtitle, since two rooms can share a display name.
                                  ListTile(
                                    dense: true,
                                    leading: BCIcon(
                                      _mentionKindIcon(m.kind),
                                      size: 20,
                                    ),
                                    title: Text(
                                      m.label,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                    subtitle: m.sublabel != null
                                        ? Text(
                                            m.sublabel!,
                                            overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(
                                              fontSize: 11,
                                            ),
                                          )
                                        : null,
                                    trailing: _mentionKindPill(theme, m.kind),
                                    selected:
                                        _mentionResults.indexOf(m) ==
                                        _suggestionIndex,
                                    onTap: () => _acceptSuggestion(m),
                                  ),
                              if (_emojiSuggestions.isNotEmpty)
                                for (final e in _emojiSuggestions)
                                  ListTile(
                                    dense: true,
                                    title: Text(
                                      e,
                                      style: const TextStyle(fontSize: 24),
                                    ),
                                    selected:
                                        _emojiSuggestions.indexOf(e) ==
                                        _suggestionIndex,
                                    onTap: () => _acceptEmojiSuggestion(e),
                                  ),
                            ],
                          ),
                        ),
                      // REQ-CHAT-047: visible affordance for this room's pending
                      // "send later" queue, with a way to cancel — otherwise a
                      // scheduled send is invisible until it fires.
                      AnimatedBuilder(
                        animation: AppState().scheduledSend,
                        builder: (context, _) {
                          final scheduled = AppState().scheduledSend.forRoom(
                            widget.roomId,
                          );
                          final unavailable =
                              AppState().scheduledSend.unavailable.isNotEmpty;
                          if (scheduled.isEmpty && !unavailable) {
                            return const SizedBox.shrink();
                          }
                          // REQ-THEME-040: the pending count changes as messages are
                          // scheduled/sent/cancelled without the user re-requesting it.
                          return Semantics(
                            liveRegion: true,
                            child: Container(
                              color: theme.colorScheme.surfaceContainerHighest,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 12,
                              ),
                              child: Row(
                                children: [
                                  Icon(
                                    Icons.schedule_send_outlined,
                                    size: 16,
                                    color: theme.colorScheme.primary,
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: withSemanticsId(ChatIds.scheduledBanner, Text(
                                      scheduled.isEmpty
                                          ? l10n.chatViewScheduledUnavailable
                                          : l10n.chatViewScheduledCount(
                                              scheduled.length,
                                            ),
                                      key: ChatKeys.scheduledBanner,
                                      style: TextStyle(
                                        fontSize: 12,
                                        color: theme.colorScheme.primary,
                                      ),
                                    )),
                                  ),
                                  withSemanticsId(ChatIds.scheduledManage, TextButton(
                                    key: ChatKeys.scheduledManage,
                                    // REQ-CHAT-047: opens a list of every scheduled message
                                    // in this room, each individually cancellable — not
                                    // just the most recent one.
                                    onPressed: _showScheduledSendList,
                                    child: Text(l10n.chatViewManage),
                                  )),
                                ],
                              ),
                            ),
                          );
                        },
                      ),
                      // REQ-CHAT-046/REQ-MISC-006: visible affordance (+ manual stop)
                      // for this device's own active live-location share in this room —
                      // same "otherwise it's invisible" rationale as the scheduled-send
                      // banner above.
                      AnimatedBuilder(
                        animation: AppState().locationBeacon,
                        builder: (context, _) {
                          final active = AppState().locationBeacon.activeFor(
                            widget.roomId,
                          );
                          if (active == null) return const SizedBox.shrink();
                          final expires = active.expiresAt;
                          final label = l10n.chatViewSharingLiveLocationEnds(
                            '${expires.hour.toString().padLeft(2, '0')}:${expires.minute.toString().padLeft(2, '0')}',
                          );
                          return Container(
                            color: theme.colorScheme.errorContainer,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 6,
                            ),
                            child: Row(
                              children: [
                                BCIcon(
                                  BCIcons.mapPin,
                                  size: 16,
                                  color: theme.colorScheme.onErrorContainer,
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    label,
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: theme.colorScheme.onErrorContainer,
                                    ),
                                  ),
                                ),
                                TextButton(
                                  onPressed: _stopLiveLocationShare,
                                  child: Text(l10n.chatViewLabelStopSharing),
                                ),
                              ],
                            ),
                          );
                        },
                      ),
                      if (c.replyTo != null)
                        BCReplyBar(
                          event: c.replyTo!,
                          onCancel: _cancelReply,
                          label: l10n.chatViewReplyingToLabel,
                          resolveMxc: _backend.resolveMxc,
                        ),
                      if (c.editing != null)
                        BCReplyBar(
                          event: c.editing!,
                          onCancel: _cancelEdit,
                          label: l10n.chatViewEditingLabel,
                          editing: true,
                          resolveMxc: _backend.resolveMxc,
                        ),
                      if (_textController.text.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 2,
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    _textController.text.startsWith('/')
                                        ? l10n.chatViewSlashCommandsHint
                                        : l10n.chatViewTypingEllipsis,
                                    style: TextStyle(
                                      fontSize: 11,
                                      color: theme.colorScheme.onSurfaceVariant,
                                      fontStyle: FontStyle.italic,
                                    ),
                                  ),
                                  if (defaultTargetPlatform !=
                                          TargetPlatform.android &&
                                      defaultTargetPlatform !=
                                          TargetPlatform.iOS) ...[
                                    const SizedBox(width: 6),
                                    Text(
                                      l10n.chatViewEnterToSendHint,
                                      style: TextStyle(
                                        fontSize: 11,
                                        color:
                                            theme.colorScheme.onSurfaceVariant,
                                        fontStyle: FontStyle.italic,
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                              const SizedBox(height: 4),
                              Row(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceBetween,
                                children: [
                                  Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      // container: true on each Tooltip: a semantics
                                      // node holds one traversalParentIdentifier, two
                                      // sibling Tooltips merged into one node orphan the
                                      // second one's overlay node (engine NOT_IN_TREE).
                                      Semantics(
                                        container: true,
                                        child: Tooltip(
                                          message:
                                              l10n.chatViewDraftKeptTooltip,
                                          child: BCIcon(
                                            BCIcons.save,
                                            size: 13,
                                            color: theme
                                                .colorScheme
                                                .onSurfaceVariant,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 6),
                                      Semantics(
                                        container: true,
                                        child: Tooltip(
                                          message:
                                              l10n.chatViewMessageLengthTooltip,
                                          child: Text(
                                            l10n.chatViewCharsCount(
                                              _textController.text.length,
                                            ),
                                            style: TextStyle(
                                              fontSize: 11,
                                              color:
                                                  _textController.text.length >
                                                      800
                                                  ? Color(0xFFFFC107)
                                                  : theme
                                                        .colorScheme
                                                        .onSurfaceVariant,
                                              fontStyle: FontStyle.italic,
                                            ),
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 6),
                                      Text(
                                        l10n.backupWordCount(
                                          _composerWordCount,
                                        ),
                                        style: TextStyle(
                                          fontSize: 11,
                                          color: theme
                                              .colorScheme
                                              .onSurfaceVariant,
                                          fontStyle: FontStyle.italic,
                                        ),
                                      ),
                                      if (_showScrollFab) ...[
                                        const SizedBox(width: 6),
                                        Tooltip(
                                          message:
                                              l10n.chatViewJumpToLatestTooltip,
                                          child: Semantics(
                                            button: true,
                                            label: l10n
                                                .chatViewJumpToLatestTooltip,
                                            child: InkWell(
                                              onTap: _jumpToLatest,
                                              borderRadius:
                                                  BorderRadius.circular(6),
                                              child: Padding(
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                      horizontal: 4,
                                                      vertical: 2,
                                                    ),
                                                child: Icon(
                                                  Icons
                                                      .keyboard_double_arrow_down_outlined,
                                                  size: 14,
                                                  color: theme
                                                      .colorScheme
                                                      .onSurfaceVariant,
                                                ),
                                              ),
                                            ),
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                ],
                              ),
                            ],
                          ),
                        )
                      else if (!c.selectionMode && !c.searchMode)
                        Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (_isSending)
                              Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 16,
                                  vertical: 2,
                                ),
                                child: Tooltip(
                                  message: l10n.chatViewMessageBeingSentTooltip,
                                  child: Text(
                                    l10n.chatViewSendingEllipsis,
                                    style: TextStyle(
                                      fontSize: 11,
                                      color: theme.colorScheme.onSurfaceVariant,
                                      fontStyle: FontStyle.italic,
                                    ),
                                  ),
                                ),
                              ),
                            if (_uploading)
                              Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 16,
                                  vertical: 2,
                                ),
                                child: Tooltip(
                                  message:
                                      l10n.chatViewAttachmentUploadingTooltip,
                                  child: Text(
                                    // REQ-CHAT-002/REQ-MEDIA-042: show progress through a
                                    // multi-file batch instead of one static label.
                                    _uploadTotal != null && _uploadTotal! > 1
                                        ? l10n.chatViewUploadingProgress(
                                            _uploadDone,
                                            _uploadTotal!,
                                          )
                                        : l10n.chatViewUploadingEllipsis,
                                    key: ChatKeys.uploadingIndicator,
                                    style: TextStyle(
                                      fontSize: 11,
                                      color: theme.colorScheme.onSurfaceVariant,
                                      fontStyle: FontStyle.italic,
                                    ),
                                  ),
                                ),
                              ),
                            // The one line that survives in this block is the one that is
                            // not a summary: it says why sending does nothing while the
                            // user has left the room. Everything that stood beside it
                            // counted messages ('N messages today', 'N in this room',
                            // 'last activity') or repeated the keyboard shortcut, and
                            // those belong to the room's own info sheet — in the feed
                            // they were rows the conversation did not have.
                            if (_isLeftRoom)
                              Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 16,
                                  vertical: 2,
                                ),
                                child: Text(
                                  l10n.chatViewLeftRoomRejoinToSendMessages,
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: theme.colorScheme.onSurfaceVariant,
                                    fontStyle: FontStyle.italic,
                                  ),
                                ),
                              ),

                            // The 'another room has newer activity' row left with the rest
                            // of the block: it was its fifth row, and the shortcut it
                            // stands for (handled in the key handler) still works, so
                            // nothing became unreachable.
                          ],
                        ),
                      if (c.replyTo != null) ...[
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: Text(
                              l10n.chatViewReplyingEllipsis,
                              style: TextStyle(
                                fontSize: 11,
                                color: theme.colorScheme.onSurfaceVariant,
                                fontStyle: FontStyle.italic,
                              ),
                            ),
                          ),
                        ),
                      ],
                      if (_textController.text.length > 1000)
                        Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 2,
                          ),
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: Text(
                              l10n.chatViewMessageVeryLong,
                              style: TextStyle(
                                fontSize: 11,
                                color: Color(0xFFFFC107),
                                fontStyle: FontStyle.italic,
                              ),
                            ),
                          ),
                        ),
                      if (_textController.text.length >= 4000)
                        Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 2,
                          ),
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: Text(
                              l10n.chatViewCharacterLimitReached,
                              style: TextStyle(
                                fontSize: 11,
                                color: Color(0xFFFFC107),
                                fontStyle: FontStyle.italic,
                              ),
                            ),
                          ),
                        ),
                      // Sync is healthy: nothing is drawn, but the state stays a live
                      // region (REQ-THEME-040) so a return from offline is announced.
                      if (_syncOnline && _initialSyncDone)
                        Semantics(
                          liveRegion: true,
                          label: l10n.chatViewSyncedJustNow,
                          child: const SizedBox.shrink(),
                        ),
                      if (_joiningRoom)
                        Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 2,
                          ),
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: Text(
                              l10n.chatViewRejoiningRoomEllipsis,
                              style: TextStyle(
                                fontSize: 11,
                                color: theme.colorScheme.onSurfaceVariant,
                                fontStyle: FontStyle.italic,
                              ),
                            ),
                          ),
                        ),
                      if (_isRecording)
                        Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 2,
                          ),
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: RecordingStatusLine(
                              elapsed: _recordElapsedNotifier,
                            ),
                          ),
                        ),
                      if (_preparing.visible)
                        BCPreparingFilesBar(onCancel: _preparing.cancel),
                      if (_pendingImage != null)
                        BCPendingAttachmentBar(
                          bytes: _pendingImage!.bytes,
                          filename: _pendingImage!.filename,
                          onCancel: _cancelPendingImage,
                          onEdit: _editPendingImage,
                        ),
                      if (_pendingImage != null || _pendingFiles.isNotEmpty)
                        BCRemoveMetadataToggle(
                          value: _removeMetadata,
                          onChanged: (v) => setState(() => _removeMetadata = v),
                        ),
                      if (_pendingFiles.isNotEmpty)
                        BCPendingFilesBar(
                          files: [
                            for (final att in _pendingFiles)
                              BCPendingFileInfo(
                                filename: att.filename,
                                size: att.bytes.length,
                                msgtype: att.msgtype,
                              ),
                          ],
                          onRemove: _removePendingFile,
                        ),
                      if (c.selfDestructTimer != null)
                        BCSelfDestructBar(
                          duration: c.selfDestructTimer!,
                          onCancel: () => c.setSelfDestructTimer(null),
                        ),
                      KeyboardCappedComposer(
                        keyboardInset: keyboardInset,
                        screenHeight: screenHeight,
                        child: _withComposerFocusRing(
                          // BCHoverTip, not Tooltip (same reason as the reaction
                          // chip's): a Tooltip's overlay text is a semantics node
                          // that the framework grafts under a "traversal parent"
                          // node, and a SemanticsNode can hold only ONE such
                          // identifier. This wrapper has no semantics node of its
                          // own, so it merges into the chat pane's node, which the
                          // reply bar's Tooltip already claims; the composer's tip
                          // node was then sent to the engine with no parent and
                          // the Windows engine rejected every later update. The
                          // text goes onto the composer itself: its own container
                          // node carries it as a semantics tooltip (the merged
                          // copy a Tooltip left on the pane node lost to the
                          // reply bar's).
                          () {
                            final tipMessage = _isLeftRoom
                                ? l10n.chatViewLeftRoomRejoinToSendTooltip
                                : c.replyTo != null
                                ? l10n.chatViewReplyComposerTooltip
                                : _textController.text.isEmpty
                                ? l10n.chatViewTypeMessageTooltip
                                : l10n.chatViewSendMessageTooltip;
                            return BCHoverTip(
                              message: tipMessage,
                              child: Semantics(
                                container: true,
                                tooltip: tipMessage,
                                child: _isLeftRoom
                                    ? AbsorbPointer(child: composer)
                                    : composer,
                              ),
                            );
                          }(),
                        ),
                      ),
                      if (_showScrollFab)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
                          child: Text(
                            l10n.chatViewScrollDownForNewer,
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 11,
                              color: theme.colorScheme.onSurfaceVariant,
                              fontStyle: FontStyle.italic,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              )),
                ],
              ),
            ),
          ),
          // REQ-PLAT-030: this bar is a plain `Material`, not the real
          // `BottomNavigationBar`/`NavigationBar` widgets — Scaffold only
          // auto-inset those (and hands this slot's `bottomNavigationBar`
          // child the full, un-stripped bottom `MediaQueryData.padding`
          // deliberately, expecting the child to self-pad, exactly the
          // pattern Scaffold's own `persistentFooterButtons` uses
          // internally via `SafeArea(top: false, ...)`). Without this it
          // sat flush against the very bottom edge of the screen, right
          // where a 3-button nav bar lives (#2144).
          bottomNavigationBar: c.visiblePinnedEventIds.isNotEmpty
              ? SafeArea(
                  top: false,
                  child: Material(
                    color: theme.colorScheme.surfaceContainerHighest,
                    child: Tooltip(
                      message: l10n.chatViewViewPinnedMessagesTooltip,
                      child: InkWell(
                        onTap: _showPinnedMessages,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 8,
                          ),
                          child: Row(
                            children: [
                              const BCIcon(BCIcons.pin, size: 16),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  l10n.chatViewPinnedMessagesCount(
                                    c.visiblePinnedEventIds.length,
                                  ),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              const BCIcon(BCIcons.chevR, size: 16),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                )
              : null,
          floatingActionButton: _showScrollFab && _textController.text.isEmpty
              ? Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (_hasUnread)
                      FloatingActionButton.small(
                        heroTag: 'jump-unread',
                        tooltip: l10n.chatViewShortcutFirstUnread,
                        onPressed: _jumpToFirstUnread,
                        child: const BCIcon(BCIcons.arrowU),
                      ),
                    if (mediaTotal > 0) ...[
                      const SizedBox(height: 8),
                      FloatingActionButton.small(
                        heroTag: 'jump-media',
                        tooltip: l10n.chatViewMediaJumpTooltipCompact(
                          _mediaBreakdown(media),
                        ),
                        onPressed: _jumpToNewestMedia,
                        child: const BCIcon(BCIcons.image),
                      ),
                    ],
                    const SizedBox(height: 8),
                    Stack(
                      clipBehavior: Clip.none,
                      children: [
                        FloatingActionButton.extended(
                          heroTag: 'scroll-bottom',
                          tooltip: _newestTooltip,
                          onPressed: _jumpToLatest,
                          icon: const BCIcon(BCIcons.arrowD),
                          label: Text(l10n.chatViewNewestCtrlEndLabel),
                        ),
                        if (_newBelow)
                          Positioned(
                            top: -8,
                            right: -8,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: theme.colorScheme.error,
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: Text(
                                l10n.chatViewNewBadge,
                                style: const TextStyle(
                                  color: Color(0xFFFFFFFF),
                                  fontSize: 10,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ],
                )
              : null,
        ),
      ),
    );
    return _orderedTabCycle(room);
  }

  /// The room is its own, ordered Tab cycle.
  ///
  /// The app's ambient traversal policy is
  /// `ReadingOrderTraversalPolicy`, which sorts focusable nodes by their
  /// geometry alone and ignores a `FocusTraversalOrder` entirely. Under it
  /// the composer's field sat wherever the geometry put it — last on this
  /// screen, behind every header control and every focusable timeline row —
  /// so a Tab walk into the room never reached it. `OrderedTraversalPolicy`
  /// is the policy that honours the order the composer's field declares in
  /// widgets/chat_input.dart, putting it first among this room's Tab stops.
  Widget _orderedTabCycle(Widget room) =>
      FocusTraversalGroup(policy: OrderedTraversalPolicy(), child: room);
}

/// Shared user profile bottom sheet — loads display name + avatar from the
/// room's member list, with copy-ID / DM / kick actions (FC #2874).
class _ProfileSheet extends StatefulWidget {
  final BareChatBackend backend;
  final String roomId;
  final String userId;
  const _ProfileSheet({
    required this.backend,
    required this.roomId,
    required this.userId,
  });

  @override
  State<_ProfileSheet> createState() => _ProfileSheetState();
}

/// purpose: Show a room's members at once from the local store, then again
///   from the full read when it arrives, so a display-only list does not wait
///   on the network and no name is lost. A failing local read is skipped; a
///   failing full read propagates.
/// input: local, full: the two reads; onMembers: called with each result, local
///   first.
@visibleForTesting
Future<void> readMembersLocalThenFull({
  required Future<List<BCUser>> Function() local,
  required Future<List<BCUser>> Function() full,
  required void Function(List<BCUser> members) onMembers,
}) async {
  try {
    onMembers(await local());
  } catch (e) {
    debugPrint('ChatView: local members unavailable: $e');
  }
  onMembers(await full());
}

/// purpose: Tells overlapping async calls apart: each call takes a ticket from
///   [begin], and only the newest ticket is [isLatest].
@visibleForTesting
class LatestCallGuard {
  int _seq = 0;

  /// purpose: Start a call. output: its ticket.
  int begin() => ++_seq;

  /// purpose: Whether [ticket] is still the newest call.
  bool isLatest(int ticket) => ticket == _seq;
}

class _ProfileSheetState extends State<_ProfileSheet> {
  BCUser? _member;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      await readMembersLocalThenFull(
        local: () => widget.backend.getMembersLocal(widget.roomId),
        full: () => widget.backend.getMembers(widget.roomId),
        onMembers: (members) {
          if (!mounted) return;
          BCUser? found;
          for (final m in members) {
            if (m.userId == widget.userId) {
              found = m;
              break;
            }
          }
          // The full list never erases what the local read already showed.
          if (found != null || _member == null) {
            setState(() => _member = found ?? _member);
          }
        },
      );
    } catch (e) {
      // Best-effort profile-sheet load; a failure just leaves the sheet
      // showing the userId fallback instead of the display name/avatar, but
      // leave a trace for debugging a profile sheet that never fills in.
      debugPrint(
        'ChatView: loading profile for ${widget.userId} in room ${widget.roomId} failed: $e',
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final m = _member;
    final l10n = L10n.of(context);
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            BCAvatar(
              radius: 32,
              avatarUrl: m?.avatarUrl,
              name: avatarInitialName(m?.displayName, widget.userId),
            ),
            const SizedBox(height: 8),
            Text(
              m?.displayName ?? widget.userId,
              style: Theme.of(context).textTheme.titleLarge,
            ),
            Text(
              widget.userId,
              style: TextStyle(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
                fontSize: 12,
              ),
            ),
            const SizedBox(height: 16),
            ListTile(
              leading: const BCIcon(BCIcons.copy),
              title: Text(l10n.memberListCopyUserId),
              onTap: () {
                Clipboard.setData(ClipboardData(text: widget.userId));
                Navigator.pop(context);
              },
            ),
            ListTile(
              leading: const BCIcon(BCIcons.thread),
              title: Text(l10n.chatViewDirectMessage),
              onTap: () async {
                final dmId = await widget.backend.createRoom(
                  isDm: true,
                  inviteUserIds: [widget.userId],
                );
                if (!context.mounted) return;
                Navigator.pop(context);
                if (dmId != null) context.push(roomLocation(dmId));
              },
            ),
            // REQ-PLAT-014 / FC #715: export this Matrix contact to the OS
            // address book. Desktop-only — Linux (GNOME Contacts etc.) and
            // macOS (Contacts.app) both have a standard .vcf handler; that's
            // not something meaningfully exercised/expected on mobile here.
            if (!kIsWeb &&
                (Platform.isLinux || Platform.isMacOS || Platform.isWindows))
              ListTile(
                leading: const Icon(Icons.contact_page_outlined),
                title: Text(l10n.chatViewSaveToContacts),
                onTap: () async {
                  final navigator = Navigator.of(context);
                  final messenger = ScaffoldMessenger.of(context);
                  final ok = await exportUserToContacts(
                    userId: widget.userId,
                    displayName: m?.displayName,
                  );
                  if (!context.mounted) return;
                  navigator.pop();
                  messenger.showSnackBar(
                    SnackBar(
                      content: Text(
                        ok
                            ? l10n.chatViewOpeningContactCard
                            : l10n.chatViewCouldNotExportContact,
                      ),
                    ),
                  );
                },
              ),
            if (m?.membership == 'join' || m?.membership == null)
              ListTile(
                leading: const BCIcon(BCIcons.block),
                title: Text(l10n.memberListKick),
                onTap: () async {
                  final ok = await confirmDialog(
                    context,
                    title: l10n.chatViewKickUserTitle,
                    message: l10n.chatViewRemoveFromRoomMessage(
                      m?.displayName ?? widget.userId,
                    ),
                    confirmLabel: l10n.memberListKick,
                    destructive: true,
                  );
                  if (!ok || !context.mounted) return;
                  final messenger = ScaffoldMessenger.of(context);
                  Navigator.pop(context);
                  try {
                    await widget.backend.kickUser(widget.roomId, widget.userId);
                  } catch (e) {
                    // This sheet is already dismissed by the time the kick
                    // round trip fails, so without this the user has no way to
                    // learn the member is still in the room short of
                    // re-checking the member list.
                    messenger.showSnackBar(
                      SnackBar(
                        content: Text(
                          '${l10n.memberListFailedToKick}: ${friendlyError(e, l10n)}',
                        ),
                      ),
                    );
                  }
                },
              ),
          ],
        ),
      ),
    );
  }
}

/// Room picker for forwarding with a search field (FC #2518).
class _ForwardRoomPicker extends StatefulWidget {
  final List<BCRoom> rooms;
  const _ForwardRoomPicker({required this.rooms});

  @override
  State<_ForwardRoomPicker> createState() => _ForwardRoomPickerState();
}

class _ForwardRoomPickerState extends State<_ForwardRoomPicker> {
  final _ctrl = TextEditingController();
  final _focusNode = FocusNode();
  String _query = '';

  // REQ-FIND-005 (#57): "Tab moves focus between search results" — this
  // picker had no keyboard-navigable highlighted-index concept at all
  // before (a plain filtered ListView, same gap the chat-list search had).
  // -1 = nothing highlighted yet.
  int _highlightedIndex = -1;

  @override
  void dispose() {
    _ctrl.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  void _select(BCRoom room) => Navigator.pop(context, room);

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final q = _query.toLowerCase();
    final filtered = widget.rooms
        .where(
          (r) =>
              (r.name?.toLowerCase().contains(q) ?? false) ||
              r.id.toLowerCase().contains(q),
        )
        .toList();
    final clampedHighlight = filtered.isEmpty
        ? -1
        : _highlightedIndex.clamp(0, filtered.length - 1);
    return AlertDialog(
      title: Text(l10n.chatViewForwardToTitle),
      content: SizedBox(
        width: 320,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Focus(
              // REQ-PLAT-056: see chat_input.dart's composer
              // `Focus(includeSemantics: false, ...)` for why — this wrapper
              // only routes Tab/Shift+Tab to the room list below and must not
              // add its own redundant focusable node above this dialog's
              // search TextField.
              includeSemantics: false,
              onKeyEvent: (node, event) {
                final action = searchTabAction(
                  isTabKeyDown:
                      event is KeyDownEvent &&
                      event.logicalKey == LogicalKeyboardKey.tab,
                  hasMatches: filtered.isNotEmpty,
                  shiftPressed: HardwareKeyboard.instance.isShiftPressed,
                );
                switch (action) {
                  case SearchTabAction.ignore:
                    return KeyEventResult.ignored;
                  case SearchTabAction.next:
                    setState(
                      () => _highlightedIndex = _highlightedIndex < 0
                          ? 0
                          : (_highlightedIndex + 1) % filtered.length,
                    );
                    return KeyEventResult.handled;
                  case SearchTabAction.previous:
                    setState(
                      () => _highlightedIndex = _highlightedIndex < 0
                          ? filtered.length - 1
                          : (_highlightedIndex - 1 + filtered.length) %
                                filtered.length,
                    );
                    return KeyEventResult.handled;
                }
              },
              child: TextField(
                controller: _ctrl,
                focusNode: _focusNode,
                autofocus: true,
                decoration: InputDecoration(
                  hintText: l10n.shareTargetSearchRoomsHint,
                  prefixIcon: const BCIcon(BCIcons.search, size: 20),
                  isDense: true,
                ),
                onChanged: (v) => setState(() {
                  _query = v;
                  _highlightedIndex = -1;
                }),
                // Enter selects the currently Tab-highlighted result, so the
                // keyboard-only path Tab just enabled has a way to commit too.
                onSubmitted: (_) {
                  if (clampedHighlight >= 0 &&
                      clampedHighlight < filtered.length) {
                    _select(filtered[clampedHighlight]);
                  }
                },
              ),
            ),
            const SizedBox(height: 8),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                children: [
                  for (final (index, r) in filtered.indexed)
                    ListTile(
                      dense: true,
                      selected: index == clampedHighlight,
                      leading: BCAvatar(
                        radius: 16,
                        avatarUrl: r.avatarUrl,
                        name: r.name,
                      ),
                      title: Text(
                        r.displayName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      onTap: () => _select(r),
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

/// purpose: Desktop hover quick-reactions bar over a message; kept inside the
/// visible area and dismissed after an emoji is picked.
@visibleForTesting
class HoverReactionBar extends StatefulWidget {
  final bool outgoing;
  final void Function(String) onReact;
  final VoidCallback? onReply;
  final VoidCallback? onReplyPrivate;
  final VoidCallback? onCopy;
  final Widget child;

  /// REQ-EMOJI-019: the hovered message's own body, so this bar's row can
  /// lead with content-based suggestions instead of usage-frequency alone
  /// — same idea as message_bubble.dart's `_quickReactions`/
  /// `BCEmojiPicker.reactingToBody`, applied to the desktop hover bar.
  final String? reactingToBody;
  const HoverReactionBar({
    super.key,
    required this.outgoing,
    required this.onReact,
    this.onReply,
    this.onReplyPrivate,
    this.onCopy,
    this.reactingToBody,
    required this.child,
  });

  @override
  State<HoverReactionBar> createState() => HoverReactionBarState();
}

/// purpose: State of [HoverReactionBar]: hover flag and top-edge placement.
@visibleForTesting
class HoverReactionBarState extends State<HoverReactionBar> {
  bool _hover = false;

  /// Fallback defaults for this hover bar's row — see [_quick]
  /// (REQ-EMOJI-001).
  static const _quickFallback = ['👍', '❤️', '😂', '😮', '🙏'];

  /// REQ-EMOJI-001/REQ-EMOJI-019: content-based suggestions for
  /// [widget.reactingToBody] first, backfilled by the same usage-derived
  /// ranking as the reaction picker/quick-reactions row, so the desktop
  /// hover bar isn't a fourth independent hardcoded list.
  List<String> get _quick => withContextualReactions(
    widget.reactingToBody,
    AppState().frequentReactions(_quickFallback, take: 5),
    take: 5,
  );

  @override
  Widget build(BuildContext context) {
    // A11y: HoverReactionBar is intentionally pointer-hover-gated and
    // unreachable by keyboard focus. All actions (react, reply, reply
    // privately, copy) are accessible via the bubble long-press context
    // menu, so no keyboard focus path is needed here.
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: Stack(
        // The bar is a sized (non-positioned) child, so the Stack grows to
        // fit it: a short bubble no longer cuts the pill's far end, and the
        // whole pill stays inside the Stack's own hit-test bounds.
        alignment: widget.outgoing
            ? AlignmentDirectional.topEnd
            : AlignmentDirectional.topStart,
        children: [
          widget.child,
          if (_hover)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Container(
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.surface,
                  borderRadius: BorderRadius.circular(16),
                  boxShadow: [
                    BoxShadow(
                      color: Color(0xFF000000).withValues(alpha: 0.2),
                      blurRadius: 6,
                    ),
                  ],
                ),
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final e in _quick)
                      Semantics(
                        button: true,
                        label: L10n.of(context).chatViewReactWithLabel(e),
                        child: InkWell(
                          onTap: () {
                            widget.onReact(e);
                            Tooltip.dismissAllToolTips();
                            setState(() => _hover = false);
                          },
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 3,
                              vertical: 2,
                            ),
                            child: Text(
                              e,
                              style: const TextStyle(fontSize: 18),
                            ),
                          ),
                        ),
                      ),
                    if (widget.onReply != null) ...[
                      const SizedBox(width: 2),
                      Tooltip(
                        message: L10n.of(context).reply,
                        child: Semantics(
                          button: true,
                          label: L10n.of(context).reply,
                          child: InkWell(
                            onTap: widget.onReply,
                            child: const Padding(
                              padding: EdgeInsets.symmetric(
                                horizontal: 3,
                                vertical: 2,
                              ),
                              child: BCIcon(BCIcons.reply, size: 16),
                            ),
                          ),
                        ),
                      ),
                    ],
                    if (widget.onReplyPrivate != null) ...[
                      const SizedBox(width: 2),
                      Tooltip(
                        message: L10n.of(context).chatViewReplyPrivatelyTooltip,
                        child: Semantics(
                          button: true,
                          label: L10n.of(context).chatViewReplyPrivatelyTooltip,
                          child: InkWell(
                            onTap: widget.onReplyPrivate,
                            child: const Padding(
                              padding: EdgeInsets.symmetric(
                                horizontal: 3,
                                vertical: 2,
                              ),
                              child: BCIcon(BCIcons.thread, size: 16),
                            ),
                          ),
                        ),
                      ),
                    ],
                    if (widget.onCopy != null) ...[
                      const SizedBox(width: 2),
                      Tooltip(
                        message: L10n.of(context).chatViewCopyMessageTooltip,
                        child: Semantics(
                          button: true,
                          label: L10n.of(context).chatViewCopyMessageTooltip,
                          child: InkWell(
                            onTap: widget.onCopy,
                            child: const Padding(
                              padding: EdgeInsets.symmetric(
                                horizontal: 3,
                                vertical: 2,
                              ),
                              child: BCIcon(BCIcons.copy, size: 16),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// REQ-CHAT-059: an animated "." / ".." / "..." suffix for the "X is
/// typing" label — the requirement's own verify step calls for "a
/// typewriter animation or animated dots", which the previous static
/// "typing..." text never satisfied (it just appeared/disappeared with the
/// underlying typingUserIds list, no in-place animation at all). Respects
/// the system reduce-motion preference (REQ-PLAT-038, [reduceMotionOf]) by
/// falling back to a plain static "...".
class BCTypingDots extends StatefulWidget {
  final TextStyle? style;
  const BCTypingDots({super.key, this.style});

  @override
  State<BCTypingDots> createState() => BCTypingDotsState();
}

class BCTypingDotsState extends State<BCTypingDots>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  bool _startedRepeat = false;

  @override
  void initState() {
    super.initState();
    // Always constructed here, unconditionally — a `late` field whose
    // initializer only runs the first time build() *would* have touched it
    // never runs at all on the reduce-motion early-return path below, so
    // dispose() calling _controller.dispose() would lazily construct (and
    // immediately explode on) a brand-new AnimationController against an
    // already-deactivated element.
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1200),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Reading an inherited widget (MediaQuery, via reduceMotionOf) must
    // happen here, not in initState() — Flutter asserts against
    // dependOnInheritedWidgetOfExactType before initState() completes.
    // Skipping repeat() when reduce-motion is on means no wasted per-frame
    // ticks for those users, not just a hidden animation.
    if (!_startedRepeat && !reduceMotionOf(context)) {
      _startedRepeat = true;
      _controller.repeat();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (reduceMotionOf(context)) return Text('...', style: widget.style);
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        // Three 400ms phases per 1200ms loop: ".", "..", "...", then back
        // to "." — a continuously-cycling indicator, not a one-shot.
        final dots = (_controller.value * 3).floor() % 3 + 1;
        return Text('.' * dots, style: widget.style);
      },
    );
  }
}

/// A snackbar close action named by its own semantics label rather than by a
/// tooltip. `SnackBarThemeData.showCloseIcon` draws an IconButton whose only
/// name is a tooltip, so on a wide window every snackbar exposed a control a
/// screen reader could announce but no label-based finder could reach. The
/// label sits on a container of its own with an explicit onTap; the child's
/// semantics are excluded so the two cannot drift apart.
class _LabeledSnackBarCloseButton extends StatelessWidget {
  const _LabeledSnackBarCloseButton({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    void close() => ScaffoldMessenger.of(context).hideCurrentSnackBar();
    return Semantics(
      container: true,
      button: true,
      label: label,
      excludeSemantics: true,
      onTap: close,
      child: IconButton(
        constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
        icon: const BCIcon(BCIcons.x),
        tooltip: label,
        onPressed: close,
      ),
    );
  }
}

/// Voice-recording status line. The ticking time is visual only: the
/// semantics label is the static recording tooltip, so accessibility clients
/// get no content-changed event every second. Only the Text rebuilds per tick.
class RecordingStatusLine extends StatelessWidget {
  const RecordingStatusLine({super.key, required this.elapsed});

  final ValueListenable<int> elapsed;

  static String _label(int seconds) {
    final m = (seconds ~/ 60).toString();
    final s = (seconds % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final theme = Theme.of(context);
    return Semantics(
      label: l10n.chatViewRecordingVoiceMessageTooltip,
      excludeSemantics: true,
      child: Tooltip(
        message: l10n.chatViewRecordingVoiceMessageTooltip,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 8,
              height: 8,
              decoration: BoxDecoration(
                color: theme.colorScheme.error,
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 6),
            ValueListenableBuilder<int>(
              valueListenable: elapsed,
              builder: (context, seconds, _) => Text(
                // REQ-CHAT-008: the mic control is a genuine hold-and-release
                // gesture, so this wording must match it.
                l10n.chatViewRecordingStatus(_label(seconds)),
                style: TextStyle(
                  fontSize: 11,
                  color: theme.colorScheme.error,
                  fontStyle: FontStyle.italic,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The reference's strip under the header of an encrypted room: what protects
/// the conversation and, where a pointer is precise enough for a 26dp target,
/// the way to the devices whose keys can be checked.
class _EncryptionStrip extends StatelessWidget {
  const _EncryptionStrip({required this.wide});

  final bool wide;

  @override
  Widget build(BuildContext context) {
    final palette = BCPalette.of(context);
    final l10n = L10n.of(context);
    final style = BCTokens.meta.copyWith(
      color: palette.acc,
      fontWeight: FontWeight.w600,
    );
    return Container(
      color: palette.accSoft,
      constraints: const BoxConstraints(minHeight: _encryptionStripHeight),
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Row(
        children: [
          BCIcon(BCIcons.lock, size: 13, color: palette.acc),
          const SizedBox(width: 8),
          Expanded(
            child: withSemanticsId(
              ChatIds.encryptionStrip,
              Text(
                l10n.roomSettingsEndToEndEncrypted,
                key: ChatKeys.encryptionStrip,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: style,
              ),
            ),
          ),
          if (wide)
            Semantics(
              identifier: ChatIds.checkKeys,
              button: true,
              label: l10n.chatViewCheckKeys,
              excludeSemantics: true,
              onTap: () => context.push('/bc/settings/devices'),
              child: InkWell(
                key: ChatKeys.checkKeys,
                onTap: () => context.push('/bc/settings/devices'),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                    minHeight: _encryptionStripHeight,
                  ),
                  child: Center(
                    widthFactor: 1,
                    child: Text(l10n.chatViewCheckKeys, style: style),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
