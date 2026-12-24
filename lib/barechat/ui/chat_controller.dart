// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_CHAT_CONTROLLER
/// purpose: State + operations for a single chat screen.
///
/// Holds the message timeline, pagination, composer reply/edit targets,
/// reactions, search filter and room metadata. The view (BCChatView) is a thin
/// consumer: it owns TextEditingControllers/ScrollController and shows UI, but
/// all data mutation and backend calls live here.
///
/// Implements ChangeNotifier so the view rebuilds on any change.
// END_CHAT_CONTROLLER
import 'dart:async';
import 'dart:convert';
import 'dart:collection' show ListBase;
import 'dart:math' show Random;

import 'package:shared_preferences/shared_preferences.dart';
import 'package:barechat/barechat/app/outgoing_files.dart';
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/domain/hidden_messages.dart';
import 'package:barechat/barechat/backend/rust_sdk_backend.dart' show RustSdkBackend;
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart'
    show
        CoreError,
        MessageCancelledException,
        MessageFailedException,
        MessageQueuedException,
        roomMessagesCached;
import 'package:barechat/barechat/domain/core_error_kind.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/barechat/domain/voice_usecase.dart';
import 'package:barechat/barechat/features/encrypted_media.dart';
import 'package:barechat/barechat/generated/settings.g.dart';
import 'package:barechat/barechat/ui/utils.dart';
import 'package:barechat/barechat/ui/widgets/url_preview.dart';
import 'package:flutter/foundation.dart';

/// REQ-MEDIA-038 (issue forwarding a selected media message must not drop
/// its attachment): the outgoing content for forwarding [event] as a new
/// message — spreads the source event's own content (so `url`/`file`/`info`/
/// `msgtype` for an image/video/file/location survive the forward) over a
/// `body`/`msgtype` base so a plain-text event (with no `content` map at
/// all) still forwards correctly too. A pure function, independent of
/// [ChatController]/[BareChatBackend], so both the single-message forward
/// path ([ChatController.forwardMessage]) and the multi-select "Forward
/// selected" bulk action (chat_view.dart) share exactly one implementation
/// instead of the bulk path re-deriving (and, previously, getting wrong) its
/// own text-only version.
Map<String, dynamic> forwardedContentFor(BCEvent event) {
  return {
    'body': event.body ?? '',
    'msgtype': event.messageType ?? 'm.text',
    if (event.content != null) ...event.content!,
  };
}

/// REQ-MEDIA-044: an `m.image`/`m.video`/`m.file` message's `body` is
/// [caption] when the sender actually typed one (a real caption, not just
/// whatever happened to be in the composer — e.g. all-whitespace text is
/// treated the same as "no caption"), otherwise it falls back to
/// [filename], matching every send path's pre-existing behavior for a
/// message with no caption. A pure function so both call sites (a staged
/// single-image send in chat_view.dart, and any future caller) share one
/// definition of "what counts as a caption" instead of duplicating the
/// trim-and-check logic.
String mediaBodyFor(String filename, String? caption) {
  final trimmed = caption?.trim();
  return (trimmed != null && trimmed.isNotEmpty) ? trimmed : filename;
}

/// Whether the timeline may fetch OpenGraph metadata for links it sees.
///
/// This is the whole privacy contract behind the `linkPreviews` setting, so it
/// is a named function rather than an inline flag read: `prefetchOG`
/// (url_preview.dart) issues an HTTP GET directly to the linked host — there is
/// no homeserver-side `/preview_url` indirection to hide behind — so every
/// prefetch hands that host the user's IP address and a timestamp for a link
/// somebody *else* chose to send them. Fetching regardless of the setting and
/// only hiding the resulting card would leave "Show link previews: off" purely
/// cosmetic, and would let an unsolicited link from a hostile sender confirm
/// that the message was delivered.
///
/// With the setting off, [ChatController.prefetchOGs] fetches nothing at all.
/// The per-message "Show preview" affordance in message_bubble.dart
/// (`_CollapsedLinkHint`) does its own on-demand fetch for exactly the one URL
/// the user tapped, so opting in one link at a time still works.
bool shouldPrefetchLinkPreviews() => AppState().boolOf(SettingKeys.linkPreviews);

/// REQ-MEDIA-044: `msgtype`s whose outgoing content carries an attachment
/// (`url`/`file`/`info`) that the generic "Edit" action must not silently
/// drop. Shared by [ChatController.sendText]'s edit branch (to route into
/// the media-preserving FFI path — see [BareChatBackend.sendEdit]'s
/// `originalContentJson` param) and message_bubble.dart's action-sheet
/// label ("Edit caption" vs "Edit"), so the button's own wording matches
/// what editing that message actually does.
const kMediaEditMsgTypes = <String>{'m.image', 'm.video', 'm.file', 'm.audio'};

/// REQ-MEDIA-044: the body text to send for an edit of [original] where the
/// composer currently holds [typedText]. For a media message ([original]'s
/// `messageType` is one of [kMediaEditMsgTypes]) this composes with
/// [mediaBodyFor] rather than duplicating its fallback logic: [typedText] is
/// the caption when it's a real one, otherwise this falls back to
/// [original]'s own current body (whatever filename or previous caption was
/// already showing) instead of sending an empty caption — the same "no
/// caption" convention [mediaBodyFor] already applies on a fresh send,
/// reused here so clearing the caption box mid-edit can't blank out the
/// message's `body` (required, non-optional, in every media msgtype's
/// content). Any other msgtype (plain text/emote/notice) has no filename to
/// fall back to, so [typedText] is used as-is, whitespace and all — same as
/// before this fix.
String editBodyFor(BCEvent original, String typedText) {
  if (!kMediaEditMsgTypes.contains(original.messageType)) return typedText;
  return mediaBodyFor(original.body ?? '', typedText);
}

/// REQ-E2EE-010: content JSON for a reply composed while a self-destruct
/// timer is armed. Closes half of this requirement's previous scope-cut gap
/// ("replies ... are not wired to carry an expiry") — sendText's plain-
/// compose branch could already stamp `io.barechat.self_destruct` because it
/// falls back to the generic `sendMessage(json)` FFI entry point, but
/// `BareChatBackend.sendReply` (native `barechat_send_reply`) builds its
/// content via a fixed Ruma `md_content()` + `.with_relation()` builder with
/// no room for an extra custom top-level field, so a reply had no way to
/// carry one. The fix reuses the same generic `sendMessage(json)` path for
/// this one case, building the `m.relates_to.m.in_reply_to` relation by
/// hand instead of relying on the native reply builder. BareChat's own
/// reply-quote preview (widgets/message_bubble.dart, via
/// `BCEvent.threadRoot`) reads that relation purely from content JSON — see
/// `models.dart`'s doc comment on `threadRoot` — never from an HTML
/// `<mx-reply>` fallback, so this renders identically to a native-path
/// reply from BareChat's own point of view; the one honest difference is no
/// plain-text/HTML quote fallback body for a non-BareChat client (a minor
/// nuance on top of a feature that is already a BareChat-only convention,
/// not a spec-guaranteed one — see `BCEvent.selfDestructAt`'s doc comment).
/// A pure function (mirroring [forwardedContentFor] above) so it's unit-
/// testable without a live backend.
Map<String, dynamic> selfDestructReplyContent({
  required String text,
  required String replyToEventId,
  required int expiresAtMs,
  Map<String, dynamic>? mentions,
}) {
  final mentionsEntry = mentions == null ? null : {'m.mentions': mentions};
  return {
    'body': text,
    'msgtype': 'm.text',
    'm.relates_to': {
      'm.in_reply_to': {'event_id': replyToEventId},
    },
    ...?mentionsEntry,
    BCEvent.selfDestructContentKey: {'expires_at': expiresAtMs},
  };
}

/// True for the message types an attachment send produces (file, image,
/// video, voice); only those get the cancel-upload control.
bool isAttachmentMsgtype(String? type) =>
    type == 'm.image' || type == 'm.file' || type == 'm.video' || type == 'm.audio';

/// What is known about a room's encryption. Only [plain] may be shown as
/// "not protected"; [unknown] is not a claim either way.
enum RoomEncryption { unknown, encrypted, plain }

class ChatController extends ChangeNotifier {
  final String roomId;
  final BareChatBackend _backend;

  ChatController(this.roomId, this._backend) {
    reactionIdsLoaded = _loadReactionIds();
    hiddenIdsLoaded = _loadHiddenIds();
    // REQ-CHAT-001/009/019/035: this used to call loadMessages() on every
    // sync tick, which only ever paginates BACKWARD from `nextToken`
    // (native/barechat_core/src/lib.rs's barechat_get_messages is
    // Direction::Backward-only) and prepends whatever page comes back to
    // the front of `events` — the "newest" position by this file's own
    // convention (see `lastEventId`). Once a room had more than one page
    // of history loaded, that meant every live sync tick fetched an OLDER
    // page of history and spliced it in as if it were the newest content,
    // corrupting chronological order; a message from another user/device
    // was never actually re-fetched by this path at all, so it only ever
    // appeared after the room was closed and reopened.
    //
    // Fixed by using [BCRoom.newEvents] (this tick's real, already-fetched
    // timeline delta for the room — no extra network round-trip) via
    // [mergeIncomingEvents] instead of re-paginating. Side effects that
    // used to run unconditionally on every tick (mark-read, cancel
    // notification, OG prefetch) now only run when something was actually
    // merged, which also fixes REQ-CHAT-035's "repaints every ~1s" flicker
    // complaint: notifyListeners() only fires when typing state or the
    // timeline itself actually changed.
    _syncSub = _backend.onSync.listen((result) {
      final room = result.rooms.where((r) => r.id == roomId).firstOrNull;
      if (room == null) return;
      // The core already drops the own account from typing_user_ids.
      final newTyping = room.typingUserIds;
      final typingChanged = !listEquals(typingUserIds, newTyping);
      typingUserIds = newTyping;
      // START_SYNC_EDIT_REPAINT
      // purpose: Notice a tick that changed an event IN PLACE (an edit folded
      //   into its target by [applyEdits]), not only one that changed the
      //   list's length.
      // intent: A tick carrying only an `m.replace` leaves the length alone
      //   while changing the target's body, so a length comparison would
      //   swallow the repaint and the edited text would not show until the
      //   room was reopened.
      final before = events;
      // REQ-MISC-034: only when this room changed (or the max age passed).
      if (_readUpToWantsRefresh(room)) unawaited(refreshReadUpTo());
      _rememberReactions(room.newEvents);
      _forgetConfirmedDeleted(room.newEvents);
      final absorbed = <BCEvent>[];
      final liveIncoming = _withoutRevokedReactions(
        _withoutCancelledReactions(room.newEvents),
      );
      if (_wholesaleLoads > 0) _liveDuringLoad.addAll(liveIncoming);
      events = mergeIncomingEvents(
        events,
        liveIncoming,
        reactionIds: _reactionIds,
        myUserId: _backend.userId,
        absorbedEchoes: absorbed,
      );
      _noteAbsorbedEchoes(absorbed);
      var eventsChanged = !identical(events, before);
      if (eventsChanged && events.length == before.length) {
        eventsChanged = false;
        for (var i = 0; i < events.length; i++) {
          if (!identical(events[i], before[i])) {
            eventsChanged = true;
            break;
          }
        }
      }
      // END_SYNC_EDIT_REPAINT
      // The server handed over only the tail of this room's timeline
      // (`limited: true`) and said where the rest starts (`prev_batch`). The
      // model carries both; without taking them here the room would show the
      // tail it was given as if it were the whole history, and nothing would
      // ever ask for the messages that were left out.
      if (room.limited) unawaited(_backfillFromSync(room.prevBatch));
      // REQ-CHAT-064/065: every sync tick is also this app's own signal to
      // re-check what the backend's durable send queue still has pending —
      // see _reconcilePendingSends's own doc comment for why this can't
      // just rely on this in-memory `events` list surviving on its own.
      unawaited(_reconcilePendingSends());
      if (eventsChanged) {
        _sweepSelfDestructed(notify: false);
        if (events.isNotEmpty) {
          _sendReadReceiptForNewest();
          _backend.cancelRoomNotification(roomId);
        }
        prefetchOGs();
      }
      // REQ-E2EE-020: every sync tick already delivers this room's current
      // `isEncrypted` — [_applyEncryptionState] is the same single place
      // [loadRoomInfo] uses below, so this open chat screen's encryption
      // state can no longer go stale for its entire lifetime just because
      // no explicit loadRoomInfo() call happens to run again (the real-world
      // case this requirement's audit found: one client enables encryption,
      // the other accepts the resulting invite, and the server's own
      // `m.room.encryption` state event lands on both as an ordinary sync
      // update with no app restart or manual refresh).
      final encryptionChanged = _applyEncryptionState(room);
      final membersChanged = _applyMemberCount(room);
      if (!membersChanged &&
          room.newEvents.any((e) => e.eventType == 'm.room.member')) {
        unawaited(_refreshCountsFromMembers());
      }
      if (typingChanged ||
          eventsChanged ||
          encryptionChanged ||
          membersChanged)
        notifyListeners();
    });
    // REQ-E2EE-010: local expiry check for self-destruct messages — see
    // BCEvent.selfDestructContentKey for why this has to be a client-side
    // poll rather than a server push (Matrix has no TTL/expiry event).
    // Ticks every second but only does any work (including notifyListeners,
    // to refresh the visible countdown) when at least one currently-loaded
    // event actually carries a timer, so normal chats pay nothing for this.
    _selfDestructTicker = Timer.periodic(
      const Duration(seconds: 1),
      (_) => _sweepSelfDestructed(),
    );
  }

  StreamSubscription? _syncSub;
  Timer? _selfDestructTicker;

  // ── timeline ─────────────────────────────────────────────────────
  List<BCEvent> _events = _RevList([]);

  // START_CHAT_CONTROLLER_REVOKED_REACTIONS
  // purpose: Keep a reaction this user just took back from returning with a
  //   replayed sync delta.
  // intent: The room store keeps the last tick's delta on the room and every
  //   later emission of the store (a preview hydration, a membership
  //   reconcile) hands it to this controller again. [mergeIncomingEvents]
  //   adds any id the timeline no longer holds, so the reaction removed at
  //   once by [deleteMessage] came back as a chip until the tick carrying the
  //   server's redaction arrived. The ids stay known for the life of the
  //   controller; a redact that fails forgets its id again.
  // END_CHAT_CONTROLLER_REVOKED_REACTIONS
  final Set<String> _revokedReactionIds = {};

  // START_CHAT_CONTROLLER_CANCELLED_REACTIONS
  // purpose: Take back a reaction the user removed while its send was still
  //   in flight. REQ-CHAT-084.
  // intent: The backend send returns no event id, so the cancelled reaction
  //   is remembered by target event and key; when its server copy arrives
  //   through sync it is redacted at once and kept out of the timeline,
  //   instead of reappearing as a chip the user had just removed.
  // END_CHAT_CONTROLLER_CANCELLED_REACTIONS
  final List<
    ({String target, String key, void Function(Object error)? onError})
  >
  _cancelledReactions = [];

  List<BCEvent> _withoutCancelledReactions(List<BCEvent> incoming) {
    if (_cancelledReactions.isEmpty) return incoming;
    final myId = _backend.userId;
    final out = <BCEvent>[];
    for (final e in incoming) {
      if (e.isReaction && myId != null && e.senderId == myId) {
        final i = _cancelledReactions.indexWhere(
          (c) => c.target == _annotationTarget(e) && c.key == _annotationKey(e),
        );
        if (i >= 0) {
          final cancelled = _cancelledReactions.removeAt(i);
          _revokedReactionIds.add(e.id);
          unawaited(
            _backend
                .redact(roomId, e.id, reason: kUnreactReason)
                .catchError((Object err) {
                  _revokedReactionIds.remove(e.id);
                  debugPrint('Cancelled reaction redact failed: $err');
                  // it is still on the server: show it again and say so
                  if (_disposed) return;
                  if (!events.any((x) => x.id == e.id)) {
                    events = [e, ...events];
                    notifyListeners();
                  }
                  cancelled.onError?.call(err);
                }),
          );
          continue;
        }
      }
      out.add(e);
    }
    return out;
  }

  List<BCEvent> _withoutRevokedReactions(List<BCEvent> incoming) =>
      _revokedReactionIds.isEmpty
      ? incoming
      : incoming
            .where((e) => !(e.isReaction && _revokedReactionIds.contains(e.id)))
            .toList();

  // START_CHAT_CONTROLLER_REACTION_IDS
  // purpose: Remember which event ids were reactions, on disk per room, so a
  //   redacted encrypted reaction stays out of the timeline after a restart.
  // intent: Redaction strips an event's whole content, m.relates_to included,
  //   so a redacted encrypted reaction is {type: m.room.encrypted, content: {}}
  //   and nothing in the event says it was a reaction. The id set is kept in
  //   memory and mirrored to app preferences, capped to the newest
  //   [_maxStoredReactionIds] ids so it cannot grow without bound.
  static const int _maxStoredReactionIds = 500;
  static const Duration _reactionIdsWait = Duration(seconds: 2);
  final Set<String> _reactionIds = {};

  /// Storage access point; tests replace it to simulate a failing or silent
  /// store.
  @visibleForTesting
  static Future<SharedPreferences> Function() prefsProvider =
      SharedPreferences.getInstance;

  /// Completes once the stored ids are loaded; the first timeline load waits
  /// for it so a redacted reaction is never drawn before it is known.
  late final Future<void> reactionIdsLoaded;

  String get _reactionIdsKey => 'reaction_ids:$roomId';

  Future<void> _loadReactionIds() async {
    try {
      final p = await prefsProvider();
      final stored = p.getStringList(_reactionIdsKey) ?? const <String>[];
      final fresh = _reactionIds.toList();
      _reactionIds
        ..clear()
        ..addAll(stored)
        ..addAll(fresh);
    } catch (_) {
      // Storage unavailable: keep the in-memory set only.
    }
  }

  void _rememberReactions(Iterable<BCEvent> evs) {
    var added = false;
    for (final e in evs) {
      if (e.isReaction && _reactionIds.add(e.id)) added = true;
      final target = e.redactsId;
      if (e.isRedaction &&
          target != null &&
          e.content?['reason'] == kUnreactReason &&
          _reactionIds.add(target)) {
        added = true;
      }
    }
    if (!added) return;
    while (_reactionIds.length > _maxStoredReactionIds) {
      _reactionIds.remove(_reactionIds.first);
    }
    final snapshot = _reactionIds.toList();
    // Writes run one after another, so an older snapshot can never land after
    // a newer one and drop ids.
    _persist = _persist.then((_) async {
      try {
        await reactionIdsLoaded;
        final p = await prefsProvider();
        await p.setStringList(_reactionIdsKey, snapshot);
      } catch (_) {}
    });
  }

  Future<void> _persist = Future<void>.value();
  // END_CHAT_CONTROLLER_REACTION_IDS

  /// Completes once the ids hidden on this device are loaded from storage.
  late final Future<void> hiddenIdsLoaded;

  Future<void> _loadHiddenIds() async {
    try {
      await HiddenMessages.load(prefsProvider, roomId);
      if (_disposed) return;
      _hideHidden();
      notifyListeners();
    } catch (_) {
      // Storage unavailable: only ids hidden in this session apply.
    }
  }

  /// Drops hidden ids from the current list; keeps the list object when
  /// nothing matches.
  void _hideHidden() {
    final hidden = HiddenMessages.idsOf(roomId);
    if (hidden.isEmpty || !_events.any((e) => hidden.contains(e.id))) return;
    _events = _RevList(_events.where((e) => !hidden.contains(e.id)).toList());
  }

  List<BCEvent> get events => _events;
  set events(List<BCEvent> value) {
    _rememberReactions(_events);
    _rememberReactions(value);
    _eraseMediaOfErased(_events, value);
    final hidden = HiddenMessages.idsOf(roomId);
    final kept = hidden.isEmpty || !value.any((e) => hidden.contains(e.id))
        ? value
        : value.where((e) => !hidden.contains(e.id)).toList();
    _events = kept is _RevList ? kept : _RevList(kept);
    // A decrypted event proves the room is encrypted, however its own flag
    // read (missing, failed or stale). Callers notify after assigning.
    if (value.any((e) => e.wasEncrypted)) _recordEncryption(true);
  }

  /// "Delete for me": hides [event] on this device only. Nothing is sent to
  /// the server. A pin the room holds on it is dropped from this device's
  /// view too (pins are room state on the server, so no unpin is sent).
  Future<void> hideForMe(BCEvent event) async {
    await HiddenMessages.add(prefsProvider, roomId, event.id);
    if (_disposed) return;
    _hideHidden();
    notifyListeners();
  }

  /// Pinned ids as this device shows them: hidden messages never appear.
  List<String> get visiblePinnedEventIds => pinnedEventIds
      .where((id) => !HiddenMessages.isHidden(roomId, id))
      .toList();

  /// Seam for tests; production erases through the backend.
  late Future<void> Function(List<String> urls) eraseMediaHook =
      _backend.eraseMedia;

  /// Delete rule (applyRedactions/keepHistoryFor): an event that carried
  /// media and is now redacted with its content cleared was erased locally
  /// (own redaction, or allowErase), so its cached/archived decrypted media
  /// goes too. A kept-history redaction keeps its content, hence its media.
  void _eraseMediaOfErased(List<BCEvent> before, List<BCEvent> after) {
    EncryptedMediaCache.noteRoom(roomId, [
      for (final e in after)
        if (EncryptedMediaCache.mediaUrlsOf(e.content).isNotEmpty) e.id,
    ]);
    final now = {for (final e in after) e.id: e};
    final urls = <String>[];
    for (final e in before) {
      final urlsOfOld = EncryptedMediaCache.mediaUrlsOf(e.content);
      if (urlsOfOld.isEmpty) continue;
      final n = now[e.id];
      if (n != null && n.redacted && EncryptedMediaCache.mediaUrlsOf(n.content).isEmpty) {
        urls.addAll(urlsOfOld);
      }
    }
    if (urls.isEmpty) return;
    try {
      eraseMediaHook(urls).catchError((_) {});
    } catch (_) {}
  }

  // A redaction event is bookkeeping, never a bubble or a counted message.
  bool _isReactionEvent(BCEvent e) =>
      e.isReaction ||
      e.isRedaction ||
      (e.redacted && _reactionIds.contains(e.id));
  String? nextToken;
  bool loading = true;
  bool loadingMore = false;
  bool hasMore = true;
  String? roomName;
  String? roomTopic;
  String? roomAvatar;
  String? fullyRead;
  bool isEncrypted = false;

  /// Whether the room's encryption state has actually been read from the
  /// backend. Until then [isEncrypted] is just a default, and "no data" must
  /// not be shown as "not encrypted" (see [isConfirmedUnencrypted]).
  bool encryptionKnown = false;

  /// The room's encryption as a three-valued fact. [RoomEncryption.unknown]
  /// (nothing read yet, or the read failed) is never drawn as "plain".
  RoomEncryption get encryption => !encryptionKnown
      ? RoomEncryption.unknown
      : isEncrypted
      ? RoomEncryption.encrypted
      : RoomEncryption.plain;

  /// True only when the room is reliably known to be unencrypted. The only
  /// condition the "not protected" banner may be drawn from
  /// (scripts/check_unencrypted_banner_guard.py).
  bool get isConfirmedUnencrypted => encryption == RoomEncryption.plain;

  /// Whether [event]'s bubble carries the "encrypted" marker: the room is
  /// encrypted, or the event itself was decrypted (proof, whatever the room's
  /// flag says right now). The one place this is decided.
  bool eventIsEncrypted(BCEvent event) => isEncrypted || event.wasEncrypted;

  /// Joined-member count as last reported by the room's sync entry (0 while
  /// nothing has reported one). Right after an accepted invite the loaded
  /// timeline holds no messages, so the view cannot derive the count from
  /// senders alone and needs this.
  int memberCount = 0;

  /// Invited-member count as last reported by the room's sync entry: people
  /// asked in who have not answered yet. Unlike [memberCount] a 0 is a real
  /// value (the last invitee joined or declined), so it is always applied.
  int invitedMemberCount = 0;

  /// The counts the room entry itself last carried. A homeserver sends the
  /// summary counts only in some syncs, so the core repeats an old value on
  /// ticks that say nothing about membership; only a CHANGE of the carried
  /// value is news, otherwise a count refreshed from the member list would be
  /// undone by the next stale row.
  int _carriedMemberCount = 0;
  int _carriedInvitedCount = 0;

  /// Takes the member count from a room entry; a 0 says nothing (the core
  /// reports 0 for "not known yet"). Returns whether the value changed.
  bool _applyMemberCount(BCRoom? room) {
    if (room == null) return false;
    var changed = false;
    if (room.invitedMemberCount != _carriedInvitedCount) {
      _carriedInvitedCount = room.invitedMemberCount;
      if (room.invitedMemberCount != invitedMemberCount) {
        invitedMemberCount = room.invitedMemberCount;
        changed = true;
      }
    }
    if (room.memberCount > 0 && room.memberCount != _carriedMemberCount) {
      _carriedMemberCount = room.memberCount;
      if (room.memberCount != memberCount) {
        memberCount = room.memberCount;
        changed = true;
      }
    }
    return changed;
  }

  /// A tick that delivered a membership event (someone joined, left, was
  /// invited) while the room entry's own counts did not move: the summary
  /// counts are optional in a sync, so read the member list, which the same
  /// event already updated, and take the counts from it.
  Future<void> _refreshCountsFromMembers() async {
    try {
      final members = await _backend.getMembers(roomId);
      if (_disposed) return;
      final joined = members.where((m) => m.membership == 'join').length;
      final invited = members.where((m) => m.membership == 'invite').length;
      var changed = false;
      if (joined > 0 && joined != memberCount) {
        memberCount = joined;
        changed = true;
      }
      if (invited != invitedMemberCount) {
        invitedMemberCount = invited;
        changed = true;
      }
      if (changed) notifyListeners();
    } catch (e) {
      debugPrint('Member count refresh failed: $e');
    }
  }
  // REQ-ROOM-010: whether the room this chat screen displays is itself a
  // space (a space has its own m.room.message-capable chat, distinct from
  // browsing its contents via BCSpaceBrowser) — lets the view render a
  // visible "Space" indicator so a space's own chat doesn't look identical
  // to an ordinary room's chat once opened.
  bool isSpace = false;
  List<String> pinnedEventIds = [];

  /// Pins and unpins the server has acknowledged but the synced room state
  /// does not show yet (event id -> wanted pinned state). Until the next sync
  /// echoes the pinned-events state, a read of the room still returns the old
  /// list; without this overlay it would undo the change and a second toggle
  /// would repeat the same request.
  final Map<String, bool> _pendingPins = {};

  /// The synced pinned list with acknowledged-but-unechoed changes applied.
  /// A change the synced list already agrees with is dropped from the overlay.
  List<String> _reconcilePins(List<String> synced) {
    final out = List<String>.of(synced);
    _pendingPins.removeWhere(
      (id, wantPinned) => out.contains(id) == wantPinned,
    );
    _pendingPins.forEach((id, wantPinned) {
      if (wantPinned) {
        out.add(id);
      } else {
        out.remove(id);
      }
    });
    return out;
  }

  /// purpose: Pin the message if it is not pinned, unpin it if it is.
  ///   Returns the new state (true = pinned). The local state flips at once,
  ///   before the server answers; a failed request reverts it and rethrows so
  ///   the caller can show the error.
  Future<bool> togglePin(String eventId) async {
    final wasPinned = pinnedEventIds.contains(eventId);
    // REQ-CHAT-083: the change shows at once; a failed request puts the
    // previous state back and rethrows.
    final before = pinnedEventIds;
    final hadPending = _pendingPins[eventId];
    _pendingPins[eventId] = !wasPinned;
    pinnedEventIds = wasPinned
        ? (List.of(pinnedEventIds)..remove(eventId))
        : [...pinnedEventIds, eventId];
    notifyListeners();
    try {
      if (wasPinned) {
        await _backend.unpinEvent(roomId, eventId);
      } else {
        await _backend.pinEvent(roomId, eventId);
      }
    } catch (_) {
      if (hadPending == null) {
        _pendingPins.remove(eventId);
      } else {
        _pendingPins[eventId] = hadPending;
      }
      if (!_disposed) {
        pinnedEventIds = before;
        notifyListeners();
      }
      rethrow;
    }
    return !wasPinned;
  }
  List<String> typingUserIds = [];

  // REQ-ROOM-014: room upgrade / tombstone. `m.room.tombstone` (empty state
  // key) points a superseded room at its successor via `replacement_room`.
  String? tombstoneReplacementRoomId;
  String? tombstoneMessage;

  /// REQ-ROOM-014: set when the most recent [loadMessages] call failed —
  /// e.g. an unknown/unsupported room version, which matrix-rust-sdk
  /// reports by throwing rather than returning an empty page. Previously
  /// this was only logged via `debugPrint` (invisible to the user), and the
  /// view rendered the exact same "No messages yet" empty state for a
  /// genuinely-empty room and one that failed to load for any reason —
  /// this field lets the view distinguish the two and explain what
  /// happened. Cleared on the next successful load.
  String? loadError;

  /// REQ-MISC-026: true when [events] came from the local event cache
  /// because the live `/messages` fetch failed (e.g. offline) rather than
  /// a genuine sync. Distinct from [loadError]: this is a *successful*
  /// load whose content may be stale, not a failure. Lets the view tell the
  /// user the timeline shown is locally-cached history rather than silently
  /// presenting it as an ordinary, fully up-to-date load. Cleared the next
  /// time a live load succeeds.
  bool showingCachedMessages = false;

  // ── composer / actions ───────────────────────────────────────────
  BCEvent? replyTo;
  BCEvent? editing;

  /// Set when an edit or reply send failed; the view shows it once and clears
  /// it (the plain-send path reports through its error-status bubble instead,
  /// but an edit/reply has no bubble of its own to carry the failure).
  Object? composerSendError;
  bool selectionMode = false;
  final Set<String> selected = {};
  String searchQuery = '';
  bool searchMode = false;

  /// REQ-FIND-016: extra matches for [searchQuery] found via the server's
  /// full-history `/search` endpoint (barechat_search_messages) that are
  /// NOT already covered by the existing, synchronous [filterSearchResults]
  /// pass over the currently-loaded [events] — i.e. genuinely off-screen
  /// history, exactly the gap REQ-FIND-001's own evidence named ("Search
  /// runs synchronously over already-loaded messages"). Populated
  /// (debounced) by [setSearch]; always empty for an encrypted room, since
  /// Matrix's server-side search only ever sees ciphertext there (see that
  /// FFI function's own doc comment) — the local, loaded-timeline search
  /// stays the only search an encrypted room gets. Also stays empty (not an
  /// error) when the homeserver doesn't implement server-side search at all
  /// — a real, confirmed limitation of some homeservers (this project's own
  /// real test homeserver among them), not a reason to interrupt or scare-
  /// message the local search that already works regardless.
  List<BCSearchResult> historyMatches = [];
  bool historySearchLoading = false;
  Timer? _historySearchDebounce;

  /// REQ-E2EE-010: self-destruct timer armed for the next outgoing plain
  /// text message(s). Deliberately sticky rather than one-shot — like
  /// "hold to record" or "send on Enter", it stays selected across sends
  /// until the user explicitly turns it off from the composer, so several
  /// disappearing messages can be sent in a row without re-arming each
  /// time. Only applied by [sendText]'s plain-send path (not to
  /// edits/replies — see that method for why).
  Duration? selfDestructTimer;

  void setSelfDestructTimer(Duration? timer) {
    selfDestructTimer = timer;
    notifyListeners();
  }

  // ── preview cache ────────────────────────────────────────────────
  // REQ-CHAT-056: one entry per URL found in the message (not just the
  // first) — a message with several links gets a preview per link instead
  // of at most one overall.
  final Map<String, List<OGData>> ogCache = {};

  String? get userId => _backend.userId;

  bool isOutgoing(BCEvent e) => e.senderId == _backend.userId;

  /// local-history: newest event another member has a read receipt on.
  String? readUpToEventId;

  // START_CHAT_CONTROLLER_READ_UP_TO_ON_CHANGE
  // purpose: Decide whether this sync tick warrants asking the core for the
  //   read-up-to marker again (REQ-MISC-034). The core scans every member's
  //   receipts and serialises the room's event cache per ask, so asking on
  //   every ~1 Hz tick of an open chat was pure waste while nothing moved.
  // input: [room] - this room's row from the tick (the tick carries all rooms).
  // output: true on the first tick seen, when the row carried new events, or
  //   when its latest event id, fully-read marker or unread/notification/
  //   highlight counts differ from the previous tick; also true when
  //   [_readUpToMaxAge] passed since the last ask, because a peer's bare read
  //   receipt changes no field of the row.
  // sideEffects: updates [_readUpToMemo] and [_readUpToAskedAt].
  String? _readUpToMemo;
  DateTime? _readUpToAskedAt;
  static const _readUpToMaxAge = Duration(seconds: 10);

  bool _readUpToWantsRefresh(BCRoom room) {
    final memo = '${room.latestEvent?.id}|${room.fullyRead}|'
        '${room.notificationCount}|${room.highlightCount}|'
        '${room.unreadCount}|${room.hasNewMessages}';
    final now = DateTime.now();
    final asked = _readUpToAskedAt;
    final want = _readUpToMemo != memo ||
        room.newEvents.isNotEmpty ||
        asked == null ||
        now.difference(asked) >= _readUpToMaxAge;
    _readUpToMemo = memo;
    if (want) _readUpToAskedAt = now;
    return want;
  }
  // END_CHAT_CONTROLLER_READ_UP_TO_ON_CHANGE

  /// Asks the core which of this user's newest events another member has
  /// read (`barechat_get_read_up_to`, local receipts, no network) and records
  /// it as [readUpToEventId].
  Future<void> refreshReadUpTo() async {
    try {
      final r = await _backend.getReadUpTo(roomId);
      if (_disposed) return;
      final id = r['read_up_to_event_id'] as String?;
      if (id != null && readUpToEventId != id) {
        readUpToEventId = id;
        notifyListeners();
      }
    } catch (e) {
      debugPrint('refreshReadUpTo failed for $roomId: $e');
    }
  }

  // ── power levels (REQ-MOD-003) ──────────────────────────────────────
  /// True once [_loadPowerLevels] has resolved (successfully or not) — lets
  /// the view avoid flashing the moderator "Delete others' messages" affordance
  /// on for a moment before this loads.
  bool powerLevelsLoaded = false;

  /// Whether this user's own room power level meets the `redact` threshold
  /// from the room's `m.room.power_levels` state event, i.e. whether the
  /// Matrix server will actually accept a redaction of *another* member's
  /// event from this user — not just their own. Drives whether
  /// [BCMessageBubble]'s "Delete" menu item is shown for messages this user
  /// didn't send (REQ-MOD-003's "a room moderator or administrator" actor).
  /// Deliberately not used to *hide* the option for insufficient power on
  /// the user's own messages — that path (`isOutgoing`) is unconditional,
  /// matching every other permission-gated action in this app
  /// (kick/ban/setPowerLevel in member_list.dart): the UI always offers the
  /// action and lets the homeserver's own permission check be the real
  /// enforcement, surfacing a "Delete failed" error if it's rejected.
  bool canRedactOthers = false;

  /// Reads [canRedactOthers] from the room's `own_permissions`, which the core
  /// computes from the room's power levels. Unknown or a failed read means no.
  Future<void> loadPowerLevels() async {
    try {
      final room = await _backend.getRoom(roomId);
      if (_disposed) return;
      canRedactOthers = room?.ownPermissions?.canRedactOther ?? false;
    } catch (e) {
      debugPrint('Failed to load power levels: $e');
      if (_disposed) return;
      canRedactOthers = false;
    }
    powerLevelsLoaded = true;
    notifyListeners();
  }

  // ── custom emoji (REQ-EMOJI-006/REQ-EMOJI-019) ──────────────────────
  /// This room's MSC2545 image-pack shortcode → `mxc://` URL map (already
  /// usage-filtered by [parseCustomEmojiPack] to entries eligible for
  /// inline-in-text use), threaded down to every [BCMessageBubble] in this
  /// room so a `:shortcode:` token in a message body can resolve to the
  /// real inline image instead of only ever being literal, unrendered text.
  /// Empty (not null) both before this loads and when the room genuinely
  /// has no image pack — [BCMessageBubble] treats "no known custom emoji"
  /// identically either way, so there's no separate "still loading" state
  /// to thread through.
  Map<String, String> customEmoji = const {};

  /// Loads [customEmoji] via `getRoomImagePack`/`getUserImagePack`
  /// (barechat_get_room_image_pack/barechat_get_user_image_pack — both local
  /// sync-cache reads, not live network round trips, same as
  /// [_loadTombstone]/[loadPowerLevels]'s own `getStateEvent` calls) so a
  /// room's AND the caller's own account-wide custom emoji are both known as
  /// soon as the room is opened, not only once the user has separately
  /// opened the sticker/emoji picker (see StickerService.loadPacks' own doc
  /// comment for that older, narrower on-demand-only behavior this
  /// deliberately doesn't share). See [mergeCustomEmojiPacks] for the
  /// room-vs-user precedence on a shortcode collision.
  Future<void> loadCustomEmoji() async {
    try {
      final roomRaw = await _backend.getRoomImagePack(roomId);
      final userRaw = await _backend.getUserImagePack();
      if (_disposed) return;
      customEmoji = mergeCustomEmojiPacks(
        roomPackRaw: roomRaw,
        userPackRaw: userRaw,
      );
    } catch (e) {
      debugPrint('Failed to load custom emoji: $e');
      if (_disposed) return;
      customEmoji = const {};
    }
    notifyListeners();
  }

  // ── ignored users (REQ-MOD-002) ─────────────────────────────────────
  /// The caller's current `m.ignored_user_list`, as Matrix user ids. Used by
  /// [filteredEvents] to hide an ignored user's messages from the timeline —
  /// previously this app tracked ignore/unignore as real account data
  /// (member_list.dart's Ignore/Unignore actions, backed by genuine
  /// matrix-sdk `account().ignore_user`/`unignore_user` calls) but never
  /// actually filtered anything with it: the timeline is built from the raw
  /// `/messages` REST response (see `barechat_get_messages`), which carries
  /// no such filtering, unlike matrix-sdk-ui's Timeline widget (not used
  /// here).
  Set<String> ignoredUserIds = {};

  /// Loads [ignoredUserIds] from `getIgnoredUsers()`. Called from
  /// [loadRoomInfo], which BCChatView.initState already calls right after
  /// constructing this controller (so a room entered after already having
  /// ignored someone filters correctly from the first render) and which
  /// the manual refresh button and a few other lifecycle points call again
  /// later, so a *new* ignore/unignore made mid-session (from
  /// member_list.dart, a different screen) is picked up without needing to
  /// recreate this controller.
  Future<void> loadIgnoredUsers() async {
    try {
      final ignored = await _backend.getIgnoredUsers();
      if (_disposed) return;
      ignoredUserIds = ignored.toSet();
    } catch (e) {
      debugPrint('Failed to load ignored users: $e');
    }
    if (_disposed) return;
    notifyListeners();
  }

  // Memo of [filteredEvents]: the core decides what is drawn, the answer is
  // kept until the events list is mutated ([_RevList.rev]), the settings or the
  // query change. Reading it costs a handful of comparisons, whatever the size
  // of the list.
  List<BCEvent> _filteredMemo = const [];
  int? _filteredMemoKey;

  int _filteredKey(bool hideState, bool hideAccount) {
    final evs = _events;
    return Object.hash(
      identityHashCode(evs),
      evs is _RevList ? evs.rev : -1,
      // Cheap guard for a list changed through an alias of the list that was
      // assigned (which no revision sees).
      evs.length,
      evs.isEmpty ? 0 : identityHashCode(evs.first),
      evs.isEmpty ? 0 : identityHashCode(evs.last),
      Object.hash(
        hideState,
        hideAccount,
        searchQuery,
        Object.hashAllUnordered(ignoredUserIds),
        _backend.userId,
        _reactionIds.length,
      ),
    );
  }

  /// The events the timeline draws, in the order of [events]. The core's
  /// timeline view decides which (reactions, thread replies, redactions,
  /// ignored senders, hidden state, search); this only builds its input and
  /// maps the answer back. Recomputed only when the events, the settings or
  /// the query changed; the same list object is returned until then. When the
  /// native library cannot be loaded the answer is empty, as the chat list's.
  List<BCEvent> get filteredEvents {
    final hideState = AppState().boolOf(SettingKeys.hideStateEvents);
    final hideAccount = AppState().boolOf(SettingKeys.hideAccountEvents);
    final key = _filteredKey(hideState, hideAccount);
    if (_filteredMemoKey == key) return _filteredMemo;
    final evs = events;
    List<BCEvent> result;
    try {
      final ids = RustSdkBackend.timelineVisibleIds(
        jsonEncode([for (final e in evs) _timelineEventJson(e)]),
        jsonEncode({
          'hide_state_events': hideState,
          'hide_account_events': hideAccount,
          'ignored_users': ignoredUserIds.toList(),
          'search_query': searchQuery,
          'known_reaction_ids': [
            for (final e in evs)
              if (e.redacted && _reactionIds.contains(e.id)) e.id,
          ],
        }),
        _backend.userId ?? '',
      );
      // The ids come back in the order of [evs]: walk both lists once.
      result = [];
      var at = 0;
      for (final id in ids) {
        while (at < evs.length && evs[at].id != id) {
          at++;
        }
        if (at == evs.length) break;
        result.add(evs[at++]);
      }
    } catch (e) {
      debugPrint('ChatController: core timeline view unavailable: $e');
      result = const [];
    }
    _filteredMemo = result;
    _filteredMemoKey = key;
    return result;
  }

  /// The keys of one event the core's timeline view reads. Only the parts of
  /// `content` it uses are sent.
  static Map<String, dynamic> _timelineEventJson(BCEvent e) {
    final c = e.content;
    return {
      'id': e.id,
      'sender_id': e.senderId,
      'body': e.body,
      'message_type': e.messageType,
      'event_type': e.eventType,
      'redacted': e.redacted,
      if (c != null)
        'content': {
          for (final k in const ['m.relates_to', 'redacts', 'reason'])
            if (c.containsKey(k)) k: c[k],
        },
    };
  }

  /// REQ-CHAT-058: currently-loaded events grouped by their real Matrix
  /// thread root (`m.relates_to.rel_type == "m.thread"`), oldest-first
  /// within each thread — the data source for both the "N replies" summary
  /// under a thread root in the main timeline and the thread view itself.
  /// Only reflects threads with at least one reply *currently loaded* in
  /// [events] (see [BCThreadView]'s own gap note about older, not-yet-loaded
  /// replies).
  Map<String, List<BCEvent>> groupedThreadReplies() =>
      groupThreadReplies(events);

  /// REQ-CHAT-058: send [text] as a reply within the thread rooted at
  /// [rootEventId]. [latestInThread] should be the most recent event
  /// already in the thread (or the root itself, if it has no replies yet)
  /// — carried as `m.in_reply_to` per the spec's "fallback" mechanism, so
  /// clients with no thread support still show a sane linear reply chain.
  Future<String?> sendThreadReply(
    String rootEventId,
    String latestInThread,
    String text,
  ) async {
    // REQ-CHAT-087: the bubble is on screen at once, carrying the m.thread
    // relation, before the mentions lookup and the send job. Dedupe is the
    // plain message's: the sync copy is absorbed by body (see
    // _isQueuedEchoOf) or, if it arrives first, kept while this bubble goes
    // away (see replaceOutgoing).
    final relatesTo = {
      'rel_type': 'm.thread',
      'event_id': rootEventId,
      'is_falling_back': true,
      'm.in_reply_to': {'event_id': latestInThread},
    };
    final outgoing = addOutgoing(
      text,
      BCEventStatus.sending,
      content: {'m.relates_to': relatesTo},
    );
    final sendDone = _inFlightSends[outgoing.id] = Completer<String?>();
    try {
      // REQ-CHAT-045: a thread reply can mention someone too. This path goes
      // through the generic sendMessage(json) call below (not the sendReply
      // FFI helper), so `m.mentions` is just another inline content field —
      // no native-side change needed here, unlike the sendEdit/sendReply
      // branches in sendText above.
      final mentions = await _buildMentions(text);
      final content = {
        'body': text,
        'msgtype': 'm.text',
        ...?(mentions != null ? {'m.mentions': mentions} : null),
        'm.relates_to': relatesTo,
      };
      final eventId = await _backend.sendMessage(roomId, jsonEncode(content));
      if (eventId != null) {
        final shown = confirmOutgoing(
          events,
          outgoing,
          () => BCEvent(
            eventId,
            senderId: _backend.userId,
            body: text,
            messageType: 'm.text',
            content: content,
            status: BCEventStatus.sent,
            originServerTs: DateTime.now().millisecondsSinceEpoch,
          ),
        );
        if (shown) notifyListeners();
      } else {
        // No event id: do not fabricate a confirmed bubble (unlike the
        // success-miss path); the in-flight bubble is simply dropped.
        events = events.where((x) => x.id != outgoing.id).toList();
        notifyListeners();
      }
      _inFlightSends.remove(outgoing.id);
      sendDone.complete(eventId);
      return eventId;
    } catch (e) {
      // REQ-CHAT-087: the caller shows the error and keeps the text in its
      // box; a failed bubble would offer a plain-text retry that drops the
      // thread relation, so it is taken back.
      events = events.where((x) => x.id != outgoing.id).toList();
      _inFlightSends.remove(outgoing.id);
      if (!sendDone.isCompleted) sendDone.complete(null);
      notifyListeners();
      rethrow;
    }
  }

  /// START_GROUPED_REACTIONS
  /// purpose: Aggregate every reaction event by the id of the event it
  ///   annotates, including one still delivered as `m.room.encrypted` with a
  ///   cleartext relation and this user's own not-yet-echoed local one.
  /// intent: The chip list used to match the `m.reaction` type alone, while
  ///   [BCEvent.isReaction] — what keeps a reaction out of the timeline and
  ///   out of the message count — also accepts the encrypted form. Using one
  ///   predicate for both keeps the bubble and the chip from disagreeing.
  /// END_GROUPED_REACTIONS
  Map<String, List<BCEvent>> groupedReactions() {
    final map = <String, List<BCEvent>>{};
    for (final ev in events) {
      if (!ev.isReaction || ev.redacted) continue;
      final relatesTo = ev.content?['m.relates_to'] as Map<String, dynamic>?;
      final targetId = relatesTo?['event_id']?.toString();
      if (targetId != null) map.putIfAbsent(targetId, () => []).add(ev);
    }
    return map;
  }

  int get loadedCount => events.length;

  String? get lastEventId => events.isNotEmpty ? events.first.id : null;

  int get reactionCount =>
      events.where((e) => e.eventType == 'm.reaction').length;

  bool get hasMedia => events.any((e) {
    final t = e.messageType;
    return t == 'm.image' || t == 'm.file' || t == 'm.audio' || t == 'm.video';
  });

  /// START_CHAT_CONTROLLER_MESSAGE_COUNT
  /// purpose: number of loaded events that are real messages (reactions excluded).
  /// END_CHAT_CONTROLLER_MESSAGE_COUNT
  int get messageCount => events.where((e) => !_isReactionEvent(e)).length;

  /// purpose: [messageCount] without deleted messages. A deleted message
  /// stays in the timeline as a placeholder (requirements/map/chat_timeline.xml,
  /// "replaced with a deletion marker") but is not a message to count in the
  /// header.
  /// Room-state events (joins, topic/name/avatar changes, encryption, power
  /// levels) are timeline rows but not messages, so the header does not count
  /// them.
  static bool _isMessageEventType(String? t) =>
      t == null ||
      !t.startsWith('m.room.') ||
      t == 'm.room.message' ||
      t == 'm.room.encrypted';

  int get liveMessageCount => events
      .where(
        (e) =>
            !_isReactionEvent(e) &&
            !e.redacted &&
            !e.isRedaction &&
            _isMessageEventType(e.eventType),
      )
      .length;

  List<BCEvent> get myMessages =>
      events.where((e) => isOutgoing(e) && !_isReactionEvent(e)).toList();

  /// REQ-CHAT-030: the message Up Arrow on an empty composer edits — the
  /// NEWEST own real message (redactions and redacted events are not
  /// messages), and only when the server accepted it. A newest message still
  /// sending (or failed) yields null: Up never falls back to an older one.
  BCEvent? upArrowEditTarget() {
    final newest = myMessages
        .where((e) => !e.isRedaction && !e.redacted)
        .firstOrNull;
    if (newest == null || newest.status != BCEventStatus.sent) return null;
    return newest;
  }

  /// REQ-E2EE-020: the single place a [BCRoom]'s encryption is read in, from
  /// either an explicit [loadRoomInfo] read or a live sync tick's already-
  /// delivered [BCRoom] (see the `onSync` listener above) — so the two call
  /// sites can't drift apart the way they used to, when only [loadRoomInfo]
  /// ever touched this field and a room's encryption state could flip true
  /// via nothing but a sync update while the open chat screen kept showing
  /// whatever it read at the last explicit refresh. Returns whether the
  /// value actually changed, so callers can fold that into their own
  /// notifyListeners() gating instead of firing on every tick unconditionally.
  bool _applyEncryptionState(BCRoom? room) {
    // No room object (not loaded, or the load failed) says nothing about
    // encryption: keep whatever is known instead of declaring "unencrypted".
    if (room == null || !room.encryptionReported) return false;
    return _recordEncryption(room.isEncrypted);
  }

  /// The one writer of [isEncrypted] and [encryptionKnown]: a sync/room read
  /// ([_applyEncryptionState]), the state probe, and a decrypted event all go
  /// through here. Matrix cannot switch encryption off, so a room once seen
  /// encrypted stays encrypted: a later "plain" is a stale or partial reading.
  /// Returns whether what the header shows changed.
  bool _recordEncryption(bool encrypted) {
    if (isEncrypted && !encrypted) return false;
    final changed = !encryptionKnown || encrypted != isEncrypted;
    encryptionKnown = true;
    isEncrypted = encrypted;
    return changed;
  }

  /// The single-room lookup does not report encryption, so ask for the
  /// room's `m.room.encryption` state directly. Only a positive answer (an
  /// `algorithm` is set) is trusted: an empty answer cannot tell "no such
  /// event" from "state not synced yet", so it leaves the state unknown
  /// rather than claiming the room is unencrypted.
  /// Returns true when it changed what the header shows.
  Future<bool> _probeEncryptionState() async {
    try {
      final raw = await _backend.getStateEvent(roomId, 'm.room.encryption');
      if (_disposed) return false;
      if (raw == null || raw.isEmpty) return false;
      final data = jsonDecode(raw);
      if (data is Map && data['algorithm'] is String) {
        return _recordEncryption(true);
      } else if (data is Map && data['unencrypted'] == true) {
        // The core asked the server, which said the room has no encryption.
        return _recordEncryption(false);
      }
    } catch (e) {
      debugPrint('Encryption state probe failed: $e');
    }
    return false;
  }

  /// A freshly joined room's sync entry can carry a stale member count (the
  /// joiner alone) and no encryption flag, and the room is not mentioned
  /// again until something happens in it. Ask the core directly for what is
  /// still missing, so the open chat reaches the server's truth without a
  /// reopen.
  Future<void> _completeJoinedState() async {
    var changed = false;
    try {
      if (memberCount <= 1) {
        final members = await _backend.getMembers(roomId);
        if (_disposed) return;
        final joined = members.where((m) => m.membership == 'join').length;
        if (joined > memberCount) {
          memberCount = joined;
          changed = true;
        }
      }
    } catch (e) {
      debugPrint('Joined state completion failed: $e');
    }
    if (changed) notifyListeners();
  }

  // ── loading ──────────────────────────────────────────────────────
  /// purpose: Load the room's header facts (name, topic, avatar, encryption,
  ///   member count), tombstone, power levels, ignored users and custom emoji.
  ///   Every backend read is awaited without blocking the UI isolate.
  Future<void> loadRoomInfo() async {
    try {
      final room = await _backend.getRoom(roomId);
      roomName = room?.name;
      roomTopic = room?.topic;
      roomAvatar = room?.avatarUrl;
      fullyRead = room?.fullyRead;
      _applyEncryptionState(room);
      _applyMemberCount(room);
      // The single-room lookup reports neither encryption nor a reliable
      // member count, and the local state read cannot tell "no encryption
      // event" from "state not synced yet". The merged room list already
      // holds what the sync that delivered the join reported, which may have
      // arrived before this controller existed (so its onSync listener never
      // saw it): take both facts from there.
      final synced = _backend.rooms.where((r) => r.id == roomId).firstOrNull;
      _applyEncryptionState(synced);
      _applyMemberCount(synced);
      if (_disposed) return;
      if (memberCount <= 1) unawaited(_completeJoinedState());
      isSpace = room?.isSpace ?? false;
      pinnedEventIds = _reconcilePins(room?.pinnedEventIds ?? const []);
      // REQ-CHAT-082: the header paints now; the encryption probe (a server
      // round-trip that can take seconds) must not hold it back.
      notifyListeners();
      if (!encryptionKnown) {
        unawaited(
          _probeEncryptionState().then((changed) {
            if (changed && !_disposed) notifyListeners();
          }),
        );
      }
    } catch (e) {
      debugPrint('Failed to load room info: $e');
    }
    // The reads that answer from the local store come first, the one that asks
    // the server (the ignored-user list is a fresh account-data fetch) last, so
    // a slow network delays only its own result.
    // REQ-CHAT-082: the four follow-up reads start together; each catches
    // its own errors, and each checks _disposed before it notifies.
    if (_disposed) return;
    await Future.wait([
      _loadTombstone(),
      loadPowerLevels(),
      loadCustomEmoji(),
      loadIgnoredUsers(),
    ]);
  }

  /// REQ-ROOM-014: read `m.room.tombstone` (if any) so the view can offer a
  /// "follow the upgrade" banner. `getStateEvent` already merges an
  /// event-type's content into one JSON object (see barechat_get_state_event)
  /// — for tombstone there's at most one such event (empty state key).
  Future<void> _loadTombstone() async {
    try {
      final raw = await _backend.getStateEvent(roomId, 'm.room.tombstone');
      if (_disposed) return;
      final tombstone = parseTombstone(raw);
      tombstoneReplacementRoomId = tombstone.replacementRoomId;
      tombstoneMessage = tombstone.message;
      notifyListeners();
    } catch (e) {
      debugPrint('Failed to load tombstone state: $e');
    }
  }

  /// Completes a room the server capped: pages the missing history once,
  /// starting from the `prev_batch` the sync carried.
  ///
  /// Seeding [nextToken] before the call is deliberate — `loadMessages` reads
  /// it to decide whether it is replacing the timeline or appending to it, and
  /// the right answer here is append: the tail is already on screen.
  ///
  /// Guarded by [_backfillingFromSync] because a sync tick repeats every ~35
  /// seconds and would otherwise start the same fetch again each time, with
  /// the page replacing nothing and the token drifting.
  Future<void> _backfillFromSync(String? prevBatch) async {
    if (prevBatch == null || prevBatch.isEmpty) return;
    // A token that arrives while a backfill runs is NOT dropped: each capped
    // sync's prev_batch points at its own gap (a burst of messages spans
    // several capped syncs), and the only copy of that pointer is this call.
    // It is queued and fetched once the running backfill ends. The same token
    // repeated by every ~35 s tick is queued once.
    if (_backfillingFromSync) {
      if (!_pendingBackfillTokens.contains(prevBatch)) {
        _pendingBackfillTokens.add(prevBatch);
      }
      return;
    }
    _backfillingFromSync = true;
    try {
      String? token = prevBatch;
      while (token != null) {
        try {
          // Keep paging backwards until a page reaches an event that is already
          // known (the gap is closed), the server has no more, or the safety
          // cap is hit. Pages are merged by id and never touch
          // [nextToken]/[hasMore]: those belong to the user's own scroll-back.
          String? pageToken = token;
          var pages = 0;
          while (pageToken != null && pageToken.isNotEmpty) {
            if (pages >= _maxBackfillPages) {
              debugPrint(
                'Capped-sync backfill stopped at $_maxBackfillPages pages',
              );
              break;
            }
            pages++;
            final result = await _backend.getMessages(
              roomId,
              from: pageToken,
              limit: 30,
            );
            if (_disposed) break;
            final known = {for (final e in events) e.id};
            final closed = result.events.any((e) => known.contains(e.id));
            final before = events.length;
            events = applyEdits(
              appendOlderPage(events, result.events),
              myUserId: _backend.userId,
            );
            if (events.length != before) notifyListeners();
            if (closed || result.events.isEmpty) break;
            pageToken = result.end;
          }
        } catch (e) {
          debugPrint('Failed to backfill capped sync: $e');
        }
        token = _pendingBackfillTokens.isEmpty
            ? null
            : _pendingBackfillTokens.removeAt(0);
      }
    } finally {
      _backfillingFromSync = false;
    }
  }

  static const int _maxBackfillPages = 20;
  bool _backfillingFromSync = false;
  final List<String> _pendingBackfillTokens = [];

  /// Set by [dispose]; async work that resumes after an await checks it so a
  /// room closed mid-load never notifies a disposed ChangeNotifier.
  bool _disposed = false;

  // START_load_messages_cache_first
  /// purpose: Load a page of the timeline. The first page (nextToken null)
  ///   shows the room's cached messages at once and quietly replaces them
  ///   with the network page; older pages (loadMore) wait for the network as
  ///   before. REQ-CHAT-075, REQ-CHAT-078.
  /// input: none (reads roomId and nextToken; null nextToken means the first page).
  /// output: a future that completes when the network page is applied or
  ///   the load failed.
  /// sideEffects: replaces events/hasMore/nextToken/loading/loadError/
  ///   showingCachedMessages and notifies listeners; reads the local cache and
  ///   calls the backend for messages; sends a read receipt and cancels the
  ///   room notification after the network page only; may restore failed
  ///   sends and reconcile pending sends.
  /// The event this controller last sent a read receipt for, null when none
  /// went out yet or the last one failed.
  String? _lastReceiptEventId;
  @visibleForTesting
  static Duration receiptMinInterval = const Duration(seconds: 1);
  Timer? _receiptGate;
  bool _receiptPending = false;

  /// purpose: Tell the server this room is read up to its newest event, once
  ///   per event.
  /// intent: A sync tick that changes an event in place (an edit, a decrypted
  ///   copy replacing an undecrypted one) or a page of older history leaves the
  ///   newest event as it was; a receipt for it again is a server round trip
  ///   that wakes every other member's sync for nothing.
  /// input: none (reads [events], the "Send read receipts" setting).
  /// output: none.
  /// sideEffects: calls the backend's markRead at most once for each newest
  ///   event id; an id that only exists locally (`~...`, a message or reaction
  ///   not yet confirmed) is never sent.
  void _sendReadReceiptForNewest() {
    if (!AppState().boolOf(SettingKeys.sendReadReceipts)) return;
    final target = events
        .where((e) => !e.id.startsWith('~'))
        .map((e) => e.id)
        .firstOrNull;
    if (target == null || target == _lastReceiptEventId) return;
    // A room that receives dozens of events a second would send a receipt
    // for each; at most one a second goes out. While the gate timer runs,
    // the newest event is only remembered (pending) and the gate's callback
    // sends it. Purely timer based: no wall-clock reads.
    if (_receiptGate != null) {
      _receiptPending = true;
      return;
    }
    _receiptGate = Timer(receiptMinInterval, _receiptGateFired);
    _postReceipt(target);
  }

  void _receiptGateFired() {
    _receiptGate = null;
    if (_disposed || !_receiptPending) return;
    _receiptPending = false;
    _sendReadReceiptForNewest();
  }

  void _postReceipt(String target) {
    _lastReceiptEventId = target;
    unawaited(
      Future<void>.sync(() => _backend.markRead(roomId, target)).catchError((
        Object e,
      ) {
        // A receipt that did not go out: the next change may try again.
        if (_lastReceiptEventId == target) _lastReceiptEventId = null;
      }),
    );
  }

  Future<void> loadMessages() async {
    // Set once the network call has answered or failed: a cache read that
    // resolves later must not touch events.
    var networkDone = false;
    var cachedShown = false;
    var wholesale = false;
    var liveMark = 0;
    try {
      final isInitialLoad = nextToken == null;
      if (isInitialLoad) {
        wholesale = true;
        _wholesaleLoads++;
        liveMark = _liveDuringLoad.length;
      }
      if (!isInitialLoad) {
        // A silent store must not hold an older page; the late load still
        // adds its ids to the set when it finishes.
        await reactionIdsLoaded.timeout(_reactionIdsWait, onTimeout: () {});
        if (_disposed) return;
      }
      final network = _backend.getMessages(
        roomId,
        from: nextToken,
        limit: 30,
      );
      if (isInitialLoad) {
        // The reaction-id set only decides which redacted events are hidden
        // as reactions, so the first paint does not wait for it; repaint once
        // it is known.
        unawaited(
          reactionIdsLoaded.then<void>((_) {
            if (!_disposed) notifyListeners();
          }, onError: (Object _) {}),
        );
        unawaited(
          roomMessagesCached(_backend.backend, roomId, limit: 30).then<void>((
            cached,
          ) async {
            // null (or empty) means "unknown", never "empty room".
            if (_disposed || networkDone) return;
            if (cached == null || cached.events.isEmpty) return;
            events = _preserveInFlightSending(
              applyEdits(
                _withLiveSince(_keepDeleted(cached.events), liveMark),
                myUserId: _backend.userId,
              ),
            );
            loading = false;
            cachedShown = true;
            if (_disposed || networkDone) return;
            notifyListeners();
          }, onError: (Object _) {}),
        );
      }
      final result = await network;
      networkDone = true;
      cachedShown = false;
      if (_disposed) return;
      if (isInitialLoad) {
        events = _preserveInFlightSending(
          applyEdits(
            _withLiveSince(_keepDeleted(result.events), liveMark),
            myUserId: _backend.userId,
          ),
        );
      } else {
        events = applyEdits(
          appendOlderPage(events, result.events),
          myUserId: _backend.userId,
        );
      }
      hasMore = result.end.isNotEmpty;
      nextToken = result.end;
      showingCachedMessages = result.fromCache;
      loading = false;
      loadingMore = false;
      loadError = null;
      // REQ-E2EE-010: hide (and, if we're the sender, redact) anything that
      // already expired while it wasn't loaded — e.g. self-destructing
      // history just paged in via loadMore(), or the 1s ticker hasn't run
      // yet since this reload. _sweepSelfDestructed's own notifyListeners
      // is skipped here since the call right below already covers it.
      _sweepSelfDestructed(notify: false);
      // REQ-CHAT-064/065: on the initial load (room just opened), restore
      // any message that's still durably queued but wasn't confirmed sent
      // before — `events` was JUST replaced wholesale from server history
      // above, which is exactly the moment that used to silently drop it.
      // Not run on a `loadMore()` older-history page: pending sends are
      // always "now", never part of older history.
      if (isInitialLoad) {
        if (_disposed) return;
        unawaited(_reconcilePendingSends());
      }
      notifyListeners();
      if (events.isNotEmpty) {
        _sendReadReceiptForNewest();
        _backend.cancelRoomNotification(roomId);
      }
      prefetchOGs();
    } catch (e) {
      if (_disposed) return;
      debugPrint('Failed to load messages: $e');
      networkDone = true;
      loading = false;
      loadingMore = false;
      // The cached page is already on screen: keep it and offer the retry.
      if (cachedShown) showingCachedMessages = true;
      loadError = describeLoadError(e);
      notifyListeners();
    } finally {
      if (wholesale && --_wholesaleLoads == 0) _liveDuringLoad.clear();
    }
  }

  // START_LIVE_DURING_LOAD
  // purpose: Keep what the live sync delivered while a first page was on its
  //   way, and replay it onto that page when it lands.
  // intent: The first page replaces the whole list. A message that reached the
  //   room by sync after the page was asked for is not in it, and a redaction
  //   applied meanwhile is lost with the list it was applied to, so a message
  //   erased in that window vanished instead of turning into a stub. The
  //   replay is the sync merge itself, so every order (page without the
  //   message, page with the original, page with the redacted copy) ends with
  //   the same list. The log lives only while a first-page load is in flight.
  int _wholesaleLoads = 0;
  final List<BCEvent> _liveDuringLoad = <BCEvent>[];

  List<BCEvent> _withLiveSince(List<BCEvent> page, int mark) {
    if (_liveDuringLoad.length <= mark) return page;
    return mergeIncomingEvents(
      page,
      _liveDuringLoad.sublist(mark),
      reactionIds: _reactionIds,
      myUserId: _backend.userId,
    );
  }
  // END_LIVE_DURING_LOAD

  // START_PRESERVE_INFLIGHT_SENDING
  // purpose: Keep an in-flight own send visible across a wholesale page swap.
  // intent: The initial load replaces the whole list; an own temp bubble whose
  //   send call has not returned yet is not in that page and would vanish until
  //   the send resolves. Carry such a bubble over (by id, no duplicate) so the
  //   sender keeps a local echo; the later confirm/reconcile replaces or drops
  //   it. Only this user's own still-sending temp bubbles — not queued/error.
  // END_PRESERVE_INFLIGHT_SENDING
  List<BCEvent> _preserveInFlightSending(List<BCEvent> page) {
    final mine = _backend.userId;
    final carry = events.where(
      (e) =>
          e.status == BCEventStatus.sending &&
          e.id.startsWith('temp-') &&
          e.senderId == mine &&
          !page.any((p) => p.id == e.id),
    );
    if (carry.isEmpty) return page;
    return [...carry, ...page];
  }
  // END_load_messages_cache_first

  // START_KEEP_DELETED
  // purpose: Keep a message this user deleted shown as deleted when a page
  //   fetched or cached before the server applied the redaction lands.
  // intent: deleteMessage swaps the bubble to a redacted copy at once, but
  //   loadMessages replaces the whole list with whatever the page holds, and a
  //   page requested (or cached) earlier still carries the original text, so
  //   the label vanished until the redaction synced. Ids are remembered from
  //   the swap until the server's own redacted copy or redaction event shows
  //   up, and forgotten when the redact fails; the set holds at most
  //   [_maxDeletedIds] ids.
  static const _maxDeletedIds = 256;
  final Set<String> _deletedIds = <String>{};

  void _rememberDeleted(String id) {
    _deletedIds.remove(id);
    _deletedIds.add(id);
    while (_deletedIds.length > _maxDeletedIds) {
      _deletedIds.remove(_deletedIds.first);
    }
  }

  /// Drops ids the server has now confirmed as redacted, from a page or tick.
  void _forgetConfirmedDeleted(List<BCEvent> incoming) {
    if (_deletedIds.isEmpty) return;
    for (final e in incoming) {
      if (e.redacted) _deletedIds.remove(e.id);
      final target = e.isRedaction ? e.redactsId : null;
      if (target != null) _deletedIds.remove(target);
    }
  }

  /// [page] with every event this controller deleted shown redacted.
  List<BCEvent> _keepDeleted(List<BCEvent> page) {
    if (_deletedIds.isEmpty) return page;
    _forgetConfirmedDeleted(page);
    if (_deletedIds.isEmpty) return page;
    var out = page;
    for (var i = 0; i < page.length; i++) {
      final t = page[i];
      if (t.redacted || !_deletedIds.contains(t.id)) continue;
      if (identical(out, page)) out = [...page];
      out[i] = BCEvent(
        t.id,
        senderId: t.senderId,
        senderName: t.senderName,
        body: '',
        formattedBody: '',
        messageType: t.messageType,
        eventType: t.eventType,
        originServerTs: t.originServerTs,
        redacted: true,
        status: t.status,
        content: <String, dynamic>{},
      );
    }
    return out;
  }
  // END_KEEP_DELETED

  Future<void> loadMore() async {
    if (loadingMore || !hasMore) return;
    loadingMore = true;
    notifyListeners();
    await loadMessages();
  }

  /// REQ-CHAT-056: fetches OG metadata for every URL in each message (via
  /// [extractUrls]), not just the first — [ogCache] ends up holding one
  /// [OGData] per successfully-fetched URL, in the order the URLs appear in
  /// the body, so a message with several links can show a preview card per
  /// link instead of at most one overall.
  ///
  /// Gated on the `linkPreviews` setting, and deliberately so: fetching OG
  /// metadata means this client issues an HTTP GET straight to whatever host
  /// a *received* message linked to (see `prefetchOG` in url_preview.dart —
  /// there is no homeserver-side `/preview_url` indirection), which hands that
  /// host the user's IP address and a timestamp. Doing that for every link in
  /// every message that merely scrolled past, while the UI honours the setting
  /// by hiding the card, would make "Show link previews: off" cosmetic — an
  /// unsolicited link from a hostile sender would still phone home. With the
  /// setting off nothing is fetched here at all; the per-message "tap to show
  /// this one" affordance (`_CollapsedLinkHint` in message_bubble.dart) does
  /// its own on-demand fetch, so opting in stays possible one link at a time.
  void prefetchOGs() {
    _pruneOgCache();
    if (!shouldPrefetchLinkPreviews()) return;
    for (final ev in events) {
      final urls = extractUrls(ev.body ?? '');
      if (urls.isEmpty) continue;
      // Re-run per event until every URL currently in the body has at
      // least been *attempted* — mirrors the old single-URL behavior's
      // "only skip once we've already got something for this event".
      final already = ogCache[ev.id] ?? const [];
      if (already.length >= urls.length) continue;
      for (final url in urls) {
        if (already.any((o) => o.url == url)) continue;
        final cached = fetchOG(url);
        if (cached != null) {
          ogCache.putIfAbsent(ev.id, () => []).add(cached);
        } else {
          prefetchOG(url).then((_) {
            if (_disposed) return;
            final og = fetchOG(url);
            if (og != null) {
              final list = ogCache.putIfAbsent(ev.id, () => []);
              if (!list.any((o) => o.url == url)) list.add(og);
              notifyListeners();
            }
          }).catchError((Object e) {
            // A failing link preview is not worth a user-visible error.
            debugPrint('Link preview fetch failed for $url: $e');
          });
        }
      }
    }
  }

  // REQ-CHAT-086
  /// REQ-CHAT-086: drops preview entries of events that left [events]
  /// (one pass over the list, then over the cache keys).
  void _pruneOgCache() {
    if (ogCache.isEmpty) return;
    final live = {for (final e in events) e.id};
    ogCache.removeWhere((id, _) => !live.contains(id));
  }

  // ── composer operations ──────────────────────────────────────────
  Map<String, dynamic> replyContent() {
    if (replyTo == null) return {};
    return {
      'm.relates_to': {
        'm.in_reply_to': {'event_id': replyTo!.id},
      },
    };
  }

  /// REQ-CHAT-025: a monotonic counter folded into every optimistic
  /// outgoing event's temporary id, alongside the wall-clock timestamp —
  /// belt-and-suspenders uniqueness so two rapid-fire sends (issue #1691,
  /// "10 messages in rapid succession") can never generate the same temp
  /// id even if the host clock's resolution isn't fine enough to tell two
  /// back-to-back calls apart (this matters for tests, which have no real
  /// scheduler delay between two synchronous calls).
  int _outgoingSeq = 0;

  /// In-flight [sendText] calls by optimistic bubble id: completes with the
  /// real event id once the send resolves, or null when it failed or was
  /// only queued. [deleteMessage] waits on it instead of sending the core a
  /// local id.
  final Map<String, Completer<String?>> _inFlightSends = {};

  /// Transaction id of a send that ended as [MessageQueuedException], by the
  /// optimistic bubble's id: a `temp-` bubble keeps its own id after the
  /// queue took the send, so this is how [deleteMessage] finds the queue
  /// request to abort. `queued-<txn>` bubbles carry the txn in their id.
  final Map<String, String> _queuedTxns = {};

  /// The send-queue transaction id behind [event], or null when none is known.
  String? _queuedTxnOf(BCEvent event) {
    if (event.id.startsWith('queued-')) {
      final txn = event.id.substring('queued-'.length);
      return txn.isEmpty ? null : txn;
    }
    return _queuedTxns[event.id];
  }

  /// Notes the transaction id of a send the queue took (see [_queuedTxns]).
  void _rememberQueued(BCEvent outgoing, Object error) {
    if (error is MessageQueuedException && error.localId.isNotEmpty) {
      _queuedTxns[outgoing.id] = error.localId;
    }
  }

  /// Own sends the user cancelled while their send call was still running
  /// (their bubble is already gone): the call's outcome decides what is left
  /// to undo, see [sendMedia] and [_sendVoice].
  final Set<String> _cancelledSends = {};

  /// Voice bubbles whose upload has finished and whose message send is
  /// running under the bubble id as send token (REQ-MEDIA-075).
  final Set<String> _voiceSending = {};

  /// Cancel (X) on an own attachment bubble that is still uploading or queued:
  /// no event reaches the room, now or after a restart. The bubble goes at
  /// once, before the backend answers; the answer is awaited after and only
  /// decides what else is undone (REQ-MEDIA-074).
  /// Other sends in the room are untouched. A send still running is named to
  /// the core by its bubble id (the token [sendMedia] started it with), a
  /// queued one by its transaction id. When the backend says it was already
  /// sent (`false`), this falls back to [deleteMessage] (redaction), which
  /// waits for the real event id. A voice message is sent with its bubble id
  /// as send token (REQ-MEDIA-075), so once its upload has finished the core
  /// aborts the send before any event is created, exactly like an attachment:
  /// the room never sees it. While the voice is still uploading nothing has
  /// been sent yet: the cancel is noted and [_sendVoice] sends nothing.
  Future<bool> cancelUpload(BCEvent event) async {
    final txn = _queuedTxnOf(event);
    final inFlight = _inFlightSends.containsKey(event.id);
    final voiceUploading = event.messageType == 'm.audio' &&
        inFlight &&
        txn == null &&
        !_voiceSending.contains(event.id);
    final deferred = inFlight && txn == null;
    var cancelled = false;
    // Marked first: the running send call may end while the backend answers.
    if (deferred) _cancelledSends.add(event.id);
    // The user pressed Cancel: the bubble goes at once. The core's answer can
    // come late (its send queue lock, a cut network) and only decides what
    // else has to be undone. The queue txn stays known until then, because
    // the fallback delete needs it.
    final at = events.indexWhere((e) => e.id == event.id);
    if (!_disposed && at >= 0) {
      events = events.where((e) => e.id != event.id).toList();
      notifyListeners();
    }
    if (txn != null || (inFlight && !voiceUploading)) {
      try {
        cancelled = await _backend.cancelSend(roomId, txn ?? event.id);
      } catch (e) {
        debugPrint('Cancel of send ${txn ?? event.id} failed: $e');
      }
    } else if (inFlight) {
      cancelled = true;
    }
    if (!cancelled) {
      _cancelledSends.remove(event.id);
      if (_disposed) return false;
      // Already sent (or the core could not cancel): the delete path takes
      // the message back and needs the bubble in the list to stub it.
      if (at >= 0 && !events.any((e) => e.id == event.id)) {
        final list = [...events];
        list.insert(at.clamp(0, list.length), event);
        events = list;
        notifyListeners();
      }
      return deleteMessage(event);
    }
    if (_disposed) return true;
    _queuedTxns.remove(event.id);
    return true;
  }

  /// A cancel was granted, yet the send call ended with the event on the
  /// server: redact it so the room does not keep a message the user cancelled.
  Future<void> _redactCancelled(String eventId) async {
    try {
      await _backend.redact(roomId, eventId);
    } catch (e) {
      debugPrint('Redact of cancelled send $eventId failed: $e');
    }
  }

  /// A cancel was granted before the send call reported its queue
  /// transaction: take that request out of the queue now.
  Future<void> _cancelQueuedLate(String txn) async {
    try {
      if (txn.isNotEmpty) await _backend.cancelSend(roomId, txn);
    } catch (e) {
      debugPrint('Late cancel of queued send $txn failed: $e');
    }
  }

  /// How long a delete waits for the confirmed copy of a send the queue no
  /// longer held (see [_abortQueuedSend]). Tests shorten it.
  @visibleForTesting
  static Duration abortRaceWait = const Duration(seconds: 90);

  /// The confirmed copy of the queued send [txn] behind [echo] in [events],
  /// or null while none has arrived. A copy that is already redacted counts:
  /// the core redacts a send deleted while in flight once the server answers,
  /// and that redaction may land before this delete looks.
  BCEvent? _confirmedTwinOf(BCEvent echo, String txn) {
    return events
        .where(
          (e) =>
              e.id.startsWith(r'$') &&
              e.status != BCEventStatus.queued &&
              !e.isReaction &&
              e.senderId == _backend.userId &&
              (e.transactionId == txn || _isQueuedEchoOf(echo, e)),
        )
        .firstOrNull;
  }

  /// Waits up to [abortRaceWait] for [_confirmedTwinOf] to find the twin.
  Future<BCEvent?> _awaitConfirmedTwin(BCEvent echo, String txn) async {
    final now = _confirmedTwinOf(echo, txn);
    if (now != null) return now;
    final done = Completer<BCEvent?>();
    void check() {
      final twin = _confirmedTwinOf(echo, txn);
      if (twin != null && !done.isCompleted) done.complete(twin);
    }

    addListener(check);
    final timer = Timer(abortRaceWait, () {
      if (!done.isCompleted) done.complete(null);
    });
    try {
      return await done.future;
    } finally {
      timer.cancel();
      removeListener(check);
    }
  }

  /// Takes the still-queued own message [event] back out of the core's send
  /// queue. `aborted` removes the bubble and reports true. `not_found` means
  /// the queue no longer holds the request, which includes the server having
  /// confirmed it just before the abort: the message may exist on the server,
  /// so the bubble is not just dropped. The confirmed copy with the same
  /// transaction id is awaited (up to [abortRaceWait]) and redacted like any
  /// confirmed send; if it never shows up the bubble stays and the delete is
  /// reported as failed. `already_sent` (the request went out and could not be
  /// taken back) takes the same path as `not_found`; a backend error keeps
  /// the bubble.
  Future<bool> _abortQueuedSend(
    BCEvent event,
    String txn, {
    String? reason,
  }) async {
    final String outcome;
    try {
      outcome = await _backend.abortPendingSend(roomId, txn);
    } catch (e) {
      debugPrint('Abort of queued send $txn failed: $e');
      return false;
    }
    if (_disposed) return false;
    // already_sent: the request is on its way and its confirmed copy follows
    // exactly like after not_found; giving up here left the message undeleted.
    if (outcome == 'not_found' || outcome == 'already_sent') {
      final twin = await _awaitConfirmedTwin(event, txn);
      if (twin == null) {
        debugPrint('Queued send $txn left the queue but never confirmed');
        return false;
      }
      _queuedTxns.remove(event.id);
      events = events.where((e) => e.id != event.id).toList();
      notifyListeners();
      // Already redacted on the server: the delete is done, a second
      // redaction would add nothing.
      if (twin.redacted) return true;
      return deleteMessage(twin, reason: reason);
    }
    if (outcome != 'aborted') return false;
    _queuedTxns.remove(event.id);
    events = events.where((e) => e.id != event.id).toList();
    notifyListeners();
    return true;
  }

  /// Inserts a new optimistic outgoing text event and returns the actual
  /// [BCEvent] object (not just its id), so [sendText] can find and update
  /// *this specific* bubble once the send resolves — see [sendText]'s own
  /// comment on why `events.first` used to be wrong for this.
  BCEvent addOutgoing(
    String text,
    BCEventStatus status, {
    Map<String, dynamic>? content,
  }) {
    final event = BCEvent(
      'temp-${_outgoingSeq++}-${DateTime.now().microsecondsSinceEpoch}',
      senderId: _backend.userId,
      body: text,
      messageType: 'm.text',
      originServerTs: DateTime.now().millisecondsSinceEpoch,
      status: status,
      content: content,
    );
    events.insert(0, event);
    notifyListeners();
    return event;
  }

  /// Insert an own event the send call has just confirmed (e.g. location) and
  /// clear the reply target. Goes through [insertConfirmedOutgoing]: the event
  /// can already be in the list.
  void addLocalEvent(BCEvent event) {
    insertConfirmedOutgoing(events, event);
    replyTo = null;
    notifyListeners();
  }

  void startReply(BCEvent e) {
    replyTo = e;
    editing = null;
    notifyListeners();
  }

  void startEdit(BCEvent e) {
    editing = e;
    replyTo = null;
    notifyListeners();
  }

  void cancelReply() {
    replyTo = null;
    notifyListeners();
  }

  void cancelEdit() {
    editing = null;
    notifyListeners();
  }

  Future<void> sendText(String text) async {
    final editTarget = editing;
    if (editTarget != null) {
      // Leave edit mode as soon as the edit is handed to sending: the
      // backend send is a polled job that can take minutes, and a second
      // sendText() during that wait must go out as a new message, not as
      // another edit of the same target.
      editing = null;
      composerSendError = null;
      notifyListeners();
      // REQ-CHAT-011: preserve the original event's msgtype across the edit
      // (e.g. m.emote/m.notice) instead of always downgrading to m.text.
      final editMsgtype = editTarget.messageType ?? 'm.text';
      // REQ-MEDIA-044: for a media message, [text] is a caption, not the
      // whole body — editBodyFor composes with mediaBodyFor so clearing the
      // caption box falls back to the message's current body instead of
      // sending an empty one.
      final editBody = editBodyFor(editTarget, text);
      // REQ-CHAT-087: the edited text is on screen before the server answers
      // (and before the mentions lookup, which can read the member list over
      // the network); a failed edit puts the original event back.
      // START_EDIT_LOCAL_ECHO
      // purpose: Update the edited bubble IN PLACE as the original message
      //   carrying its new content (`m.new_content`), never as a
      //   replacement event of its own, and do it BEFORE the send is awaited.
      // intent: The previous echo rewrote the original into an `m.replace`
      //   of itself with no `eventType`, so the server's own m.replace had
      //   no target to fold into and the timeline ended up with two bubbles
      //   carrying the edited body (live dump: two elements, both marked
      //   edited, one with eventType null). Keeping the original id and
      //   type lets [applyEdits] land the sync-delivered edit on this very
      //   element instead of next to it. The echo used to wait for the send
      //   job, which can take minutes on a slow network; now it goes in at
      //   once and [original] is what a failure restores.
      // Found by event id, not object identity: a sync may already have
      // swapped the original for a new instance. If it is no longer in the
      // timeline there is nothing to update.
      BCEvent? original;
      BCEvent? echo;
      final at = events.indexWhere((x) => x.id == editTarget.id);
      if (at >= 0) {
        final current = events[at];
        original = current;
        echo = BCEvent(
          editTarget.id,
          senderId: _backend.userId,
          body: editBody,
          messageType: editMsgtype,
          eventType: current.eventType ?? 'm.room.message',
          originServerTs: current.originServerTs,
          // REQ-MEDIA-044: keep the attachment's url/file/info in the local
          // echo (a media edit must not drop the attachment locally), and
          // mark it edited the same way a server-applied edit is marked
          // (see BCEvent.isEdited).
          content: {
            ...?(current.content ?? editTarget.content),
            'm.new_content': {'body': editBody, 'msgtype': editMsgtype},
          },
        );
        events[at] = echo;
        notifyListeners();
      }
      // END_EDIT_LOCAL_ECHO
      try {
        // REQ-CHAT-045: an edit can mention someone new too, not just a
        // freshly-composed message.
        final editMentions = await _buildMentions(editBody);
        // REQ-MEDIA-044: the native side needs the original event's own
        // url/file/info to build a media-preserving replacement — without
        // this, editing an image/video/file/audio message's caption used to
        // silently convert it into a text-only replacement server-side,
        // losing the attachment. Only sent (and only required) for a media
        // msgtype; null for a plain text/emote/notice edit.
        final originalContentJson =
            kMediaEditMsgTypes.contains(editMsgtype) &&
                editTarget.content != null
            ? jsonEncode(editTarget.content)
            : null;
        await _backend.sendEdit(
          roomId,
          editTarget.id,
          editBody,
          msgtype: editMsgtype,
          mentionsJson: editMentions != null ? jsonEncode(editMentions) : null,
          originalContentJson: originalContentJson,
        );
      } catch (e) {
        debugPrint('Edit failed: $e');
        // REQ-CHAT-087: take the local echo back. Only when the element is
        // still the echo this call put in; anything a sync put there since
        // is newer than this failure.
        if (original != null) {
          final i = events.indexWhere((x) => identical(x, echo));
          if (i >= 0) events[i] = original;
        }
        // Surface the failure, and put the user back into edit mode for
        // that message unless the composer has since been used for
        // something else (a newer edit or reply must not be clobbered).
        composerSendError = e;
        if (editing == null && replyTo == null) editing = editTarget;
        notifyListeners();
      }
      return;
    }

    final replyTarget = replyTo;
    if (replyTarget != null) {
      // Same as the edit branch: leave reply mode when sending starts.
      replyTo = null;
      composerSendError = null;
      notifyListeners();
      // REQ-CHAT-087: the reply bubble is on screen at once, before the
      // mentions lookup (which can read the member list over the network)
      // and before the send job answers. It carries the reply relation from
      // its first frame (REQ-CHAT-042: no pop-in of the quote); the sync
      // copy is absorbed by body like a plain message's (see
      // _isQueuedEchoOf), and a copy that wins the race is kept while this
      // bubble goes away (see replaceOutgoing).
      final replyToId = replyTarget.id;
      final outgoing = addOutgoing(
        text,
        BCEventStatus.sending,
        content: {
          'm.relates_to': {
            'm.in_reply_to': {'event_id': replyToId},
          },
        },
      );
      final sendDone = _inFlightSends[outgoing.id] = Completer<String?>();
      try {
        // REQ-CHAT-045: a mention inside a reply now attaches m.mentions
        // too, not just on the plain-compose path.
        final replyMentions = await _buildMentions(text);
        // REQ-E2EE-010: a reply composed while a self-destruct timer is
        // armed now carries the same absolute-expiry field a plain message
        // does — see selfDestructReplyContent's doc comment above for why
        // this needs the generic sendMessage(json) path instead of
        // sendReply for this one case.
        final selfDestructAfter = selfDestructTimer;
        final expiresAtMs = selfDestructAfter != null
            ? DateTime.now().add(selfDestructAfter).millisecondsSinceEpoch
            : null;
        String? eventId;
        Map<String, dynamic>? localContent;
        if (expiresAtMs != null) {
          localContent = selfDestructReplyContent(
            text: text,
            replyToEventId: replyToId,
            expiresAtMs: expiresAtMs,
            mentions: replyMentions,
          );
          eventId = await _backend.sendMessage(
            roomId,
            jsonEncode(localContent),
          );
        } else {
          eventId = await _backend.sendReply(
            roomId,
            replyToId,
            text,
            mentionsJson: replyMentions != null
                ? jsonEncode(replyMentions)
                : null,
          );
          // REQ-CHAT-042 fix ("the reply mention does not flicker on
          // send"): the confirmed bubble keeps `m.relates_to.m.in_reply_to`
          // and `m.mentions`, so the reply-quote block does not pop in or
          // out when the id is swapped.
          localContent = {
            'm.mentions': ?replyMentions,
            'm.relates_to': {
              'm.in_reply_to': {'event_id': replyToId},
            },
          };
        }
        if (eventId == null) {
          throw StateError('reply returned no event id');
        }
        final shown = confirmOutgoing(
          events,
          outgoing,
          () => BCEvent(
            eventId!,
            senderId: _backend.userId,
            body: text,
            messageType: 'm.text',
            originServerTs: DateTime.now().millisecondsSinceEpoch,
            status: BCEventStatus.sent,
            content: localContent,
          ),
        );
        if (shown) notifyListeners();
        _inFlightSends.remove(outgoing.id);
        sendDone.complete(eventId);
      } catch (e) {
        debugPrint('Reply failed: $e');
        // REQ-CHAT-087: the bubble is taken back instead of being left as a
        // failed one: a retry of a failed bubble resends its text as a plain
        // message and would lose the reply relation. The reply target is put
        // back in the composer (below) and the error is shown, as before.
        events = events.where((x) => x.id != outgoing.id).toList();
        _inFlightSends.remove(outgoing.id);
        if (!sendDone.isCompleted) sendDone.complete(null);
        composerSendError = e;
        if (editing == null && replyTo == null) replyTo = replyTarget;
        notifyListeners();
      }
      return;
    }

    // REQ-CHAT-025 (issue #1691, "Fluffychat Hangs" under rapid-fire
    // sends): keep a handle on THIS call's own optimistic bubble. Every
    // status update below looks it up via `events.indexOf(outgoing)`
    // (BCEvent's `==` is id+senderId-based, and this event's temp id is
    // guaranteed unique — see addOutgoing) instead of blindly touching
    // `events.first`, which broke the moment a second sendText() call
    // could be in flight at the same time: whichever call's network
    // round-trip happened to resolve first would find the OTHER call's
    // more-recently-inserted bubble sitting at index 0 and overwrite it
    // with its own (wrong) result, corrupting that other message's status/
    // event id with no way to detect it happened.
    final outgoing = addOutgoing(text, BCEventStatus.sending);
    final sendDone = _inFlightSends[outgoing.id] = Completer<String?>();
    // REQ-E2EE-010: tag the content with an absolute expiry when a
    // self-destruct timer is armed (see BCEvent.selfDestructContentKey).
    // Forces the full sendMessage(json) path below (like html/mentions
    // already do) instead of the plain sendTextMessage fast path, since
    // that one has no way to carry a custom content field.
    final selfDestructAfter = selfDestructTimer;
    final expiresAtMs = selfDestructAfter != null
        ? DateTime.now().add(selfDestructAfter).millisecondsSinceEpoch
        : null;
    final selfDestructField = expiresAtMs != null
        ? {
            BCEvent.selfDestructContentKey: {'expires_at': expiresAtMs},
          }
        : null;
    try {
      String? eventId;
      final html = markdownToHtml(text);
      final mentions = await _buildMentions(text);
      if (html != null || mentions != null || selfDestructField != null) {
        eventId = await _backend.sendMessage(
          roomId,
          jsonEncode({
            'body': text,
            'msgtype': 'm.text',
            if (html != null) ...{
              'format': 'org.matrix.custom.html',
              'formatted_body': html,
            },
            'm.mentions': ?mentions,
            ...?selfDestructField,
          }),
        );
      } else {
        eventId = await _backend.sendTextMessage(roomId, text);
      }
      // A send that neither throws nor yields an event id has not been
      // confirmed; leaving the bubble in `sending` for ever (the old
      // behaviour) is a silent failure, so route it to the failure path.
      if (eventId == null) {
        throw StateError('send returned no event id');
      }
      {
        final shown = confirmOutgoing(
          events,
          outgoing,
          () => BCEvent(
            eventId!,
            senderId: _backend.userId,
            body: text,
            messageType: 'm.text',
            originServerTs: DateTime.now().millisecondsSinceEpoch,
            status: BCEventStatus.sent,
            content: selfDestructField,
          ),
        );
        if (shown) notifyListeners();
      }
      _inFlightSends.remove(outgoing.id);
      sendDone.complete(eventId);
    } catch (e) {
      // REQ-CHAT-064/065: a message the backend could only durably queue
      // (offline, or a recoverable send error — matrix-sdk's own persisted
      // send queue, see MessageQueuedException's own doc comment) is NOT
      // the same fact as one that's actually been given up on. Marking it
      // `error` here would be exactly the bug this fix closes: the old
      // code treated every failure identically, and that bubble had no
      // persisted counterpart at all, so it silently vanished the moment
      // the room was reopened. `queued` bubbles are re-discovered on the
      // next `loadMessages()`/sync-tick reconciliation (see
      // _reconcilePendingSends) via the backend's own durable queue, not
      // from this in-memory list surviving.
      final status = e is MessageQueuedException
          ? BCEventStatus.queued
          : BCEventStatus.error;
      _rememberQueued(outgoing, e);
      // A send the core gave up on but still HOLDS (it lists it as a wedged
      // pending send under this txn): the bubble takes the core's id, and
      // the core's own can_retry decides Retry (see _adoptFailed).
      final bubbleId = e is MessageFailedException && e.localId.isNotEmpty
          ? 'queued-${e.localId}'
          : outgoing.id;
      final replaced = replaceOutgoing(
        events,
        outgoing,
        () => BCEvent(
          bubbleId,
          senderId: _backend.userId,
          body: text,
          messageType: 'm.text',
          originServerTs: DateTime.now().millisecondsSinceEpoch,
          status: status,
        ),
      );
      // The bubble can be gone from [events] by now (loadMessages() replaces
      // the list wholesale while a send is in flight); a failed send must
      // still be shown, so put it back instead of dropping it.
      var shown = replaced;
      if (!replaced && !events.any((x) => x.id == bubbleId)) {
        events.insert(
          0,
          BCEvent(
            bubbleId,
            senderId: _backend.userId,
            body: text,
            messageType: 'm.text',
            originServerTs: outgoing.originServerTs,
            status: status,
          ),
        );
        shown = true;
      }
      if (e is MessageFailedException) unawaited(_reconcilePendingSends());
      if (shown) notifyListeners();
      debugPrint('Send failed: $e');
      _inFlightSends.remove(outgoing.id);
      if (!sendDone.isCompleted) sendDone.complete(null);
    }
  }

  /// Discard on a failed own send: the core is the only holder of a failed
  /// outgoing message, so the core drops it ([MatrixBackend.abortPendingSend]
  /// by the bubble's txn; this also removes a failed-before-queue entry) and
  /// the bubble goes. A bubble with no txn (a send the core could not hold,
  /// nothing was queued) is only a local bubble. Not [deleteMessage]: a
  /// failed bubble's id was never a server event.
  Future<void> discardFailedSend(BCEvent event) async {
    final txn = _queuedTxnOf(event);
    events.remove(event);
    _queuedTxns.remove(event.id);
    notifyListeners();
    if (txn == null) return;
    try {
      await _backend.abortPendingSend(roomId, txn);
    } catch (e) {
      debugPrint('Discard of failed send $txn failed: $e');
    }
  }

  /// REQ-CHAT-045: build the `m.mentions` field (the structured,
  /// intentional-mentions metadata Matrix added alongside the legacy
  /// display-name-in-body convention — see #2945) for [text], by matching
  /// `@<token>` substrings against the room's current member list (by
  /// display name or MXID local part) plus a literal `@room`. Returns null
  /// when [text] mentions no one, so the caller can skip attaching the
  /// field entirely rather than sending an empty one.
  Future<Map<String, dynamic>?> _buildMentions(String text) async {
    if (!text.contains('@')) return null;
    final userIds =
        await _resolveMentions(text, await _membersForMentions(text), 'user_ids');
    final roomMention = text.contains('@room');
    if (userIds.isEmpty && !roomMention) return null;
    return {
      if (userIds.isNotEmpty) 'user_ids': userIds,
      if (roomMention) 'room': true,
    };
  }

  /// REQ-CHAT-045: the matching itself (which member ids a text mentions,
  /// which `@token`s match nobody) lives in the core
  /// (`barechat_resolve_mentions`); [key] is `user_ids` or `unmatched`. A core
  /// failure means "no mentions found", never a failed send, as a failed
  /// members fetch always did.
  Future<List<String>> _resolveMentions(
    String text,
    List<BCUser> members,
    String key,
  ) async {
    try {
      final r = await _backend.resolveMentions(text, members);
      return [for (final v in (r[key] as List? ?? const [])) v.toString()];
    } catch (_) {
      return const [];
    }
  }

  Future<List<BCUser>> _safeMembers() async {
    try {
      return await _backend.getMembers(roomId);
    } catch (_) {
      return const [];
    }
  }

  /// purpose: The members to match the `@tokens` of [text] against. Reads the
  ///   local store first (no request); the full read happens only when the
  ///   local list is empty or leaves a token unmatched, so a member the local
  ///   store has not seen yet is never dropped from `m.mentions`.
  Future<List<BCUser>> _membersForMentions(String text) async {
    try {
      final local = await _backend.getMembersLocal(roomId);
      if (local.isNotEmpty) {
        final r = await _backend.resolveMentions(text, local);
        if ((r['unmatched'] as List? ?? const []).isEmpty) return local;
      }
    } catch (_) {
      // Fall through to the full read.
    }
    return _safeMembers();
  }

  /// REQ-CHAT-045 (#2945, "confirm mentions with invalid syntax are either
  /// fixed or reported"): the `@token`s in [text] that the core's
  /// `resolve_mentions` (via [_buildMentions]) silently drops from `m.mentions`
  /// because they don't match any current room member — see that function in
  /// native/barechat_core/src/lib.rs for exactly what counts as one. Exposed so the composer can warn the
  /// sender right when they send, without blocking or altering the send
  /// itself. Returns an empty list (no members fetch at all) when [text]
  /// has no `@` to begin with, same short-circuit as [_buildMentions].
  Future<List<String>> unmatchedMentions(String text) async {
    if (!text.contains('@')) return const [];
    return _resolveMentions(text, await _membersForMentions(text), 'unmatched');
  }

  /// Sends a sticker as the Matrix spec event `m.sticker` (its own event type,
  /// content `body`/`info`/`url`, no `msgtype`). [mxcUrl] is the sticker's own
  /// (plain, pack-uploaded) media — see [BareChatBackend.prepareStickerMedia]
  /// for why an encrypted room needs it re-uploaded rather than referenced
  /// as-is (Matrix spec "Sending encrypted attachments" — this is one of the
  /// two confirmed unencrypted-media-in-an-encrypted-room sites, alongside
  /// sendMedia below). Sent through [BareChatBackend.sendEvent]: the persisted
  /// send queue, so an offline sticker is queued like a message and goes out
  /// as `m.sticker` later.
  Future<void> sendSticker(String mxcUrl) async {
    final media = await _backend.prepareStickerMedia(roomId, mxcUrl);
    if (media == null) return;
    final json = jsonEncode({
      'body': 'Sticker',
      // The spec requires `info`; the core's media answer may lack it.
      'info': <String, dynamic>{},
      ...media,
      ...replyContent(),
    });
    String? eventId;
    try {
      eventId = await _backend.sendEvent(roomId, 'm.sticker', json);
    } on MessageQueuedException catch (q) {
      // Offline or a recoverable error: the core keeps the send durably queued
      // (and sends it again, as m.sticker, after a restart). Show it as a
      // queued bubble, as a text message is.
      final bubble = BCEvent(
        'temp-${_outgoingSeq++}-${DateTime.now().microsecondsSinceEpoch}',
        senderId: _backend.userId,
        eventType: 'm.sticker',
        body: 'Sticker',
        messageType: 'm.sticker',
        content: media,
        originServerTs: DateTime.now().millisecondsSinceEpoch,
        status: BCEventStatus.queued,
      );
      _rememberQueued(bubble, q);
      events.insert(0, bubble);
      replyTo = null;
      notifyListeners();
      return;
    }
    if (eventId != null) {
      // The sync copy of this sticker can be in the list already: it can reach
      // sync before the send call returns, as a text message's does.
      insertConfirmedOutgoing(
        events,
        BCEvent(
          eventId,
          senderId: _backend.userId,
          eventType: 'm.sticker',
          body: 'Sticker',
          messageType: 'm.sticker',
          content: media,
          originServerTs: DateTime.now().millisecondsSinceEpoch,
        ),
      );
      replyTo = null;
      notifyListeners();
    }
  }

  /// Upload bytes then send as media of [msgtype]. Returns null on failure.
  ///
  /// Uploads via [BareChatBackend.uploadMediaForRoom], which transparently
  /// sends an encrypted attachment (`content.file`) instead of a plain
  /// `content.url` when this room is end-to-end encrypted — matrix-sdk's
  /// room.send() below only ever E2EE's the message envelope, never
  /// attachment bytes, so without this every photo/video/file sent into an
  /// "encrypted" room sat in plaintext on the homeserver's media repo. See
  /// upload_bytes_for_room in native/barechat_core/src/lib.rs.
  ///
  /// When [thumbnailBytes] is given (FC #518 — video poster frames), it is
  /// uploaded as a second, separate media item and referenced from
  /// `info.thumbnail_url`/`info.thumbnail_file` (whichever the room's
  /// encryption state produced — see above) per the Matrix spec, so
  /// receivers can show a poster frame without downloading the full video.
  /// [width]/[height]/[durationMs] populate `info.w`/`info.h`/`info.duration`
  /// when known, so the timeline and fullscreen viewer can lay the content
  /// out at its correct aspect ratio (FC #1962) before it has loaded.
  /// REQ-CHAT-024 (#630's image/file half — the voice half was fixed via
  /// VoiceUseCase's own lastFailedPath/retryUpload separately): previously
  /// this method inserted nothing into [events] until the *entire* upload
  /// (and, for a room with a video thumbnail, a second upload) plus the
  /// final `sendMessage` all succeeded — an offline image/file send just
  /// silently vanished with no local timeline entry at all, unlike
  /// [sendText]'s `addOutgoing`. It also had no try/catch, so a thrown
  /// exception (the real shape of an offline failure — see
  /// `RustSdkBackend._awaitJob`, which throws rather than returning null)
  /// propagated to the caller with nothing shown in the timeline either.
  ///
  /// Now a "sending" bubble is inserted up front, same as text, and
  /// [replaceOutgoing] resolves it to either the final sent bubble (full
  /// `content` with `url`/`file`/`info`) or an `error`-status bubble on any
  /// failure — including one from the upload step itself, not just the
  /// final send. One real limitation, called out honestly rather than
  /// papered over: unlike voice (which keeps the recorded file on disk),
  /// nothing here re-uploads from scratch on retry — [bytes] only exists
  /// for the duration of this call. [canRetrySend] reflects that: an
  /// error bubble only offers the generic retry-the-same-content action
  /// ([retrySend]) once its `content` already has a real `url`/`file`
  /// (i.e. the upload itself succeeded and only the final `sendMessage`
  /// failed) — never for an upload-stage failure, which would otherwise
  /// silently resend a `msgtype` event with no attachment at all.
  ///
  /// [caption] (REQ-MEDIA-044) is the sender-typed caption to use as the
  /// message `body` instead of [filename] — see [mediaBodyFor]. Null/absent
  /// for every call site that has no caption UI (batch file/GIF sends), in
  /// which case the pre-existing filename-as-body behavior is unchanged.
  Future<String?> sendMedia(
    List<int> bytes,
    String mimeType,
    String filename,
    String msgtype, {
    List<int>? thumbnailBytes,
    String? thumbnailMimeType,
    int? thumbnailWidth,
    int? thumbnailHeight,
    int? width,
    int? height,
    int? durationMs,
    String? caption,
    bool videoNote = false,
  }) async {
    // From here to the core the file is only in memory: it is on the list an
    // account switch waits for and keeps.
    final listed = OutgoingFiles.count(roomId, filename);
    if (listed == 0) {
      OutgoingFiles.expect(
        OutgoingFile(
          roomId,
          filename,
          mimeType,
          () async => bytes,
          caption: caption ?? '',
        ),
      );
    }
    try {
      return await _sendMedia(
        bytes,
        mimeType,
        filename,
        msgtype,
        thumbnailBytes: thumbnailBytes,
        thumbnailMimeType: thumbnailMimeType,
        thumbnailWidth: thumbnailWidth,
        thumbnailHeight: thumbnailHeight,
        width: width,
        height: height,
        durationMs: durationMs,
        caption: caption,
        videoNote: videoNote,
      );
    } finally {
      // Still listed: it never reached the core and never will from here.
      if (OutgoingFiles.count(roomId, filename) == (listed == 0 ? 1 : listed)) {
        OutgoingFiles.done(roomId, filename);
      }
    }
  }

  Future<String?> _sendMedia(
    List<int> bytes,
    String mimeType,
    String filename,
    String msgtype, {
    List<int>? thumbnailBytes,
    String? thumbnailMimeType,
    int? thumbnailWidth,
    int? thumbnailHeight,
    int? width,
    int? height,
    int? durationMs,
    String? caption,
    bool videoNote = false,
  }) async {
    // REQ-CHAT-049 (#2533/#2835/#3114): the wallpaper picker already gets a
    // specific validation error for a bad pick (theme_settings.dart's
    // _pickWallpaper); ordinary message attachments had no size validation
    // at all, so a huge or corrupt file just failed obscurely deep inside
    // the upload — a generic network/timeout error, or a bare `null`
    // return the caller can't explain to the user — instead of a clear,
    // specific message identifying the actual problem. Checked before even
    // the placeholder bubble is created, so an oversized file never shows a
    // doomed "sending" bubble at all — the thrown exception propagates
    // straight to the caller's own showError handling (chat_view.dart's
    // _sendStaged and friends already catch and surface it).
    checkAttachmentSize(
      bytes.length,
      serverLimitBytes: await _backend.serverUploadLimit(),
    );
    final body = mediaBodyFor(filename, caption);
    final outgoing = BCEvent(
      'temp-${_outgoingSeq++}-${DateTime.now().microsecondsSinceEpoch}',
      senderId: _backend.userId,
      body: body,
      messageType: msgtype,
      originServerTs: DateTime.now().millisecondsSinceEpoch,
      status: BCEventStatus.sending,
    );
    events.insert(0, outgoing);
    notifyListeners();
    // Lets deleteMessage wait for the real event id of this still-unsent
    // bubble (see sendText); completed with null when the send fails.
    final sendDone = _inFlightSends[outgoing.id] = Completer<String?>();
    String? sentId;
    void markFailed() {
      final replaced = replaceOutgoing(
        events,
        outgoing,
        () => BCEvent(
          outgoing.id,
          senderId: _backend.userId,
          body: body,
          messageType: msgtype,
          originServerTs: DateTime.now().millisecondsSinceEpoch,
          status: BCEventStatus.error,
        ),
      );
      if (replaced) notifyListeners();
    }

    // REQ-CHAT-064/065's own recorded gap ("media/voice sends still go
    // through their own upload+send path, unchanged by this fix"): this used
    // to be two separate network steps — uploadMediaForRoom (one-shot,
    // unpersisted) followed by sendMessage — so a kill or offline drop
    // between them, or during the upload itself, lost the attachment
    // outright with nothing durably on disk. Now routed through
    // MatrixBackend.sendMedia, which durably caches the bytes to matrix-sdk's
    // own SqliteMediaStore BEFORE any network attempt (see
    // barechat_send_media's doc comment in native/barechat_core/src/lib.rs)
    // — the same guarantee sendText already has via MessageQueuedException.
    final replyId = replyTo?.id;
    try {
      final result = await _backend.sendMedia(
        roomId,
        bytes,
        mimeType,
        filename,
        caption: caption,
        replyEventId: replyId,
        width: width,
        height: height,
        durationMs: durationMs,
        // sendMedia (this method) never sends a voice message — voice notes
        // go through sendVoiceMessage/VoiceUseCase, a separate path below —
        // so this is never MSC3245-marked here.
        isVoice: false,
        videoNote: videoNote,
        thumbnailBytes: thumbnailBytes,
        thumbnailMimeType: thumbnailMimeType,
        thumbnailWidth: thumbnailWidth,
        thumbnailHeight: thumbnailHeight,
        // Names this send for cancelUpload while it runs (the queue
        // transaction id is not known to us before this call returns).
        sendToken: outgoing.id,
      );
      final eventId = result?['event_id']?.toString();
      if (eventId == null) {
        if (!_cancelledSends.contains(outgoing.id)) markFailed();
        return null;
      }
      sentId = eventId;
      if (_cancelledSends.remove(outgoing.id)) {
        // Cancelled, but the send had already gone out: the bubble is gone
        // from the timeline and the room has the message, so take it back
        // the only way left.
        unawaited(_redactCancelled(eventId));
        return eventId;
      }
      // `content` (the real url/file/info) comes from the send queue's own
      // ReplacedLocalEvent update, captured server-side — see
      // MatrixBackend.sendMedia's own doc comment for why this can't just
      // wait for the next sync tick: mergeIncomingEvents never replaces an
      // event id already present in [events].
      final content = result?['content'] as Map<String, dynamic>?;
      final shown = confirmOutgoing(
        events,
        outgoing,
        () => BCEvent(
          eventId,
          senderId: _backend.userId,
          body: body,
          messageType: msgtype,
          content: content,
          originServerTs: DateTime.now().millisecondsSinceEpoch,
        ),
      );
      if (shown) {
        replyTo = null;
        notifyListeners();
      }
      return eventId;
    } catch (e) {
      if (e is MessageCancelledException) {
        // cancelUpload already took the bubble out; nothing was sent.
        _cancelledSends.remove(outgoing.id);
        return null;
      }
      if (e is MessageQueuedException && _cancelledSends.remove(outgoing.id)) {
        unawaited(_cancelQueuedLate(e.localId));
        return null;
      }
      // Same "durably queued is not the same fact as given up" distinction
      // sendText's catch block already makes — see its own comment.
      final status = e is MessageQueuedException
          ? BCEventStatus.queued
          : BCEventStatus.error;
      _rememberQueued(outgoing, e);
      // A refused upload (413 M_TOO_LARGE) leaves its request wedged in the
      // core's send queue and the core reports its txn
      // (MessageFailedException): the failed bubble is that request's one
      // bubble, under the core's id, and the core's can_retry decides Retry.
      final bubbleId = e is MessageFailedException && e.localId.isNotEmpty
          ? 'queued-${e.localId}'
          : outgoing.id;
      final replaced = replaceOutgoing(
        events,
        outgoing,
        () => BCEvent(
          bubbleId,
          senderId: _backend.userId,
          body: body,
          messageType: msgtype,
          originServerTs: DateTime.now().millisecondsSinceEpoch,
          status: status,
        ),
      );
      if (e is MessageFailedException) unawaited(_reconcilePendingSends());
      if (replaced) notifyListeners();
      debugPrint('Send media failed: $e');
      return null;
    } finally {
      _inFlightSends.remove(outgoing.id);
      if (!sendDone.isCompleted) sendDone.complete(sentId);
    }
  }

  /// REQ-CHAT-024 (closing this ID's remaining voice gap): previously a
  /// failed voice upload was surfaced ONLY as a transient SnackBar
  /// (chat_view.dart's old `_showVoiceUploadFailedSnackBar`) — if it was
  /// dismissed or timed out before the user tapped Retry, there was no
  /// persistent affordance left in the timeline to find the preserved
  /// recording again, even though `VoiceUseCase.lastFailedPath` genuinely
  /// still held the file on disk. Now a "sending" `m.audio` bubble is
  /// inserted up front and resolved via [replaceOutgoing] to either the
  /// final sent bubble or an `error`-status one — surviving a dismissed/
  /// timed-out SnackBar exactly like [sendText]/[sendMedia] already do.
  ///
  /// [voice] is the caller's own [VoiceUseCase] instance (chat_view.dart
  /// holds one per chat screen already) — passed in rather than owned
  /// here, since it also owns the recorder itself (`startRecording`),
  /// which stays chat_view.dart's job; this method only takes over from
  /// the point a recording has already been stopped and is ready to
  /// upload.
  Future<void> sendVoiceMessage(VoiceUseCase voice, {int? durationMs}) async {
    final outgoing = BCEvent(
      'temp-${_outgoingSeq++}-${DateTime.now().microsecondsSinceEpoch}',
      senderId: _backend.userId,
      body: 'Voice message',
      messageType: 'm.audio',
      originServerTs: DateTime.now().millisecondsSinceEpoch,
      status: BCEventStatus.sending,
    );
    events.insert(0, outgoing);
    notifyListeners();
    await _sendVoice(voice, outgoing, durationMs);
  }

  /// Sends the finished recording as an ordinary attachment through the core
  /// ([MatrixBackend.sendMedia] with `isVoice`): the core stores the bytes,
  /// uploads and sends them through its send queue, so a failed voice
  /// message is held by the core under its txn exactly like a failed
  /// attachment, and its Retry/Discard are the core's too
  /// ([retryPending]/[discardFailedSend]). The Dart side keeps no copy of the
  /// recording to resend. The bubble id is the send token (REQ-MEDIA-075), so
  /// cancelUpload can abort the send at any point before the event exists.
  Future<void> _sendVoice(
    VoiceUseCase voice,
    BCEvent outgoing,
    int? durationMs,
  ) async {
    final sendDone = _inFlightSends[outgoing.id] = Completer<String?>();
    String? sentId;
    RecordedVoice? rec;
    try {
      rec = await voice.stopRecording();
      if (rec == null) {
        // Nothing recorded (no recording running, or its file is gone):
        // there is nothing to send and nothing the core could hold.
        _markVoiceUnsent(outgoing);
        return;
      }
      if (_cancelledSends.remove(outgoing.id)) {
        await voice.releaseRecording(rec);
        return;
      }
      final content = voice.buildVoiceContent(
        const <String, dynamic>{},
        durationMs: durationMs,
      );
      _voiceSending.add(outgoing.id);
      final result = await _backend.sendMedia(
        roomId,
        rec.bytes,
        rec.mimeType,
        rec.filename,
        replyEventId: replyTo?.id,
        durationMs: durationMs,
        isVoice: true,
        sendToken: outgoing.id,
      );
      final eventId = result?['event_id']?.toString();
      if (eventId == null) {
        if (!_cancelledSends.contains(outgoing.id)) _markVoiceUnsent(outgoing);
        return;
      }
      await voice.releaseRecording(rec);
      if (_cancelledSends.remove(outgoing.id)) {
        unawaited(_redactCancelled(eventId));
        sentId = eventId;
        return;
      }
      final shown = confirmOutgoing(
        events,
        outgoing,
        () => BCEvent(
          eventId,
          senderId: _backend.userId,
          body: 'Voice message',
          messageType: 'm.audio',
          content: (result?['content'] as Map<String, dynamic>?) ?? content,
          originServerTs: DateTime.now().millisecondsSinceEpoch,
        ),
      );
      sentId = eventId;
      if (shown) notifyListeners();
    } catch (e) {
      if (_cancelledSends.remove(outgoing.id) || e is MessageCancelledException) {
        // Cancelled: the core aborted the send (nothing reached the room) or
        // it ended queued, in which case that request is taken out now.
        if (e is MessageQueuedException) unawaited(_cancelQueuedLate(e.localId));
        if (rec != null) await voice.releaseRecording(rec);
        return;
      }
      _rememberQueued(outgoing, e);
      // Queued or failed-and-held: the core owns the bytes now, the temp
      // recording is no longer needed. A failure the core could not hold
      // keeps the file (nothing else has the recording).
      if (rec != null && (e is MessageQueuedException || e is MessageFailedException)) {
        await voice.releaseRecording(rec);
      }
      final status = e is MessageQueuedException
          ? BCEventStatus.queued
          : BCEventStatus.error;
      final bubbleId = e is MessageFailedException && e.localId.isNotEmpty
          ? 'queued-${e.localId}'
          : outgoing.id;
      final replaced = replaceOutgoing(
        events,
        outgoing,
        () => BCEvent(
          bubbleId,
          senderId: _backend.userId,
          body: 'Voice message',
          messageType: 'm.audio',
          originServerTs: DateTime.now().millisecondsSinceEpoch,
          status: status,
        ),
      );
      if (replaced) notifyListeners();
      if (e is MessageFailedException) unawaited(_reconcilePendingSends());
      debugPrint('Send voice failed: $e');
    } finally {
      _voiceSending.remove(outgoing.id);
      _inFlightSends.remove(outgoing.id);
      if (!sendDone.isCompleted) sendDone.complete(sentId);
    }
  }

  /// A voice send that never reached the core (nothing recorded, or the core
  /// did not take it): an `error` bubble with no txn, so no Retry — the core
  /// holds nothing to resend. Discard removes the bubble.
  void _markVoiceUnsent(BCEvent outgoing) {
    final replaced = replaceOutgoing(
      events,
      outgoing,
      () => BCEvent(
        outgoing.id,
        senderId: _backend.userId,
        body: 'Voice message',
        messageType: 'm.audio',
        originServerTs: DateTime.now().millisecondsSinceEpoch,
        status: BCEventStatus.error,
      ),
    );
    if (replaced) notifyListeners();
  }

  /// Sends the wedged own message [event] again through the core's send
  /// queue (same transaction id, so it can neither duplicate nor reorder).
  /// Only offered for events whose [BCEvent.canRetry] the core set. On
  /// `retried` the bubble goes back to queued; any other answer, or a core
  /// error, leaves it failed and reports false.
  Future<bool> retryPending(String txnId) async {
    final id = 'queued-$txnId';
    final String result;
    try {
      result = await _backend.retryPendingSend(roomId, txnId);
    } catch (e) {
      debugPrint('Retry of pending send $txnId failed: $e');
      return false;
    }
    if (_disposed || result != 'retried') return false;
    final i = events.indexWhere((e) => e.id == id);
    if (i >= 0) {
      events[i].status = BCEventStatus.queued;
      notifyListeners();
    }
    return true;
  }

  /// REQ-E2EE-010: local half of the self-destruct convention (see
  /// BCEvent.selfDestructContentKey for the full picture). Removes any
  /// currently-loaded event whose timer has elapsed from [events] — this is
  /// what actually makes the message "disappear" for *this* viewer, and
  /// happens unconditionally regardless of who sent it or whether the
  /// network redaction below succeeds. Best-effort on top of that: if this
  /// client is the one that originally sent the message, also ask the
  /// server to redact it for real, so other participants' clients (and
  /// anything rendering the room outside BareChat) lose it too. That second
  /// part can silently fail (offline, lost power level, ...) without this
  /// viewer ever seeing an error — "disappears without errors" only needs
  /// to hold true for their own view, which the unconditional local removal
  /// guarantees.
  void _sweepSelfDestructed({bool notify = true}) {
    final now = DateTime.now();
    final active = events.where((e) => e.selfDestructAt != null).toList();
    if (active.isEmpty) return;
    final expired = active
        .where((e) => e.isSelfDestructExpiredAt(now))
        .toList();
    for (final e in expired) {
      events.remove(e);
      if (e.senderId != null && e.senderId == _backend.userId) {
        unawaited(
          _backend
              .redact(roomId, e.id, reason: 'self-destruct-expired')
              .catchError((error) {
                debugPrint(
                  'ChatController: self-destruct redact($roomId, ${e.id}) failed: $error',
                );
              }),
        );
      }
    }
    // Even when nothing expired *this* tick, an active timer means the
    // visible countdown badge needs to keep ticking down.
    if (notify) notifyListeners();
  }

  /// REQ-CHAT-064/065: re-render whatever the backend's own durable send
  /// queue still has pending for this room — the fix for the live audit's
  /// "navigate away and back makes it vanish" finding. Before this, a
  /// pending/failed send existed ONLY as an in-memory [BCEvent] in this
  /// controller's own `events` list; [loadMessages] replacing `events`
  /// wholesale from server history (on room open, or a later reload) had no
  /// way to know it should keep it, so it silently disappeared even though
  /// the message itself was never actually lost.
  ///
  /// Called once after every [loadMessages] (so reopening the room restores
  /// any still-queued bubble) and once per sync tick (so a bubble
  /// disappears the moment it's no longer pending — either because it was
  /// actually sent, in which case the real event shows up separately via
  /// the normal [mergeIncomingEvents] merge, or because it was aborted).
  /// Deliberately tolerant of the backend call failing (e.g. an older
  /// backend/test fake with no real queue) — this is reconciliation on top
  /// of the timeline, never a hard dependency for it to render.
  /// START_ECHO_ABSORBED
  /// purpose: Remember which queue entries already arrived as real events.
  /// intent: The confirmed event can reach sync before the send queue drops
  ///   its entry; the entry must not bring the echo back on the next
  ///   reconcile. An echo with a `queued-<txn>` id names its entry; a
  ///   not-yet-renamed queued bubble is matched to its entry by body.
  /// END_ECHO_ABSORBED
  final Set<String> _absorbedTxns = <String>{};
  final List<String> _absorbedBodies = <String>[];

  void _noteAbsorbedEchoes(List<BCEvent> echoes) {
    for (final e in echoes) {
      if (e.id.startsWith('queued-')) {
        _absorbedTxns.add(e.id.substring('queued-'.length));
      } else {
        _absorbedBodies.add(e.body ?? '');
      }
    }
  }

  Future<void> _reconcilePendingSends() async {
    List<Map<String, dynamic>> pending;
    try {
      pending = await _backend.getPendingSends(roomId);
    } catch (_) {
      return;
    }
    if (_disposed) return;
    _absorbedTxns.retainAll(
      pending.map((p) => p['transaction_id']?.toString() ?? ''),
    );
    if (pending.isEmpty) {
      _absorbedBodies.clear();
    }
    final pendingIds = pending
        .map((p) => 'queued-${p['transaction_id']}')
        .toSet();
    final before = events.length;
    events.removeWhere(
      (e) =>
          (e.status == BCEventStatus.queued ||
              (e.status == BCEventStatus.error &&
                  e.id.startsWith('queued-'))) &&
          !pendingIds.contains(e.id),
    );
    var inserted = false;
    // A send whose call has not returned yet already has its optimistic
    // bubble; the SDK queue lists the same request meanwhile. Each in-flight
    // bubble absorbs one queue entry with the same text, otherwise the
    // request shows twice (one bubble per copy).
    final inFlightBodies = <String>[
      for (final e in events)
        if (e.status == BCEventStatus.sending &&
            e.senderId == _backend.userId)
          e.body ?? '',
    ];
    for (final p in pending) {
      final id = 'queued-${p['transaction_id']}';
      final known = events.indexWhere((e) => e.id == id);
      if (known >= 0) {
        // The bubble is already there; the core's word on it can still change
        // (a retried send wedges again, a queued one wedges): follow it.
        final old = events[known];
        final wedgedNow = p['wedged'] == true;
        final nowStatus = wedgedNow ? BCEventStatus.error : BCEventStatus.queued;
        final nowRetry = wedgedNow && p['can_retry'] == true;
        if (old.status != nowStatus || old.canRetry != nowRetry) {
          events[known] = BCEvent(
            old.id,
            senderId: old.senderId,
            body: old.body,
            messageType: old.messageType,
            originServerTs: old.originServerTs,
            status: nowStatus,
            canRetry: nowRetry,
          );
          inserted = true;
        }
        continue;
      }
      if (_absorbedTxns.contains(p['transaction_id']?.toString())) continue;
      if (_absorbedBodies.remove(p['body']?.toString() ?? '')) {
        _absorbedTxns.add(p['transaction_id']?.toString() ?? '');
        continue;
      }
      if (inFlightBodies.remove(p['body']?.toString() ?? '')) continue;
      final wedged = p['wedged'] == true;
      events.insert(
        0,
        BCEvent(
          id,
          senderId: _backend.userId,
          body: p['body']?.toString() ?? '',
          messageType: p['msgtype']?.toString() ?? 'm.text',
          originServerTs:
              (p['created_at_ms'] as num?)?.toInt() ??
              DateTime.now().millisecondsSinceEpoch,
          // A wedged (non-recoverable) request will NOT be auto-retried by
          // the backend — that's the one queued case that genuinely IS
          // "given up", so it renders (and offers retry) like any other
          // BCEventStatus.error bubble.
          status: wedged ? BCEventStatus.error : BCEventStatus.queued,
          canRetry: wedged && p['can_retry'] == true,
        ),
      );
      inserted = true;
    }
    if (events.length != before || inserted) notifyListeners();
  }

  /// Redacts [event] and reports whether it succeeded, instead of throwing.
  /// REQ-MOD-003 now lets a moderator attempt this on messages they didn't
  /// send, where the homeserver is the real permission check and may reject
  /// it (insufficient power level) — returning a bool rather than throwing
  /// lets the single-message flow (chat_view.dart's `_deleteMessage`) show a
  /// "Delete failed" error on `false`, while the two fire-and-forget callers
  /// (thread_view.dart's onDelete, chat_view.dart's bulk-selection delete)
  /// keep their pre-existing behavior of not needing a try/catch of their
  /// own — an unawaited/uncaught exception from here would previously have
  /// only been logged either way.
  Future<bool> deleteMessage(
    BCEvent event, {
    String? reason,
    void Function(Object error)? onError,
  }) async {
    // The deleted-message stub goes in before the redact round-trip, not
    // after it: the send-queue job confirmation and the sync tick carrying
    // the server-applied redaction can lag far behind the homeserver under
    // load, and a stub that waits for them leaves the original text on
    // screen for the whole window. Same shape history and applyRedactions
    // give a redacted message, kept at its place so the bubble shows at
    // once. A revoked reaction is bookkeeping, not a bubble, but the same
    // confirmation lag held its chip on screen for the whole window too,
    // so it drops out at once here — the mirror of the local echo
    // [sendReaction] inserts.
    // START_DELETE_ECHO_TWIN
    // purpose: A queued send can show twice for a moment, as the local echo
    //   and as the confirmed event. Deleting either copy deletes the message
    //   once: the echo goes away, and the confirmed copy is the one redacted.
    // END_DELETE_ECHO_TWIN
    // A bubble with a local id has no event on the server to redact, and the
    // core rejects anything but a `$` id: never send it one.
    if (!event.isReaction &&
        event.senderId == _backend.userId &&
        !event.id.startsWith(r'$') &&
        (event.id.startsWith('temp-') || event.id.startsWith('queued-'))) {
      final inFlight = _inFlightSends[event.id];
      if (inFlight != null) {
        // The send call has not returned, yet the delete still reacts at
        // once: the tombstone goes in now, not after the await. Under a
        // loaded homeserver the send round-trip can outlast the whole
        // delete acceptance window with the original text still on screen.
        // The body stays on the stub on purpose: the sync tick delivering
        // the confirmed copy absorbs the echo by that body (see
        // _isQueuedEchoOf), so the copy never lands as a second bubble;
        // the redacted flag alone drives the tombstone render.
        BCEvent? stubbed;
        BCEvent? original;
        final pre = events.indexWhere((e) => identical(e, event));
        if (pre >= 0 && !events[pre].redacted) {
          original = events[pre];
          stubbed = BCEvent(
            original.id,
            senderId: original.senderId,
            senderName: original.senderName,
            body: original.body,
            formattedBody: original.formattedBody,
            messageType: original.messageType,
            eventType: original.eventType,
            originServerTs: original.originServerTs,
            redacted: true,
            status: original.status,
            content: original.content,
          );
          events = [...events]..[pre] = stubbed;
          notifyListeners();
        }
        // Restores the pre-delete bubble when the message turns out to
        // survive: a queued send the queue no longer held (the abort
        // reported so), or a redact that failed once the real id was known.
        bool undoIfStillStubbed() {
          final at = events.indexWhere((e) => identical(e, stubbed));
          if (at >= 0 && original != null) {
            events = [...events]..[at] = original;
            notifyListeners();
          }
          return false;
        }

        final realId = await inFlight.future;
        if (realId == null) {
          // A send that ended in the queue is still going out: abort it
          // instead of only hiding the bubble.
          final txn = _queuedTxnOf(event);
          if (txn != null) {
            final ok = await _abortQueuedSend(event, txn, reason: reason);
            return ok || undoIfStillStubbed();
          }
          events = events.where((e) => e.id != event.id).toList();
          notifyListeners();
          return true;
        }
        // The send resolved: rename the stub to the real id and clear the
        // body the way the confirmed-copy tombstone does, so the confirmed
        // copy merges by id (knownIds) instead of duplicating the bubble.
        if (stubbed != null) {
          final at = events.indexWhere((e) => identical(e, stubbed));
          if (at >= 0 && !events.any((e) => e.id == realId)) {
            events = [...events]
              ..[at] = BCEvent(
                realId,
                senderId: event.senderId,
                senderName: stubbed.senderName,
                body: '',
                formattedBody: '',
                messageType: stubbed.messageType,
                eventType: stubbed.eventType,
                originServerTs: stubbed.originServerTs,
                redacted: true,
                status: stubbed.status,
                content: <String, dynamic>{},
              );
            notifyListeners();
          }
        }
        final real = events.where((e) => e.id == realId).firstOrNull;
        final ok = await deleteMessage(
          real ??
              BCEvent(
                realId,
                senderId: event.senderId,
                body: event.body,
                messageType: event.messageType,
                originServerTs: event.originServerTs,
              ),
          reason: reason,
        );
        return ok || undoIfStillStubbed();
      }
      final twin = events
          .where(
            (e) =>
                e.id.startsWith(r'$') &&
                e.status != BCEventStatus.queued &&
                !e.redacted &&
                !e.isReaction &&
                _isQueuedEchoOf(event, e),
          )
          .firstOrNull;
      if (twin != null) {
        events = events.where((e) => e.id != event.id).toList();
        notifyListeners();
        return deleteMessage(twin, reason: reason);
      }
      // No confirmed copy and no send call to wait for: the request may still
      // go out, so hiding the bubble without telling the queue would say a
      // message is deleted while it is sent. Take it out of the queue; with no
      // known transaction id (or if that fails) the delete is reported as
      // failed and the bubble stays.
      final txn = _queuedTxnOf(event);
      if (txn == null) return false;
      return _abortQueuedSend(event, txn, reason: reason);
    }
    if (!event.isReaction && event.senderId == _backend.userId) {
      if (event.status == BCEventStatus.queued) {
        final twin = events
            .where(
              (e) =>
                  e.status != BCEventStatus.queued &&
                  !e.redacted &&
                  !e.isReaction &&
                  _isQueuedEchoOf(event, e),
            )
            .firstOrNull;
        if (twin != null) {
          events = events.where((e) => e.id != event.id).toList();
          notifyListeners();
          return deleteMessage(twin, reason: reason);
        }
      } else if (events.any((e) => _isQueuedEchoOf(e, event))) {
        events = events.where((e) => !_isQueuedEchoOf(e, event)).toList();
        notifyListeners();
      }
    }
    BCEvent? swapped;
    BCEvent? original;
    final pre = events.indexWhere((e) => e.id == event.id);
    if (pre >= 0 && !events[pre].redacted) {
      final t = events[pre];
      original = t;
      if (event.isReaction) {
        events = [...events]..removeAt(pre);
        notifyListeners();
      } else {
        swapped = BCEvent(
          t.id,
          senderId: t.senderId,
          senderName: t.senderName,
          body: '',
          formattedBody: '',
          messageType: t.messageType,
          eventType: t.eventType,
          originServerTs: t.originServerTs,
          redacted: true,
          status: t.status,
          content: <String, dynamic>{},
        );
        events = [...events]..[pre] = swapped;
        _rememberDeleted(event.id);
        notifyListeners();
      }
    }
    if (event.isReaction) _revokedReactionIds.add(event.id);
    try {
      await _backend.redact(roomId, event.id, reason: reason);
      final at = events.indexWhere((e) => e.id == event.id);
      if (at >= 0 && event.isReaction) {
        // A revoked reaction is bookkeeping, not a bubble: it goes away.
        events = [...events]..removeAt(at);
      }
      // REQ-CHAT-023: redacting a pinned message left it "pinned" forever
      // server-side — pinned_event_ids has no server-side cleanup of its
      // own on redaction (Matrix doesn't do this automatically), so a
      // client that deletes a pinned message is the only thing that ever
      // would. Best-effort: a failure here (e.g. lost power level) still
      // leaves the message itself deleted, which is the primary action.
      if (pinnedEventIds.contains(event.id)) {
        pinnedEventIds = List.of(pinnedEventIds)..remove(event.id);
        unawaited(
          _backend.unpinEvent(roomId, event.id).catchError((error) {
            debugPrint(
              'ChatController: unpinEvent($roomId, ${event.id}) after delete failed: $error',
            );
          }),
        );
      }
      notifyListeners();
      return true;
    } catch (e) {
      debugPrint('Delete failed: $e');
      onError?.call(e);
      if (event.isReaction) _revokedReactionIds.remove(event.id);
      _deletedIds.remove(event.id);
      // Undo the optimistic swap only while the list still holds exactly
      // it: once a sync tick carries the server-applied redaction, the
      // merged instance replaces ours and that server-won state stays.
      final at = events.indexWhere((n) => identical(n, swapped));
      if (at >= 0) {
        events = [...events]..[at] = original!;
        notifyListeners();
      }
      // The revoked chip returns the same way it left at once — unless a
      // sync tick already carried the server's copy back while the redact
      // was failing: that server-won state stays.
      if (event.isReaction && original != null) {
        final back = events.indexWhere((n) => n.id == original!.id);
        if (back < 0) {
          events = [...events]
            ..insert(pre.clamp(0, events.length), original);
          notifyListeners();
        }
      }
      return false;
    }
  }

  // ── bulk redact / "clean an entire room's messages" (REQ-MOD-003) ──────
  //
  // See BulkRedactRunner below for the actual implementation — pulled out
  // as a standalone class (not a method here) so it needs no ChatController
  // instance at all: room_settings.dart, which has no open chat timeline,
  // is the real caller, and constructing a throwaway ChatController just to
  // reach this would start a live sync subscription and a 1s ticker (see
  // this class's constructor) for no reason.
  //
  // Known, pre-existing limitation this inherits rather than introduces: if
  // this room's timeline happens to be open live in another screen while a
  // bulk clear runs, that screen's own sync listener ([mergeIncomingEvents])
  // only ever *adds* unseen event ids — it never revisits an already-loaded
  // event's content, so an already-displayed message doesn't flip to
  // "(redacted)" there until that screen reloads/re-paginates. The
  // redaction itself is fully real server-side the moment each call
  // succeeds; this is purely a "how fast does an already-open other view
  // notice" gap, and it equally affects the single-message
  // [deleteMessage] path above when someone else's client redacts — not
  // something this bulk pass introduces or need fix to be honest about its
  // own job (actually removing the messages).

  /// START_SEND_REACTION_LOCAL_ECHO
  /// purpose: Show this user's reaction chip at once, before sync echoes the
  ///   server event, and take it back if the send fails.
  /// intent: `sendReaction` only awaits the backend call; the reaction event
  ///   itself comes back later through sync. Without a local copy the chip
  ///   stayed absent for the whole round-trip (and forever if sync lagged),
  ///   unlike a sent message, which this controller already appends locally.
  ///   The temporary id keeps it apart from server ids; [mergeIncomingEvents]
  ///   swaps it for the echo by sender, target and key.
  /// END_SEND_REACTION_LOCAL_ECHO
  ///
  /// Returns true when the send was accepted. On failure it returns false and
  /// hands the error to [onError] (the view shows it, as it does for
  /// [deleteMessage]'s false) after the local chip is taken back.
  Future<bool> sendReaction(
    String eventId,
    String reaction, {
    void Function(Object error)? onError,
  }) async {
    final myId = _backend.userId;
    final optimistic = myId == null
        ? null
        : BCEvent(
            '$_localReactionIdPrefix'
            '${DateTime.now().microsecondsSinceEpoch}',
            senderId: myId,
            eventType: 'm.reaction',
            originServerTs: DateTime.now().millisecondsSinceEpoch,
            status: BCEventStatus.sending,
            content: <String, dynamic>{
              'm.relates_to': <String, dynamic>{
                'rel_type': 'm.annotation',
                'event_id': eventId,
                'key': reaction,
              },
            },
          );
    if (optimistic != null) {
      events.insert(0, optimistic);
      notifyListeners();
    }
    try {
      await _backend.sendReaction(roomId, eventId, reaction);
      // The server took it: nothing is being sent any more, though the chip
      // keeps its local id until the sync brings the server's copy.
      if (optimistic != null && !_disposed) {
        optimistic.status = BCEventStatus.sent;
        notifyListeners();
      }
      return true;
    } catch (e) {
      debugPrint('Reaction failed: $e');
      // REQ-CHAT-084: a send that failed has nothing to take back.
      _cancelledReactions.removeWhere(
        (c) => c.target == eventId && c.key == reaction,
      );
      if (optimistic != null) {
        events.removeWhere((ev) => ev.id == optimistic.id);
        notifyListeners();
      }
      onError?.call(e);
      return false;
    }
  }

  /// REQ-EMOJI-005: tap-to-react is a real toggle, not a fire-and-forget
  /// send. If the current user already has a reaction with this exact key
  /// on this event, redact *that* reaction event (an unreact) instead of
  /// sending a second, duplicate one. Returns true if a new reaction was
  /// added, false if an existing one was removed or the add failed (the
  /// failure then goes to [onError]).
  Future<bool> toggleReaction(
    String eventId,
    String reaction, {
    void Function(Object error)? onError,
  }) async {
    final myId = _backend.userId;
    final mine = myId == null
        ? null
        : findOwnReaction(
            groupedReactions()[eventId] ?? const <BCEvent>[],
            myId,
            reaction,
          );
    if (mine != null) {
      if (_isPendingLocalReaction(mine)) {
        // REQ-CHAT-084: its send may already be on the server.
        final target = _annotationTarget(mine);
        final key = _annotationKey(mine);
        if (target != null && key != null) {
          _cancelledReactions.add((target: target, key: key, onError: onError));
        }
        events.removeWhere((e) => e.id == mine.id);
        notifyListeners();
        return false;
      }
      await deleteMessage(mine, reason: kUnreactReason, onError: onError);
      return false;
    }
    // REQ-EMOJI-001: every genuine add feeds the usage-derived "frequent
    // reactions" ranking (AppState.frequentReactions) — unlike the old
    // static _commonReactions/_quickReactions lists, this one actually
    // changes with how the user reacts. Recorded optimistically on the
    // local action, same as addRecentEmoji already does on emoji pick.
    unawaited(AppState().recordReactionUsed(reaction));
    return sendReaction(eventId, reaction, onError: onError);
  }

  Future<void> votePoll(BCEvent pollEvent, String answerId) async {
    try {
      await _backend.sendPollResponse(roomId, pollEvent.id, [answerId]);
    } catch (e) {
      debugPrint('Poll vote failed: $e');
      // REQ-CHAT-085: the view shows the failure; a vote must not vanish.
      rethrow;
    }
  }

  /// REQ-CHAT-055: create a new poll with [question] and [answers] (2+
  /// non-empty options). There is no dedicated "start a poll" FFI function
  /// — `m.poll.start` is a plain message-like event, so this reuses the
  /// same generic raw-event send path REQ-CALL already added
  /// (`BareChatBackend.sendCallEvent`, `room.send_raw` on the Rust side;
  /// misleadingly named for calls, but it sends any event type). The
  /// content shape ({question:{body}, answers:[{id,body}]}) deliberately
  /// matches what `BCPollView`/`votePoll` above already read/write — not
  /// full MSC3381 (no `org.matrix.msc1767.text` wrapper), since interop
  /// with this app's own existing poll display/voting code matters more
  /// here than spec purity for a client that doesn't otherwise implement
  /// MSC3381 fully.
  Future<String?> createPoll(String question, List<String> answers) async {
    final content = buildPollStartContent(question, answers);
    // REQ-CHAT-087: the poll is on screen at once, before the send job
    // answers. The sync copy is a poll start with no body, which the echo
    // absorption (by body) does not cover; a copy that arrives before the
    // send returns is kept and this bubble goes away (see replaceOutgoing),
    // one that arrives after finds the real id already there.
    final outgoing = BCEvent(
      'temp-${_outgoingSeq++}-${DateTime.now().microsecondsSinceEpoch}',
      senderId: _backend.userId,
      eventType: 'm.poll.start',
      content: content,
      originServerTs: DateTime.now().millisecondsSinceEpoch,
      status: BCEventStatus.sending,
    );
    events.insert(0, outgoing);
    notifyListeners();
    final sendDone = _inFlightSends[outgoing.id] = Completer<String?>();
    try {
      final eventId = await _backend.sendCallEvent(
        roomId,
        'm.poll.start',
        jsonEncode(content),
      );
      if (eventId != null) {
        final replaced = replaceOutgoing(
          events,
          outgoing,
          () => BCEvent(
            eventId,
            senderId: _backend.userId,
            eventType: 'm.poll.start',
            content: content,
            originServerTs: DateTime.now().millisecondsSinceEpoch,
          ),
        );
        if (replaced) notifyListeners();
      } else {
        events = events.where((x) => x.id != outgoing.id).toList();
        notifyListeners();
      }
      _inFlightSends.remove(outgoing.id);
      sendDone.complete(eventId);
      return eventId;
    } catch (e) {
      events = events.where((x) => x.id != outgoing.id).toList();
      _inFlightSends.remove(outgoing.id);
      if (!sendDone.isCompleted) sendDone.complete(null);
      notifyListeners();
      rethrow;
    }
  }

  Future<void> reportMessage(BCEvent event, String reason) async {
    await _backend.reportContent(
      roomId,
      event.id,
      reason: reason.isNotEmpty ? reason : null,
    );
  }

  Future<String?> forwardMessage(BCEvent event, String targetRoomId) async {
    return _backend.sendMessage(
      targetRoomId,
      jsonEncode(forwardedContentFor(event)),
    );
  }

  void toggleSelection(String id) {
    if (selected.contains(id)) {
      selected.remove(id);
    } else {
      selected.add(id);
    }
    notifyListeners();
  }

  void exitSelection() {
    selectionMode = false;
    selected.clear();
    notifyListeners();
  }

  void setSearch(String q) {
    searchQuery = q;
    _scheduleHistorySearch(q);
    notifyListeners();
  }

  /// Toggle search mode (clears query when closing).
  void toggleSearch() {
    searchMode = !searchMode;
    if (!searchMode) {
      searchQuery = '';
      _cancelHistorySearch();
    }
    notifyListeners();
  }

  void clearSearch() {
    searchQuery = '';
    searchMode = false;
    _cancelHistorySearch();
    notifyListeners();
  }

  void _cancelHistorySearch() {
    _historySearchDebounce?.cancel();
    _historySearchDebounce = null;
    historyMatches = [];
    historySearchLoading = false;
  }

  /// REQ-FIND-016: debounced (400ms, matching this app's other live-filter
  /// search boxes, e.g. chat_list.dart's own room search) call into the
  /// server-side `/search` endpoint. The FFI call itself
  /// (barechat_search_messages) searches every joined room — it has no
  /// per-room parameter, deliberately (see that function's own doc comment)
  /// — so [_runHistorySearch] filters its results down to this room itself.
  void _scheduleHistorySearch(String query) {
    _historySearchDebounce?.cancel();
    historyMatches = [];
    if (query.trim().isEmpty || isEncrypted) {
      historySearchLoading = false;
      return;
    }
    historySearchLoading = true;
    _historySearchDebounce = Timer(
      const Duration(milliseconds: 400),
      () => _runHistorySearch(query),
    );
  }

  Future<void> _runHistorySearch(String query) async {
    final loadedIds = events.map((e) => e.id).toSet();
    try {
      final results = await _backend.searchMessages(query);
      if (_disposed) return;
      // A debounced call can resolve after the query moved on again, or
      // after search was closed entirely — never apply a stale result set.
      if (query != searchQuery || !searchMode) return;
      historyMatches = results
          .where((r) => r.roomId == roomId && !loadedIds.contains(r.eventId))
          .toList();
    } catch (e) {
      // Some homeservers don't implement server-side search at all —
      // confirmed live against this project's own real test homeserver,
      // which returns M_UNRECOGNIZED for /search — and that's a homeserver
      // capability gap, not a reason to break or scare-message the
      // existing, already-working local search over loaded messages.
      debugPrint('REQ-FIND-016: server-side history search unavailable: $e');
      if (_disposed) return;
      if (query != searchQuery || !searchMode) return;
      historyMatches = [];
    }
    historySearchLoading = false;
    notifyListeners();
  }

  void setTyping(bool typing) {
    _backend.setTyping(roomId, typing);
  }

  /// REQ-ROOM-014: join (if needed) the successor room from a tombstone and
  /// return its id so the view can navigate there. REQ-CHAT-085: a failed
  /// join is rethrown, so the view shows it and does not navigate to a room
  /// that was never joined.
  Future<String?> followRoomUpgrade() async {
    final target = tombstoneReplacementRoomId;
    if (target == null) return null;
    await _backend.joinRoom(target);
    if (_disposed) return null;
    return target;
  }

  /// Backstop for the many send/delete/react paths that notify after an
  /// await: a room closed meanwhile must not throw "used after being
  /// disposed" from them.
  @override
  void notifyListeners() {
    if (_disposed) return;
    super.notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _syncSub?.cancel();
    _selfDestructTicker?.cancel();
    _receiptGate?.cancel();
    _receiptGate = null;
    if (_receiptPending) {
      // Leaving the room must not lose the newest event's read state.
      _receiptPending = false;
      if (AppState().boolOf(SettingKeys.sendReadReceipts)) {
        final target = events
            .where((e) => !e.id.startsWith('~'))
            .map((e) => e.id)
            .firstOrNull;
        if (target != null && target != _lastReceiptEventId) {
          _postReceipt(target);
        }
      }
    }
    _historySearchDebounce?.cancel();
    super.dispose();
  }
}

/// REQ-CHAT-049: client-side sanity cap for a single message attachment
/// (image/video/file), checked in [ChatController.sendMedia] before any
/// upload is attempted. There is no existing FFI call to ask the
/// homeserver for its own configured `m.upload.size` (see barechat_get_...
/// in native/barechat_core/src/lib.rs — no such function exists), so this
/// is deliberately a generous, purely-client-side ceiling rather than an
/// attempt to mirror the server's real (and per-deployment-variable) limit:
/// 200 MiB comfortably covers ordinary photos/videos/documents while still
/// catching a genuinely oversized or accidental pick (e.g. a multi-GB video
/// export) with an instant, specific error instead of a doomed multi-minute
/// upload that eventually fails with an opaque network/timeout error.
const int maxAttachmentBytes = 200 * 1024 * 1024;

/// Pure guard behind the [maxAttachmentBytes] check in
/// [ChatController.sendMedia] — pulled out as a plain function of the byte
/// *count* (not the buffer itself) so the boundary condition is unit
/// testable without allocating a real multi-hundred-MB buffer just to probe
/// it. Throws [AttachmentTooLargeException] when [sizeBytes] exceeds
/// [limitBytes]; a no-op otherwise, including exactly at the limit.
///
/// [serverLimitBytes] is the homeserver's `m.upload.size` (from
/// the media config endpoint) when a caller knows it; the
/// effective limit is the smaller of it and [limitBytes]. Null or a
/// non-positive value (server reports no limit) leaves [limitBytes] alone.
void checkAttachmentSize(
  int sizeBytes, {
  int limitBytes = maxAttachmentBytes,
  int? serverLimitBytes,
}) {
  final effective = (serverLimitBytes != null &&
          serverLimitBytes > 0 &&
          serverLimitBytes < limitBytes)
      ? serverLimitBytes
      : limitBytes;
  if (sizeBytes > effective) {
    throw AttachmentTooLargeException(sizeBytes, effective);
  }
}

/// REQ-CHAT-049 (#2533/#2835/#3114): thrown by [ChatController.sendMedia]
/// when an attachment exceeds [maxAttachmentBytes]. Its [toString] is
/// exactly the specific, human-readable message shown to the sender (via
/// the existing `showError(e, label: 'Upload failed')` call sites in
/// chat_view.dart, which format errors as `'$label: $e'`).
class AttachmentTooLargeException implements Exception {
  final int sizeBytes;
  final int limitBytes;
  const AttachmentTooLargeException(this.sizeBytes, this.limitBytes);

  @override
  String toString() {
    final sizeMb = (sizeBytes / (1024 * 1024)).toStringAsFixed(1);
    final limitMb = (limitBytes / (1024 * 1024)).toStringAsFixed(0);
    return 'File is $sizeMb MB, which is over the $limitMb MB attachment limit';
  }
}

// START_REACTION_ANNOTATION_HELPERS
// purpose: Identify this user's not-yet-echoed reaction and compare two
//   annotation events by sender, target event and key.
// intent: The local reaction carries a temporary id, so the sync echo can
//   only be matched on what the annotation itself says.
// END_REACTION_ANNOTATION_HELPERS
const String _localReactionIdPrefix = '~local-reaction-';

String? _annotationTarget(BCEvent e) {
  final relatesTo = e.content?['m.relates_to'];
  if (relatesTo is! Map) return null;
  return relatesTo['event_id']?.toString();
}

String? _annotationKey(BCEvent e) {
  final relatesTo = e.content?['m.relates_to'];
  if (relatesTo is! Map) return null;
  return relatesTo['key']?.toString();
}

/// START_QUEUED_ECHO_MATCH
/// purpose: Is [echo] the local echo of the send that [real] confirms.
/// intent: The core reports the transaction id of own events, and a queue echo
///   is `queued-<txn>`, so that is an exact match: two identical texts sent
///   in a row stay apart. Only an echo that has no txn in its id yet (the
///   optimistic bubble, renamed on the next reconcile), or a real event that
///   carries no transaction id, is matched by own sender and body.
/// END_QUEUED_ECHO_MATCH
bool _isQueuedEchoOf(BCEvent echo, BCEvent real) {
  // A text send whose call has not returned yet is an optimistic `temp-`
  // bubble in `sending`; the confirmed event can reach sync before the call
  // returns, and then that bubble is the echo of it too.
  final isEcho =
      echo.status == BCEventStatus.queued ||
      (echo.status == BCEventStatus.sending && echo.id.startsWith('temp-'));
  if (!isEcho ||
      echo.senderId != real.senderId ||
      echo.body != real.body ||
      echo.messageType != (real.messageType ?? 'm.text')) {
    return false;
  }
  final txn = real.transactionId;
  if (txn == null || !echo.id.startsWith('queued-')) return true;
  return echo.id == 'queued-$txn';
}

bool _isPendingLocalReaction(BCEvent e) =>
    e.eventType == 'm.reaction' && e.id.startsWith(_localReactionIdPrefix);

bool _sameAnnotation(BCEvent a, BCEvent b) =>
    a.senderId == b.senderId &&
    _annotationTarget(a) == _annotationTarget(b) &&
    _annotationKey(a) == _annotationKey(b);

/// REQ-CHAT-001/009/019/035: merges [incoming] (a sync poll's
/// [BCRoom.newEvents] for this room — chronological, OLDEST first, per that
/// field's own doc comment) into [current] (this file's newest-first
/// convention, see [ChatController.lastEventId]), skipping any event whose
/// id is already present in [current] — e.g. a message this client itself
/// just sent optimistically (see [ChatController.addOutgoing]) that later
/// round-trips back through sync with the same, already-known id.
///
/// Pure and allocation-only (never mutates either input) so it's testable
/// without a live backend, mirroring [groupThreadReplies]
/// below. Returns [current] unchanged (same instance) when nothing new was
/// found, so a cheap `events.length` comparison at the call site can tell
/// whether anything actually changed.
List<BCEvent> mergeIncomingEvents(
  List<BCEvent> current,
  List<BCEvent> incoming, {
  Set<String>? reactionIds,
  String? myUserId,
  List<BCEvent>? absorbedEchoes,
}) {
  if (incoming.isEmpty) return current;
  final knownIds = current.map((e) => e.id).toSet();
  final fresh = <BCEvent>[];
  final redactions = <BCEvent>[];
  // START_MERGE_REPLACE_UTD
  // purpose: Let a decrypted event replace the undecrypted copy of itself.
  // intent: A room key can arrive after the event, so the same id is seen
  //   first as m.room.encrypted and later as its real type; dropping the
  //   later copy by id left the undecrypted one in place and a reaction never
  //   showed.
  var out = current;
  for (final ev in incoming) {
    if (ev.isRedaction) {
      redactions.add(ev);
      continue;
    }
    if (knownIds.contains(ev.id)) {
      if (ev.eventType != 'm.room.encrypted') {
        final i = out.indexWhere(
          (e) => e.id == ev.id && e.eventType == 'm.room.encrypted',
        );
        if (i >= 0) {
          if (identical(out, current)) out = [...current];
          out[i] = ev;
        }
      }
      continue;
    }
    // START_MERGE_REPLACE_LOCAL_REACTION
    // purpose: Let the server copy of this user's own reaction replace the
    //   local one sent before the echo, instead of adding a duplicate chip.
    // intent: The local copy has a temporary id, so id alone can never match
    //   it; sender + target event + key identify the same annotation.
    // END_MERGE_REPLACE_LOCAL_REACTION
    if (ev.isReaction) {
      final i = out.indexWhere(
        (e) => _isPendingLocalReaction(e) && _sameAnnotation(e, ev),
      );
      if (i >= 0) {
        if (identical(out, current)) out = [...current];
        out[i] = ev;
        knownIds.add(ev.id);
        continue;
      }
    }
    // START_MERGE_ABSORB_ECHO
    // purpose: Let the confirmed copy of this user's own queued text replace
    //   the local echo of the same send, instead of showing both.
    // intent: The echo has a local id, so id alone never matches it; own
    //   sender + same body + still-queued status identify the same send. One
    //   confirmed event absorbs one echo.
    // END_MERGE_ABSORB_ECHO
    if (myUserId != null &&
        ev.senderId == myUserId &&
        ev.body != null &&
        (ev.eventType == null || ev.eventType == 'm.room.message')) {
      final i = out.indexWhere((e) => _isQueuedEchoOf(e, ev));
      if (i >= 0) {
        if (identical(out, current)) out = [...current];
        absorbedEchoes?.add(out[i]);
        out.removeAt(i);
      }
    }
    knownIds.add(ev.id);
    fresh.add(ev);
  }
  // END_MERGE_REPLACE_UTD
  if (fresh.isEmpty && redactions.isEmpty) return out;
  // `fresh` is oldest-first. Each event goes in front of everything older
  // than it, NOT blindly at the head: a sync that was capped can deliver a
  // tail that is OLDER than what the first `/messages` page already put in
  // [current] (the room was joined while the sender was still typing), and
  // prepending it would make those old messages the "newest" end of the list
  // while the genuinely newest ones became unreachable history. Events with
  // no usable timestamp (optimistic sends) keep the head position.
  out = [...out];
  for (final ev in fresh) {
    final ts = ev.originServerTs;
    var at = 0;
    if (ts > 0) {
      final i = out.indexWhere((e) {
        final t = e.originServerTs;
        return t > 0 && t <= ts;
      });
      if (i >= 0) {
        at = i;
      } else if (out.any((e) => (e.originServerTs) > 0)) {
        at = out.length;
      }
    }
    out.insert(at, ev);
  }
  return applyEdits(
    applyRedactions(out, redactions, reactionIds, myUserId: myUserId),
    myUserId: myUserId,
  );
}

/// START_APPLY_REDACTIONS
/// purpose: Apply live `m.room.redaction` events to their targets in [events].
/// intent: A live sync delivers only the redaction, never the target again, so
///   without this a revoked reaction keeps its badge and a revoked message
///   keeps its text. A reaction target is removed and its id is added to
///   [reactionIds]; any other target becomes the same shape history gives it:
///   redacted, empty body and content.
/// input: events newest-first; redactions as received; optional id set.
/// output: the same list instance when no target is present.
List<BCEvent> applyRedactions(
  List<BCEvent> events,
  List<BCEvent> redactions,
  Set<String>? reactionIds, {
  bool? eraseLocal,
  String? myUserId,
}) {
  if (redactions.isEmpty) return events;
  var out = events;
  for (final r in redactions) {
    final id = r.redactsId;
    if (id == null) continue;
    // Every event carrying the target id, not just the first: a twin with the
    // same id must not keep the text of a deleted message.
    for (var i = out.length - 1; i >= 0; i--) {
      if (out[i].id != id) continue;
      final t = out[i];
      if (identical(out, events)) out = [...events];
      if (t.isReaction || (reactionIds?.contains(id) ?? false)) {
        reactionIds?.add(id);
        out.removeAt(i);
      } else if (!t.redacted &&
          !(eraseLocal ?? AppState().boolOf(SettingKeys.allowErase)) &&
          // Own deletion always erases; allowErase only governs others'.
          // Judged by the REDACTION sender (a moderator redacting my message
          // is someone else's redaction and is kept).
          !(myUserId != null && r.senderId == myUserId)) {
        // local-history: keep the text; only mark it as deleted by the sender.
        if (!t.isRemoteDeleted) {
          out[i] = BCEvent(
            t.id,
            senderId: t.senderId,
            senderName: t.senderName,
            body: t.body,
            formattedBody: t.formattedBody,
            messageType: t.messageType,
            eventType: t.eventType,
            originServerTs: t.originServerTs,
            redacted: false,
            status: t.status,
            content: {...?t.content, 'x_remote_deleted': true},
          );
        }
      } else if (!t.redacted) {
        out[i] = BCEvent(
          t.id,
          senderId: t.senderId,
          senderName: t.senderName,
          body: '',
          formattedBody: '',
          messageType: t.messageType,
          eventType: t.eventType,
          originServerTs: t.originServerTs,
          redacted: true,
          status: t.status,
          content: <String, dynamic>{},
        );
      }
    }
  }
  return out;
}

/// END_APPLY_REDACTIONS

/// START_APPLY_EDITS
/// purpose: Fold every `m.replace` event in [events] into the message it
///   edits: that target keeps its id, sender, position and event type, takes
///   the replacement's `m.new_content` as its body/msgtype and keeps the
///   replacement as `content.m.new_content` (which is what makes
///   [BCEvent.isEdited] true), and the replacement event itself is dropped
///   from the returned list. With several replacements of one target the
///   newest wins; a replacement from a sender other than the target's is
///   ignored (and dropped); a replacement without `formatted_body` clears
///   the target's formatted body.
/// intent: One `m.replace` event is not a second message — Matrix clients
///   render it as the edited state of its target. The client used to keep
///   both, so every edit showed up twice: the original's local echo (marked
///   edited in place) plus the sync-delivered replacement right next to it.
///   The rule lives here rather than in the view so every list entry point —
///   sync merge, first page, older page, capped-sync backfill — collapses
///   edits the same way. Order-independent: the replacement may precede its
///   target in a newest-first `/messages` page. A replacement whose target is
///   absent is dropped: it carries no message of its own, and the original
///   pages in later carrying no edit marker.
/// input: events — the timeline in this file's newest-first convention.
/// output: the same list with edits applied; the same list instance when it
///   holds no replacement events at all.
/// sideEffects: none (pure).
List<BCEvent> applyEdits(
  List<BCEvent> events, {
  bool? eraseLocal,
  String? myUserId,
}) {
  final eraseOthers = eraseLocal ?? AppState().boolOf(SettingKeys.allowErase);
  // Own edits never keep history; allowErase only governs others' edits.
  bool keepHistoryFor(BCEvent e) =>
      !eraseOthers && !(myUserId != null && e.senderId == myUserId);
  Map<String, dynamic>? newContentOf(BCEvent e) {
    final relatesTo = e.content?['m.relates_to'];
    if (relatesTo is! Map || relatesTo['rel_type'] != 'm.replace') return null;
    final newContent = e.content?['m.new_content'];
    if (newContent is Map<String, dynamic>) return newContent;
    if (newContent is Map) return Map<String, dynamic>.from(newContent);
    // A replacement without `m.new_content` still carries the new body/type
    // on itself (older clients); fall back to that.
    return {
      if (e.body != null) 'body': e.body,
      if (e.messageType != null) 'msgtype': e.messageType,
    };
  }

  final senderOf = {for (final e in events) e.id: e.senderId};
  final replacements = <String, Map<String, dynamic>>{};
  final replacementTs = <String, int>{};
  final versions = <String, List<Map<String, dynamic>>>{};
  var hasReplace = false;
  for (final e in events) {
    final newContent = newContentOf(e);
    if (newContent == null) continue;
    hasReplace = true;
    final relatesTo = e.content?['m.relates_to'];
    final targetId = relatesTo is Map
        ? relatesTo['event_id']?.toString()
        : null;
    if (targetId == null) continue;
    // Only the target's own sender may edit it; others are ignored.
    if (senderOf[targetId] != e.senderId) continue;
    // The list is newest-first, so the first replacement seen wins unless a
    // later one carries a strictly larger timestamp.
    final ts = e.originServerTs ?? 0;
    versions.putIfAbsent(targetId, () => []).add({
      'id': e.id,
      'body': newContent['body']?.toString() ?? e.body ?? '',
      'ts': ts,
    });
    final seen = replacementTs[targetId];
    if (seen != null && ts <= seen) continue;
    replacements[targetId] = newContent;
    replacementTs[targetId] = ts;
  }
  if (!hasReplace) return events;

  final out = <BCEvent>[];
  for (final e in events) {
    if (newContentOf(e) != null) continue;
    final newContent = replacements[e.id];
    if (newContent == null) {
      out.add(e);
      continue;
    }
    // local-history: keep every version (original first) unless erase is on.
    List<Map<String, dynamic>>? history;
    if (keepHistoryFor(e)) {
      history = e.editHistory;
      if (history.isEmpty) {
        history = [
          {'id': e.id, 'body': e.body ?? '', 'ts': e.originServerTs},
        ];
      }
      final known = {for (final h in history) h['id']};
      final unseen = [
        for (final v in versions[e.id] ?? const <Map<String, dynamic>>[])
          if (!known.contains(v['id'])) v,
      ];
      // Oldest edit first: the core's order (barechat_order_events); the
      // entry id is the position, so two edits with one id both stay.
      final fresh = unseen.isEmpty
          ? unseen
          : [
              for (final i
                  in RustSdkBackend.orderEvents([
                    for (var i = 0; i < unseen.length; i++)
                      {'id': '$i', 'ts': unseen[i]['ts']},
                  ])['']!)
                unseen[int.parse(i)],
            ];
      history = [...history, ...fresh];
    }
    out.add(
      BCEvent(
        e.id,
        senderId: e.senderId,
        senderName: e.senderName,
        body: newContent['body']?.toString() ?? e.body,
        formattedBody: newContent['formatted_body']?.toString(),
        messageType: newContent['msgtype']?.toString() ?? e.messageType,
        eventType: e.eventType,
        originServerTs: e.originServerTs,
        redacted: e.redacted,
        status: e.status,
        content: {
          ...?e.content,
          'm.new_content': newContent,
          'x_edit_history': ?history,
        }..removeWhere((k, _) => history == null && k == 'x_edit_history'),
      ),
    );
  }
  return out;
}

/// END_APPLY_EDITS

/// REQ-CHAT-009/019/039: appends [olderPage] — a backward `/messages` page
/// fetched by [ChatController.loadMessages] (`Direction::Backward` in
/// `barechat_get_messages`, native/barechat_core/src/lib.rs) whenever
/// [ChatController.loadMore] pages further into history — after [current]
/// (this file's newest-first convention; see [mergeIncomingEvents]'s doc
/// comment and [ChatController.lastEventId]).
///
/// [olderPage] is itself newest-first *within that one page* (Ruma's
/// backward pagination returns the chunk starting right after `from` and
/// walking further back), but every event in it is strictly OLDER than
/// every event already in [current] — so it belongs at the END of the
/// combined list, not the front.
///
/// This fixes a real, previously-shipped bug: `loadMessages` used to do
/// `events = [...result.events, ...events]`, which put a newly-fetched
/// OLDER page at index 0 — the position every other piece of this file
/// (`lastEventId`, `markRead`, `addOutgoing`'s optimistic insert) treats as
/// "the newest message". The very first "scroll up to load more" action
/// would silently corrupt chronological order instead of extending history
/// past the current oldest loaded message — it also broke event-id lookups
/// used to jump to/highlight a specific message (`_scrollToEvent`'s
/// `indexWhere`), since a target event's index would keep changing out from
/// under a pending scroll. Pulled out as a pure function, mirroring
/// [mergeIncomingEvents], specifically so this ordering is covered by a
/// real regression test without needing a live backend (the bug is
/// otherwise invisible to `check_gen`/widget tests, since it only manifests
/// once `loadMore()` actually pages a second time). A near-identical bug in
/// the *live sync* path was already fixed by routing through
/// [mergeIncomingEvents] instead (see that function's regression test) —
/// this fixes the same class of bug in the manual/backward pagination path,
/// which [mergeIncomingEvents] does not cover.
List<BCEvent> appendOlderPage(List<BCEvent> current, List<BCEvent> olderPage) {
  if (olderPage.isEmpty) return current;
  // By id: a backfill and the user's own scroll-back can fetch overlapping
  // pages, and the same message must not appear twice.
  final known = current.map((e) => e.id).toSet();
  final fresh = olderPage.where((e) => known.add(e.id)).toList();
  if (fresh.isEmpty) return current;
  return [...current, ...fresh];
}

/// Puts an own event whose server id the send call has just returned at the
/// head of [events], unless an event with that id is already there; reports
/// whether it inserted.
///
/// The confirmed copy can reach the timeline through sync before the send call
/// returns: the event is on the server, and in the next sync response, while
/// the core is still finishing the send. A second copy would give two rows one
/// id, and the list keys its rows by id and holds a GlobalKey in each: the
/// framework then moves one element between the two rows on every build, and
/// the accessibility tree of the window is rebuilt with it each time.
/// [replaceOutgoing] covers the sends that show a bubble first; this covers
/// the ones that add the event only once its id is known (a sticker, a
/// location).
bool insertConfirmedOutgoing(List<BCEvent> events, BCEvent confirmed) {
  if (events.any((e) => e.id == confirmed.id)) return false;
  events.insert(0, confirmed);
  return true;
}

/// REQ-CHAT-025 (issue #1691, "Fluffychat Hangs" — rapid-fire sends):
/// replaces whichever position in [events] currently holds [outgoing] (an
/// event previously returned by [ChatController.addOutgoing]) with
/// `update()`'s result, and reports whether it actually found it.
///
/// [BCEvent]'s `==` is id+senderId-based, and every [addOutgoing] call
/// mints a genuinely unique temp id (`_outgoingSeq`), so [List.indexOf]
/// here finds THIS specific optimistic bubble regardless of how many other
/// messages have since been sent and inserted ahead of it — unlike the old
/// code, which always mutated `events.first`. That broke as soon as a
/// second [ChatController.sendText] call could be in flight at once: two
/// rapid-fire sends both insert their own "sending" bubble at index 0, and
/// whichever call's network round-trip resolved first would find the
/// OTHER (more recently inserted) call's bubble at `events.first` and
/// overwrite it with its own result — silently corrupting that other
/// message's status/event id.
///
/// Returns `false` (a safe no-op, matching the old code's
/// `events.isNotEmpty` guard) when [outgoing] is no longer present at
/// all — e.g. the room's [ChatController.events] was wholesale replaced by
/// [ChatController.loadMessages] while this send was still in flight.
bool replaceOutgoing(
  List<BCEvent> events,
  BCEvent outgoing,
  BCEvent Function() update,
) {
  final idx = events.indexOf(outgoing);
  if (idx == -1) return false;
  // BCEvent equality is id + sender, so a deleted-message stub that
  // deleteMessage put in this bubble's place matches too. The send outcome
  // must not turn it back into the plain message: the delete owns the bubble
  // from here (it renames the stub or removes it once the send resolves).
  if (events[idx].redacted && !outgoing.redacted) return true;
  final next = update();
  // The confirmed event can already be in the list (it reached sync before
  // the send returned): renaming this bubble to its id would show the
  // message twice, so the bubble goes away and the existing copy stays.
  if (next.id != outgoing.id && events.any((e) => e.id == next.id)) {
    events.removeAt(idx);
    return true;
  }
  events[idx] = next;
  return true;
}

/// START_ECHO_SUCCESS_MISS_REINSERT
/// purpose: Confirm an own send even when its local bubble was lost mid-flight.
/// intent: A first-page load replaces the whole list while a send is in flight,
///   so the temp bubble is gone when the send resolves; dropping the confirmed
///   copy then leaves the sender with no local echo (the real event is not in
///   that fetched page either). Reinsert the confirmed event when the bubble is
///   missing, but never duplicate it (sync may have delivered it already) and
///   never override a delete stub (replaceOutgoing keeps the stub).
/// END_ECHO_SUCCESS_MISS_REINSERT
bool confirmOutgoing(
  List<BCEvent> events,
  BCEvent outgoing,
  BCEvent Function() update,
) {
  final next = update();
  final idx = events.indexOf(outgoing);
  if (idx != -1) {
    // A deleted-message stub owns this bubble; keep it (same guard as
    // replaceOutgoing). The confirmed event must not resurrect the message.
    if (events[idx].redacted && !outgoing.redacted) return true;
    if (next.id != outgoing.id && events.any((e) => e.id == next.id)) {
      events.removeAt(idx);
      return true;
    }
    events[idx] = next;
    return true;
  }
  // Bubble lost (wholesale load replaced the list mid-send): reinsert the
  // confirmed event unless it already arrived by sync.
  if (events.any((e) => e.id == next.id)) return false;
  events.insert(0, next);
  return true;
}

/// REQ-CHAT-057: `m.room.member`/`m.room.third_party_invite` state events
/// (joins, leaves, invites, kicks, bans, and profile — displayname/avatar —
/// updates, which the Matrix spec represents as another membership event
/// with the same `membership` value) are timeline events like any other
/// and, with no filtering at all, render as raw "Unsupported message type"
/// bubbles — see `_isUnsupported` in message_bubble.dart. Pulled out as a
/// pure predicate so [ChatController.filteredEvents]'s 'hideAccountEvents'
/// filtering is testable without a live backend.
bool isAccountEvent(BCEvent e) =>
    e.eventType == 'm.room.member' ||
    e.eventType == 'm.room.third_party_invite';

/// REQ-EMOJI-005: the current user's own `m.reaction` event with exactly
/// [key] among [reactions] (an event's reaction list), if any — the target
/// [ChatController.toggleReaction] redacts for an "unreact" tap, so a
/// second tap on the same emoji removes it instead of sending a duplicate.
/// Pure logic, pulled out so the toggle decision is testable without a
/// live backend.
BCEvent? findOwnReaction(List<BCEvent> reactions, String myId, String key) {
  for (final r in reactions) {
    if (r.senderId == myId &&
        r.content?['m.relates_to']?['key']?.toString() == key) {
      return r;
    }
  }
  return null;
}

/// REQ-CHAT-055: builds the `m.poll.start` content for [ChatController.
/// createPoll], pulled out as a pure function so the shape is testable
/// without a live backend. Deliberately matches the simplified shape
/// `BCPollView`/`ChatController.votePoll` already read/write
/// (`{question:{body}, answers:[{id,body}]}`) rather than full MSC3381 —
/// see [ChatController.createPoll]'s own doc comment for why. Each answer
/// gets a unique id derived from its position and the current time, so two
/// answers with identical text still get distinct, votable ids.
Map<String, dynamic> buildPollStartContent(
  String question,
  List<String> answers,
) {
  final now = DateTime.now().microsecondsSinceEpoch;
  return {
    'question': {'body': question},
    'answers': [
      for (var i = 0; i < answers.length; i++)
        {'id': 'ans-${i + 1}-$now', 'body': answers[i]},
    ],
  };
}

/// REQ-CHAT-058: groups [events] by their real Matrix thread root
/// (`m.relates_to.rel_type == "m.thread"`), oldest-first within each
/// thread. Pure logic behind [ChatController.groupedThreadReplies], pulled
/// out so it's testable without a live backend.
Map<String, List<BCEvent>> groupThreadReplies(List<BCEvent> events) {
  final byId = <String, BCEvent>{};
  final entries = <Map<String, Object?>>[];
  for (final ev in events) {
    final rootId = ev.threadRelationRootId;
    if (rootId == null) continue;
    byId.putIfAbsent(ev.id, () => ev);
    entries.add({'id': ev.id, 'ts': ev.originServerTs, 'group': rootId});
  }
  if (entries.isEmpty) return {};
  // The order inside a thread is the core's (barechat_order_events).
  return {
    for (final g in RustSdkBackend.orderEvents(entries).entries)
      g.key: [for (final id in g.value) byId[id]!],
  };
}

/// Parsed result of a `m.room.tombstone` read (REQ-ROOM-014). Pure parsing
/// logic pulled out of [ChatController._loadTombstone] so it's testable
/// without a live backend: `getStateEvent` (see barechat_get_state_event)
/// returns `null` when the room itself can't be resolved, or the merged
/// content JSON otherwise — `{}` when no such event exists.
class TombstoneInfo {
  final String? replacementRoomId;
  final String? message;
  const TombstoneInfo({this.replacementRoomId, this.message});
  bool get hasTombstone => replacementRoomId != null;
}

/// REQ-EMOJI-006/REQ-EMOJI-019: parses the merged MSC2545 `images` object
/// (as returned by `getRoomImagePack`/`barechat_get_room_image_pack`) into a
/// plain shortcode → `mxc://` URL map, ready for [customEmojiSpans]
/// (ui/utils.dart). Pulled out of [ChatController.loadCustomEmoji] so it's
/// testable without a live backend — same convention as
/// [parseTombstone] above.
///
/// Filters out any image whose `usage` array is present, non-empty, and
/// does NOT include `"emoticon"`: per MSC2545's `PackUsage`
/// (ruma-events-0.34.0's image_pack.rs), an image tagged usage
/// `["sticker"]` only is meant for full `m.sticker` messages, not inline
/// substitution in message *text* — this requirement's own gap is about
/// exactly that distinction. An image with no `usage` array at all (by far
/// the common case for hand-authored packs) is spec-eligible for both, so
/// it's kept. A malformed/incomplete entry (no `url`, wrong types) is
/// skipped rather than thrown — one bad entry degrades to "that one emoji
/// doesn't render inline", not a crash of the whole pack, matching every
/// other `parse*` helper in this file.
Map<String, String> parseCustomEmojiPack(String? raw) {
  if (raw == null || raw.isEmpty || raw == '{}') return const {};
  try {
    final data = jsonDecode(raw);
    if (data is! Map) return const {};
    final result = <String, String>{};
    data.forEach((shortcode, value) {
      if (value is! Map) return;
      final url = value['url']?.toString();
      if (url == null || url.isEmpty) return;
      final usage = value['usage'];
      if (usage is List && usage.isNotEmpty && !usage.contains('emoticon')) {
        return;
      }
      result[shortcode.toString()] = url;
    });
    return result;
  } catch (_) {
    return const {};
  }
}

/// REQ-EMOJI-006: combines a room's MSC2545 image pack ([roomPackRaw], from
/// `getRoomImagePack`) with the caller's own account-wide one ([userPackRaw],
/// from `getUserImagePack`) into the single map [ChatController.customEmoji]
/// exposes to [BCMessageBubble]. Both raw strings are parsed through the
/// exact same [parseCustomEmojiPack] (same usage-filtering, same
/// malformed-JSON-degrades-to-empty behavior) before merging — there's
/// nothing room- or user-specific about that parsing step, only about which
/// FFI call produced the raw JSON.
///
/// On a shortcode collision, the ROOM pack's entry wins. There's no
/// MSC2545-defined tie-break for this (same "no correct answer" situation
/// [barechat_get_room_image_pack]'s own doc comment already calls out for
/// merging multiple room-scoped packs together) — this pass picks room-wins
/// because a room pack is the more specific scope: it's that community's own
/// deliberate choice of what a shortcode means *in this room*, which should
/// take precedence over a broader, account-wide default the same way a
/// narrower/more-specific rule generally overrides a broader one elsewhere
/// (e.g. CSS specificity, per-directory config overriding a global default).
/// The reverse (user-wins) would mean a room could never override a
/// shortcode the user happens to already have defined for themselves, which
/// seems like the less useful behavior for a room-specific pack to have.
/// Pulled out of [ChatController.loadCustomEmoji] so the merge itself is
/// testable without a live backend — same convention as every other parse*
/// helper in this file.
Map<String, String> mergeCustomEmojiPacks({
  required String? roomPackRaw,
  required String? userPackRaw,
}) {
  final userEmoji = parseCustomEmojiPack(userPackRaw);
  final roomEmoji = parseCustomEmojiPack(roomPackRaw);
  return {...userEmoji, ...roomEmoji};
}

// ── bulk redact / "clean an entire room's messages" (REQ-MOD-003) ────────
//
// [BulkRedactRunner] loops the exact same per-event `redact` FFI call the
// single-message [ChatController.deleteMessage] flow above already uses
// (`BareChatBackend.redact` -> `barechat_redact` in
// native/barechat_core/src/lib.rs) over every redactable event found by
// paginating a room's FULL history via the same mechanism
// [ChatController.loadMore]/[ChatController.loadMessages] use
// (`BareChatBackend.getMessages` -> `barechat_get_messages`) — there is no
// bulk-redaction endpoint in the Matrix spec, so this is the real,
// protocol-legal way to "clean an entire room's messages", requiring only
// the ordinary `redact` power level [ChatController.canRedactOthers] already
// checks for the single-message case.
//
// This is genuinely destructive and irreversible, so the runner itself
// (not just the UI calling it — see room_settings.dart) builds in the
// safety mechanisms the requirement calls out:
//  - a two-phase scan-then-redact run, so callers can show an honest "N of
//    M" count instead of a spinner or an ever-changing estimate;
//  - continues past individual failures (already-redacted, insufficient
//    power for someone else's message, a state event that doesn't behave
//    like a plain redaction, ...) instead of aborting on the first one, and
//    reports exactly which events failed and why;
//  - a real backoff+retry on a rate-limited (`M_LIMIT_EXCEEDED`/429)
//    response, plus a fixed pacing delay between every call, instead of
//    hammering the homeserver as fast as possible;
//  - cooperative cancellation, checked before both scanning the next page
//    and redacting the next event, so a caller-provided "Cancel" button can
//    stop it without leaving anything half-updated (an in-flight redact
//    call is always allowed to finish; nothing is ever aborted mid-request).
//
// [getMessages]/[redact]/[sleep] are injected as plain functions rather
// than requiring a [BareChatBackend] instance so the whole run loop —
// multi-page pagination, partial-failure bookkeeping, retry/backoff
// counting, cancellation — is unit-testable with fake, instant-resolving
// closures (see redact_permissions_test.dart), the same way this file's
// other REQ-MOD-003 logic is pure/testable without a live backend. The
// actual server round trips are separately proven live via
// tool/e2e_server_check.dart against a real, disposable test room.

/// Function shape of [BareChatBackend.getMessages] — see [BulkRedactRunner].
typedef BulkRedactGetMessages =
    Future<BCMessagesResult> Function(String roomId, {String? from, int limit});

/// Function shape of [BareChatBackend.redact] — see [BulkRedactRunner].
typedef BulkRedactRedactFn =
    Future<void> Function(String roomId, String eventId, {String? reason});

/// Default [BulkRedactRunner.sleep] — a real, unfaked delay. Pulled out as a
/// plain top-level function (rather than a tear-off of `Future.delayed`
/// directly) purely so the default value's type is unambiguous.
Future<void> _defaultBulkRedactSleep(Duration d) => Future.delayed(d);

/// REQ-MOD-003: true if [e] is a candidate for the room-wide bulk redact —
/// message-like content (`m.room.message`/`m.room.encrypted`/`m.sticker`/
/// `m.reaction`/polls/call-signaling/etc.), not room *configuration* state
/// (name/topic/avatar/power-levels/membership/ACL/tombstone/...) and not a
/// redaction marker itself (nothing to redact about a redaction). Matrix
/// technically allows redacting state events too, but doing so does not
/// remove the state (the spec keeps a handful of protected keys on a
/// redacted state event) — including them here would burn rate-limit
/// budget on calls that don't accomplish "clean the room" in any visible
/// way, and for the room's own creation/membership/power-level state could
/// leave the room in a broken shape. Pure so it's unit-testable independent
/// of a live room's actual history.
bool isBulkRedactCandidate(BCEvent e) {
  final type = e.eventType ?? '';
  if (type.isEmpty) return false;
  if (type == 'm.room.redaction' || type == 'm.room.redacted') return false;
  final looksLikeRoomConfigState =
      (type.startsWith('m.room.') || type.startsWith('m.space.')) &&
      (e.messageType == null || e.messageType!.isEmpty) &&
      type != 'm.room.message' &&
      type != 'm.room.encrypted';
  return !looksLikeRoomConfigState;
}

/// REQ-MOD-003: true if [error] is a failure the core classified as a rate limit
/// (`CoreErrorKind.limitExceeded`: M_LIMIT_EXCEEDED, or a 429 status) rather
/// than a permanent rejection (a forbidden or unclassified failure fails that
/// one event and moves on). The core decides; this only reads its kind. Pure.
bool isBulkRedactRateLimited(Object error) =>
    error is CoreError && error.kind == CoreErrorKind.limitExceeded;

/// REQ-MOD-003: exponential backoff before retrying the [attempt]th
/// (0-based) rate-limited redact call — 1s, 2s, 4s, 8s, 16s, capped at 30s.
/// Matrix's `retry_after_ms` (when a homeserver supplies one) isn't
/// currently threaded through the FFI error string — `barechat_redact`'s
/// Rust side reports the error via a plain `.to_string()` of matrix-sdk's
/// error, whose `Display` includes the errcode but not the numeric retry
/// hint buried inside `ErrorKind::LimitExceeded` — so this uses a fixed,
/// self-determined schedule instead of a server-tuned one. Still a real
/// backoff: each retry waits strictly longer than the last, bounded so a
/// long run doesn't stall forever on one stuck event. Pure.
Duration bulkRedactBackoffDelay(int attempt) {
  final shift = attempt.clamp(0, 10);
  final ms = 1000 * (1 << shift);
  return Duration(milliseconds: ms > 30000 ? 30000 : ms);
}

/// One event a [BulkRedactRunner] run could not remove, and why — the
/// requirement's "a way to see which ones and why", not just a bare count.
class BulkRedactFailure {
  final String eventId;
  final String reason;
  const BulkRedactFailure(this.eventId, this.reason);
}

/// Which stage of a run [BulkRedactProgress] describes — lets the UI show
/// something more honest than a spinner ("Scanning room history…" vs
/// "Redacting message 87 of ~350…").
enum BulkRedactPhase { scanning, redacting }

/// A snapshot of a [BulkRedactRunner] run in progress.
class BulkRedactProgress {
  final BulkRedactPhase phase;

  /// Raw events looked at so far (scanning phase only; includes non-
  /// candidates, so this can be larger than the eventual candidate total).
  final int scanned;

  /// Total candidates found — only meaningful once scanning has finished
  /// and the redacting phase has started.
  final int total;

  /// Candidates attempted so far (redacting phase only).
  final int processed;
  final int succeeded;
  final int failed;
  const BulkRedactProgress({
    required this.phase,
    this.scanned = 0,
    this.total = 0,
    this.processed = 0,
    this.succeeded = 0,
    this.failed = 0,
  });
}

/// Final outcome of a [BulkRedactRunner] run.
class BulkRedactResult {
  final int attempted;
  final int succeeded;
  final List<BulkRedactFailure> failures;
  final bool cancelled;
  const BulkRedactResult({
    required this.attempted,
    required this.succeeded,
    required this.failures,
    required this.cancelled,
  });

  int get failedCount => failures.length;

  /// A short, honest one-line summary matching the requirement's own
  /// example: "Redacted 340 of 352 messages; 12 could not be redacted."
  String get summary => summaryFor(null);

  /// [summary] in the interface language; English when [l10n] is null.
  String summaryFor(L10n? l10n) {
    if (attempted == 0) {
      return cancelled
          ? (l10n?.bulkRedactCancelledNone ?? 'Cancelled — no messages had been redacted yet.')
          : (l10n?.bulkRedactNone ?? 'No messages found to redact.');
    }
    final base =
        l10n?.bulkRedactBase(succeeded, attempted) ??
        'Redacted $succeeded of $attempted message${attempted == 1 ? '' : 's'}';
    final tail = failedCount > 0
        ? (l10n?.bulkRedactFailedTail(failedCount) ?? '; $failedCount could not be redacted')
        : '';
    final cancelledNote = cancelled
        ? (l10n?.bulkRedactCancelledNote ?? ' (cancelled before finishing)')
        : '';
    return '$base$tail$cancelledNote.';
  }
}

/// REQ-MOD-003: human-readable status line for a bulk-redact progress
/// dialog — distinct scanning vs redacting phase text, per the requirement's
/// "show real progress ... not just a spinner". Pure.
String bulkRedactStatusText(BulkRedactProgress? p, [L10n? l10n]) {
  if (p == null) return l10n?.bulkRedactStarting ?? 'Starting…';
  switch (p.phase) {
    case BulkRedactPhase.scanning:
      return l10n?.bulkRedactScanning(p.scanned) ??
          'Scanning room history… (${p.scanned} events checked)';
    case BulkRedactPhase.redacting:
      if (l10n != null) {
        return p.failed > 0
            ? l10n.bulkRedactRedactingWithFailed(p.processed, p.total, p.succeeded, p.failed)
            : l10n.bulkRedactRedacting(p.processed, p.total, p.succeeded);
      }
      final failedNote = p.failed > 0 ? ', ${p.failed} failed' : '';
      return 'Redacting message ${p.processed} of ${p.total}… '
          '(${p.succeeded} done$failedNote)';
  }
}

/// REQ-MOD-003: [p]'s fraction complete for a `LinearProgressIndicator`'s
/// `value` — `null` (indeterminate) while still scanning, since the total
/// isn't known yet; a real fraction once redacting starts. Pure.
double? bulkRedactProgressFraction(BulkRedactProgress? p) {
  if (p == null || p.phase == BulkRedactPhase.scanning || p.total == 0)
    return null;
  return p.processed / p.total;
}

/// See the file-level doc comment above for the full design rationale.
class BulkRedactRunner {
  final String roomId;
  final BulkRedactGetMessages getMessages;
  final BulkRedactRedactFn redact;

  /// Injectable so tests can skip real waiting; defaults to a real delay.
  final Future<void> Function(Duration) sleep;

  BulkRedactRunner({
    required this.roomId,
    required this.getMessages,
    required this.redact,
    this.sleep = _defaultBulkRedactSleep,
  });

  /// Safety cap on how many candidate events a single run will collect,
  /// independent of how much history the room actually has — a very old,
  /// very active room could otherwise make the scanning phase itself
  /// unbounded. A room that hits this cap still gets an honest partial
  /// result (whatever was collected before the cap gets redacted) rather
  /// than an unbounded scan that never reaches phase 2 at all.
  static const int maxCandidates = 20000;

  /// Safety cap on how many raw events (candidates or not) the scan phase
  /// will look at in total — separate from [maxCandidates] because a room
  /// with a long history of mostly state-event noise (joins/leaves/topic
  /// changes) and few actual messages could otherwise scan indefinitely
  /// while never approaching the candidate cap.
  static const int maxScanned = 100000;

  /// Rate-limited retries per event before giving up on it and moving on —
  /// an event whose retries are exhausted is reported as a real failure
  /// with an honest reason, never silently skipped.
  static const int maxRateLimitRetries = 6;

  /// Fixed pacing delay between successful redact calls. The requirement's
  /// "implement a real backoff ... between calls" applies even on the happy
  /// path, not just after an actual 429 — looping potentially thousands of
  /// calls back-to-back is itself what risks triggering one in the first
  /// place.
  static const Duration pacingDelay = Duration(milliseconds: 200);

  Future<BulkRedactResult> run({
    required String reason,
    required bool Function() isCancelled,
    void Function(BulkRedactProgress)? onProgress,
  }) async {
    // ── Phase 1: scan the FULL room history for redactable events ──
    final candidates = <String>[];
    String? from;
    var scanned = 0;
    while (true) {
      if (isCancelled()) {
        return const BulkRedactResult(
          attempted: 0,
          succeeded: 0,
          failures: [],
          cancelled: true,
        );
      }
      final page = await getMessages(roomId, from: from, limit: 100);
      scanned += page.events.length;
      candidates.addAll(
        page.events.where(isBulkRedactCandidate).map((e) => e.id),
      );
      onProgress?.call(
        BulkRedactProgress(phase: BulkRedactPhase.scanning, scanned: scanned),
      );
      final reachedCap =
          candidates.length >= maxCandidates || scanned >= maxScanned;
      if (page.end.isEmpty || page.events.isEmpty || reachedCap) break;
      from = page.end;
    }

    // ── Phase 2: redact every candidate, continuing past failures ──
    var succeeded = 0;
    final failures = <BulkRedactFailure>[];
    for (var i = 0; i < candidates.length; i++) {
      if (isCancelled()) {
        return BulkRedactResult(
          attempted: i,
          succeeded: succeeded,
          failures: failures,
          cancelled: true,
        );
      }
      final eventId = candidates[i];
      var attempt = 0;
      while (true) {
        try {
          await redact(roomId, eventId, reason: reason);
          succeeded++;
          break;
        } catch (e) {
          if (isBulkRedactRateLimited(e) && attempt < maxRateLimitRetries) {
            await sleep(bulkRedactBackoffDelay(attempt));
            attempt++;
            continue;
          }
          failures.add(BulkRedactFailure(eventId, friendlyError(e)));
          break;
        }
      }
      onProgress?.call(
        BulkRedactProgress(
          phase: BulkRedactPhase.redacting,
          total: candidates.length,
          processed: i + 1,
          succeeded: succeeded,
          failed: failures.length,
        ),
      );
      if (i < candidates.length - 1) {
        await sleep(pacingDelay);
      }
    }

    return BulkRedactResult(
      attempted: candidates.length,
      succeeded: succeeded,
      failures: failures,
      cancelled: false,
    );
  }
}

TombstoneInfo parseTombstone(String? raw) {
  if (raw == null || raw == '{}') return const TombstoneInfo();
  try {
    final data = jsonDecode(raw) as Map<String, dynamic>;
    return TombstoneInfo(
      replacementRoomId: data['replacement_room']?.toString(),
      message: data['body']?.toString(),
    );
  } catch (_) {
    return const TombstoneInfo();
  }
}

/// REQ-ROOM-014: turn a raw [ChatController.loadMessages] failure into a
/// clear, human-readable explanation instead of a silent `debugPrint`. The
/// requirement specifically calls out "if room version is unknown, error
/// message should clearly explain the situation" — matrix-rust-sdk reports
/// an unsupported/unknown room version by throwing (there is no separate
/// success-with-a-flag return), and its error text mentions "room version"
/// (e.g. "unsupported room version" / "unknown room version"), which this
/// pattern-matches case-insensitively to give a specific, actionable
/// message rather than a generic one. Pure — testable without a backend.
String describeLoadError(Object e) {
  final text = e.toString();
  final lower = text.toLowerCase();
  if (lower.contains('room version')) {
    return 'This room uses a version of the Matrix protocol that BareChat '
        "doesn't support, so its messages can't be loaded.";
  }
  return "Couldn't load messages: $text";
}

/// True for room state events considered "unimportant" by the
/// REQ-THEME-011 / FC #615 "Hide unimportant state events" setting: member
/// joins/leaves/invites, name/topic/avatar changes, power levels, and other
/// `m.room.*` state with no message body. Redaction markers
/// (`m.room.redaction`/`m.room.redacted`) are message-lifecycle events, not
/// room-state noise, so they stay visible regardless of this setting.
bool isUnimportantStateEvent(BCEvent e) {
  final type = e.eventType ?? '';
  if (!type.startsWith('m.room.')) return false;
  if (type == 'm.room.redaction' || type == 'm.room.redacted') return false;
  return e.body == null || e.body!.isEmpty;
}

/// REQ-FIND-006 (#2524): event IDs among [events] that have since been
/// superseded by a later `m.replace` edit — i.e. every edit event's own
/// `m.relates_to.event_id` target. Pulled out as pure logic so
/// [filterSearchResults]'s "no pre-edit events in search" behaviour is
/// testable without a live backend.
Set<String> supersededByEdit(List<BCEvent> events) {
  final ids = <String>{};
  for (final e in events) {
    final relatesTo = e.content?['m.relates_to'];
    if (relatesTo is Map && relatesTo['rel_type'] == 'm.replace') {
      final targetId = relatesTo['event_id']?.toString();
      if (targetId != null) ids.add(targetId);
    }
  }
  return ids;
}

/// Filter events for in-chat search. Body matches are restricted to actual
/// message events; state events and reactions never appear (#1999). The
/// *original* body of a message that has since been edited never appears
/// either (#2524) — only the edit event (which carries the current body)
/// can match, so a search can't surface stale, pre-edit text.
List<BCEvent> filterSearchResults(List<BCEvent> events, String query) {
  final q = query.toLowerCase();
  final superseded = supersededByEdit(events);
  bool isMessage(BCEvent e) =>
      e.messageType != null &&
      e.messageType!.isNotEmpty &&
      e.eventType != 'm.reaction';
  return events.where((e) {
    final isState = (e.eventType ?? '').startsWith('m.room.') && e.body == null;
    if (e.eventType == 'm.reaction' || isState) return false;
    if (superseded.contains(e.id)) return false;
    final bodyMatch = e.body?.toLowerCase().contains(q) ?? false;
    final senderMatch = e.senderId?.toLowerCase().contains(q) ?? false;
    return (bodyMatch || senderMatch) && isMessage(e);
  }).toList();
}

// REQ-FIND-005 (#57): SearchTabAction/searchTabAction (what pressing Tab in
// a search field with live results should do) now lives in ui/utils.dart,
// shared with the chat-list/forward-room-picker searches (imported above)
// instead of being duplicated per search surface.

/// Reason set on the redaction a revoked reaction sends, so a device with no
/// memory of the reaction can still tell it was one.
const String kUnreactReason = 'unreact';

/// local-history: tick state of an own message, from data the client already has.
/// [events] is newest-first. Read: [readUpToEventId] (the newest event another
/// member's read receipt points at) is this event or a newer one. Delivered:
/// another member has already sent a newer event, so their client has synced
/// past this one. Otherwise sent.
BCDeliveryState deliveryStateOf(
  BCEvent e,
  List<BCEvent> events, {
  required String? ownId,
  String? readUpToEventId,
}) {
  final i = events.indexWhere((x) => x.id == e.id);
  if (i < 0) return BCDeliveryState.sent;
  if (readUpToEventId != null) {
    final r = events.indexWhere((x) => x.id == readUpToEventId);
    if (r >= 0 && r <= i) return BCDeliveryState.read;
  }
  for (var k = 0; k < i; k++) {
    final s = events[k].senderId;
    if (s != null && s != ownId && !events[k].isReaction) {
      return BCDeliveryState.delivered;
    }
  }
  return BCDeliveryState.sent;
}

/// The controller's event list: a plain list that counts its own mutations, so
/// [ChatController.filteredEvents] can tell "unchanged" from "changed" without
/// looking at the elements. Every mutator bumps [rev]; reads are the wrapped
/// list's own.
class _RevList extends ListBase<BCEvent> {
  _RevList(this._inner);

  final List<BCEvent> _inner;

  /// Counts mutations of this list (and [touch]es).
  int rev = 0;

  /// Marks the list changed after an element was edited in place.
  void touch() => rev++;

  @override
  int get length => _inner.length;
  @override
  set length(int value) {
    rev++;
    _inner.length = value;
  }

  @override
  BCEvent operator [](int index) => _inner[index];
  @override
  void operator []=(int index, BCEvent value) {
    rev++;
    _inner[index] = value;
  }

  @override
  void add(BCEvent value) {
    rev++;
    _inner.add(value);
  }

  @override
  void addAll(Iterable<BCEvent> iterable) {
    rev++;
    _inner.addAll(iterable);
  }

  @override
  void insert(int index, BCEvent element) {
    rev++;
    _inner.insert(index, element);
  }

  @override
  void insertAll(int index, Iterable<BCEvent> iterable) {
    rev++;
    _inner.insertAll(index, iterable);
  }

  @override
  bool remove(Object? element) {
    rev++;
    return _inner.remove(element);
  }

  @override
  BCEvent removeAt(int index) {
    rev++;
    return _inner.removeAt(index);
  }

  @override
  BCEvent removeLast() {
    rev++;
    return _inner.removeLast();
  }

  @override
  void removeRange(int start, int end) {
    rev++;
    _inner.removeRange(start, end);
  }

  @override
  void removeWhere(bool Function(BCEvent) test) {
    rev++;
    _inner.removeWhere(test);
  }

  @override
  void retainWhere(bool Function(BCEvent) test) {
    rev++;
    _inner.retainWhere(test);
  }

  @override
  void clear() {
    rev++;
    _inner.clear();
  }

  @override
  void setRange(int start, int end, Iterable<BCEvent> iterable, [int skipCount = 0]) {
    rev++;
    _inner.setRange(start, end, iterable, skipCount);
  }

  @override
  void replaceRange(int start, int end, Iterable<BCEvent> newContents) {
    rev++;
    _inner.replaceRange(start, end, newContents);
  }

  @override
  void fillRange(int start, int end, [BCEvent? fill]) {
    rev++;
    _inner.fillRange(start, end, fill);
  }

  /// The timeline order comes from the core; this list is never reordered in
  /// Dart.
  @override
  void sort([int Function(BCEvent, BCEvent)? compare]) =>
      throw UnsupportedError('timeline order comes from the core');

  @override
  void shuffle([Random? random]) {
    rev++;
    _inner.shuffle(random);
  }
}
