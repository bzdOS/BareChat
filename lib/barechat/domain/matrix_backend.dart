// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_MATRIX_BACKEND
/// purpose: The contract every chat backend implements (rooms, messages, auth,
///   encryption, devices, media) plus the exceptions it throws.
// END_MATRIX_BACKEND
import 'package:barechat/barechat/domain/store_key.dart';
import 'package:barechat/barechat/domain/core_error_kind.dart';
import 'package:barechat/barechat/domain/models.dart';

/// purpose: A backend that can list a room's members from its local store
///   alone, with no request to the server. Kept apart from [MatrixBackend] so a
///   backend without this read still satisfies the contract; callers use
///   [roomMembersLocal], which falls back to the full read.
abstract interface class LocalMembersSource {
  /// purpose: The room's members as the local store has them now: answers in
  ///   milliseconds and may be incomplete until the full list has been read.
  Future<List<BCUser>> getMembersLocal(String roomId);
}

/// purpose: Read a room's members from the local store when [backend] can, else
///   with its full read.
/// input: backend: MatrixBackend — the backend to read from; roomId: String.
/// output: the members, as a future list of users.
Future<List<BCUser>> roomMembersLocal(MatrixBackend backend, String roomId) =>
    backend is LocalMembersSource
        ? (backend as LocalMembersSource).getMembersLocal(roomId)
        : backend.getMembers(roomId);

/// purpose: A backend that can page the public room directory: rooms the
///   homeserver lists publicly, searchable and paged by a batch token. Kept
///   apart from [MatrixBackend] (like [LocalMembersSource]) so the many test
///   doubles that lack it keep compiling; callers use [publicRooms].
///   REQ-ROOM-023 (join public rooms from the directory), REQ-FIND-012
///   (search the directory by name).
abstract interface class PublicRoomsSource {
  /// purpose: One directory page through the core.
  /// input: server: String? — list another server's directory (null: ours);
  ///   since: String? — the previous page's next batch token; searchTerm:
  ///   String? — filter by room name/alias; limit: int — page size.
  /// output: the endpoint's page map (`chunk`, `next_batch`, ...); on failure
  ///   a map with `error` and, when the server answered, `status`.
  Future<Map<String, dynamic>> publicRooms({
    String? server,
    String? since,
    String? searchTerm,
    int limit = 50,
  });
}

/// purpose: Page the public room directory when [backend] can, else fail with
///   an [UnsupportedError] (a backend without the directory has nothing to
///   show, not an empty directory).
Future<Map<String, dynamic>> publicRoomsOf(
  MatrixBackend backend, {
  String? server,
  String? since,
  String? searchTerm,
  int limit = 50,
}) {
  if (backend is PublicRoomsSource) {
    return (backend as PublicRoomsSource).publicRooms(
      server: server,
      since: since,
      searchTerm: searchTerm,
      limit: limit,
    );
  }
  return Future.error(
    UnsupportedError('this backend has no public room directory'),
  );
}

/// purpose: A backend that can register, update or delete an HTTP pusher on
///   the homeserver through the core (the Matrix pusher endpoint). Kept apart
///   from [MatrixBackend] (like [LocalMembersSource]) so the many test
///   doubles that lack it keep compiling; callers use [setPusherOf].
///   REQ-PUSH-015 (push notifications for new messages).
abstract interface class PusherSource {
  /// purpose: Send one pusher request through the core.
  /// input: request: `Map<String, dynamic>` as the core's request builder reads
  ///   it: for "post" (the default) pushkey (the raw UnifiedPush endpoint),
  ///   app_id, app_display_name, device_display_name and optionally lang,
  ///   append, profile_tag, gateway_url; for "delete" pushkey and app_id.
  /// output: `{"ok": true}`, or a map with `error` and, when the server
  ///   answered, `status`.
  Future<Map<String, dynamic>> setPusher(Map<String, dynamic> request);
}

/// purpose: Send [request] through [backend]'s pusher API when it has one,
///   else fail with an [UnsupportedError].
Future<Map<String, dynamic>> setPusherOf(
  MatrixBackend backend,
  Map<String, dynamic> request,
) {
  if (backend is PusherSource) {
    return (backend as PusherSource).setPusher(request);
  }
  return Future.error(UnsupportedError('this backend has no pusher API'));
}

/// purpose: The pusher request body for an HTTP pusher (REQ-PUSH-015): what
///   the user asked to register, not the Matrix shape of it. The core derives
///   the push-gateway URL from [endpoint] and owns every other field.
Map<String, dynamic> httpPusherRequest({
  required String endpoint,
  String appId = 'io.uniwebs.push',
  String appDisplayName = 'BareChat',
  String deviceDisplayName = 'BareChat',
}) =>
    {
      'pushkey': endpoint,
      'app_id': appId,
      'app_display_name': appDisplayName,
      'device_display_name': deviceDisplayName,
    };

/// purpose: A backend that can send an event of any type (a spec `m.sticker` is
///   its own event type, not an `m.room.message` with a msgtype) through the
///   same persisted send queue as [MatrixBackend.sendMessage]: it does not wait
///   for the server on the UI isolate, an offline send is queued (and replayed
///   with its type after a restart), and a send token lets [MatrixBackend.cancelSend]
///   abort it. Kept apart from [MatrixBackend] (like [LocalMembersSource]) so the
///   many test doubles that lack it keep compiling; callers use [sendRoomEvent],
///   which falls back to [MatrixBackend.sendCallEvent] for such a double.
abstract interface class TypedEventSender {
  /// purpose: Send one event of [eventType] with [contentJson] (a JSON object
  ///   string, sent as given: no msgtype or body is added) into [roomId];
  ///   encrypted when the room is. Returns the new event's id; throws
  ///   [MessageQueuedException] when the send is only durably queued, or
  ///   another error on failure.
  Future<String?> sendTypedEvent(
    String roomId,
    String eventType,
    String contentJson, {
    String? sendToken,
  });
}

/// purpose: Send a typed event through [backend]'s queued path when it has one,
///   else through [MatrixBackend.sendCallEvent].
/// input: backend: MatrixBackend; roomId, eventType: String; contentJson: a JSON
///   object string; sendToken: an optional token to cancel the send by.
/// output: the new event's id (or null), as a future.
Future<String?> sendRoomEvent(
  MatrixBackend backend,
  String roomId,
  String eventType,
  String contentJson, {
  String? sendToken,
}) => backend is TypedEventSender
    ? (backend as TypedEventSender).sendTypedEvent(
        roomId,
        eventType,
        contentJson,
        sendToken: sendToken,
      )
    : backend.sendCallEvent(roomId, eventType, contentJson);

/// purpose: A backend that can return a room's newest messages from its local
///   event cache alone, with no request to the server. Kept apart from
///   [MatrixBackend] (like [LocalMembersSource]) so the many backends and test
///   doubles that lack it keep compiling; callers use [roomMessagesCached].
abstract interface class CachedMessagesSource {
  /// purpose: The newest [limit] cached events of [roomId], newest first, with
  ///   `fromCache` true. Returns null when nothing is cached (never an empty
  ///   result): null does not mean the room has no messages. REQ-CHAT-075.
  /// input: roomId: String; limit: int - newest events wanted.
  /// output: the cached page, or null when nothing is cached.
  /// sideEffects: reads the local event cache; no network call.
  Future<BCMessagesResult?> getCachedMessages(String roomId, {int limit = 30});
}

/// purpose: Read a room's cached messages when [backend] can, else null.
/// input: backend: MatrixBackend; roomId: String; limit: int — newest events wanted.
/// output: the cached page, or null when nothing is cached or unsupported.
/// sideEffects: reads the local event cache through [backend]; no network call.
Future<BCMessagesResult?> roomMessagesCached(MatrixBackend backend, String roomId, {int limit = 30}) =>
    backend is CachedMessagesSource
        ? (backend as CachedMessagesSource).getCachedMessages(roomId, limit: limit)
        : Future<BCMessagesResult?>.value(null);

/// Thrown when the homeserver requires User-Interactive Auth (a password) to
/// complete an operation — [MatrixBackend.bootstrapCrossSigning] (REQ-AUTH-026,
/// retry via [MatrixBackend.bootstrapCrossSigningWithPassword]) and
/// [MatrixBackend.deleteDevice] (REQ-E2EE-009, retry via
/// [MatrixBackend.deleteDeviceWithPassword]) both throw this.
class UiaRequiredException implements Exception {
  const UiaRequiredException();
  @override
  String toString() => 'This requires your password to continue.';
}

/// A message report the server refused. The screen that offered the report
///   shows a localised explanation instead of the raw backend exception text.
class ReportFailed implements Exception {
  const ReportFailed();
  @override
  String toString() => 'Could not submit the report';
}

/// An action or a read that found its session released by an account switch or
/// a sign-out. Nothing was sent; the person can repeat it.
class SessionClosedError extends CoreError {
  const SessionClosedError() : super('session closed');
}

/// A failure the core reported as `{"error": ..., "kind"?: ...}`.
///
/// [kind] is the core's own classification and is null when the core did not
/// classify (or this error never came from the core); token revocation is read
/// from the typed [isAuthLost] signal rather than by matching [message].
/// [toString] is exactly what the plain `Exception(message)` this replaces
/// printed, so existing text-based presentation matchers are unchanged.
class CoreError implements Exception {
  final String message;
  final CoreErrorKind? kind;

  /// The core's dedicated auth-lost signal: the failure is a revoked access
  /// token (401 M_UNKNOWN_TOKEN), so the call lost its authentication. Set
  /// from the error payload's `auth_lost` flag on the poll path; the typed
  /// [kind] also implies it. Independent of [kind] being null for an
  /// unclassified or non-core error.
  final bool authLost;

  const CoreError(this.message, {this.kind, this.authLost = false});

  /// True when the core says this failure revoked the access token. The
  /// decision is the core's (`is_auth_lost` / `session_expired` in
  /// error_kinds.rs); callers read this typed signal instead of matching the
  /// errcode text.
  bool get isAuthLost => authLost || kind == CoreErrorKind.sessionExpired;

  /// From a decoded `{"error": ..., "kind"?: ..., "auth_lost"?: true}` poll
  /// answer. With [action] the message reads `$action failed: <error>`,
  /// without it just `<error>`.
  factory CoreError.fromPoll(Map<String, dynamic> data, {String? action}) =>
      CoreError(
        action == null ? '${data['error']}' : '$action failed: ${data['error']}',
        kind: CoreErrorKind.fromWire(data['kind']),
        authLost: data['auth_lost'] == true,
      );
  @override
  String toString() => 'Exception: $message';
}

/// Thrown by [MatrixBackend.sendMessage] (REQ-CHAT-064/065) when a message
/// could only be durably queued on matrix-sdk's own persisted send queue —
/// still trying, or waiting to be retried once connectivity returns — NOT
/// confirmed sent, but also NOT lost or abandoned. Callers must render this
/// distinctly from a genuine failure (see [BCEventStatus.queued]): the
/// whole point of this exception existing separately from a plain
/// [Exception] is that "not sent yet" and "given up" are different facts,
/// and conflating them is exactly what silently lost these messages before.
/// [localId] is the local transaction id matrix-sdk assigned the queued
/// request — matches the `transaction_id` a later
/// [MatrixBackend.getPendingSends] call returns for the same request, so a
/// caller can reconcile a re-rendered pending bubble with the one that
/// spawned it.
class MessageQueuedException implements Exception {
  final String localId;
  const MessageQueuedException(this.localId);
  @override
  String toString() =>
      'Message queued, not yet confirmed sent (local id: $localId)';
}

/// Thrown by [MatrixBackend.sendMessage]/[MatrixBackend.sendMedia] when the
/// send failed for good but the core still HOLDS it: [localId] is the
/// transaction id it is listed under in [MatrixBackend.getPendingSends]
/// (wedged, with the core's own `can_retry`). The failed message lives in the
/// core, not in the caller: Retry is [MatrixBackend.retryPendingSend] with
/// this id, Discard is [MatrixBackend.abortPendingSend]. [reason] is the
/// core's error text. A failure the core does NOT hold (nothing was queued,
/// nothing to resend) is a plain exception instead.
class MessageFailedException implements Exception {
  final String localId;
  final String reason;
  const MessageFailedException(this.localId, this.reason);
  @override
  String toString() => 'Message send failed (local id: $localId): $reason';
}

/// Thrown by [MatrixBackend.sendMedia] when the send was cancelled with
/// [MatrixBackend.cancelSend] while it was running: nothing was sent.
class MessageCancelledException implements Exception {
  const MessageCancelledException();
  @override
  String toString() => 'Message send cancelled before it was sent';
}

/// Thrown by [MatrixBackend.register]/[MatrixBackend.registerWithAuth] when
/// the homeserver needs a User-Interactive Auth (UIA) stage beyond
/// `m.login.dummy` to finish registration — REQ-AUTH-025 (phone/email 3pid),
/// REQ-AUTH-027 (registration token), REQ-AUTH-009 (CAPTCHA/other via
/// fallback acknowledgement). `session`/`flows`/`completed`/`params` mirror
/// the homeserver's own UIA response body (see native/barechat_core/src/
/// lib.rs's `REGISTER_UIA_REQUIRED` sentinel and `uiaa_payload_json`);
/// `serverError` is the homeserver's message for the most recent failed
/// attempt, if any (e.g. an invalid/already-used registration token).
class RegisterUiaRequiredException implements Exception {
  final String session;
  final List<List<String>> flows;
  final List<String> completed;
  final Map<String, dynamic>? params;
  final String? serverError;

  const RegisterUiaRequiredException({
    required this.session,
    required this.flows,
    required this.completed,
    this.params,
    this.serverError,
  });

  /// True if some flow can be completed next by supplying just [authType]
  /// (i.e. every other stage in that flow is already in [completed]) — the
  /// case the UI can resolve with a single extra prompt (a token, a
  /// verification code, ...).
  bool needs(String authType) => flows.any((flow) {
    final remaining = flow.where((s) => !completed.contains(s)).toList();
    return remaining.length == 1 && remaining.first == authType;
  });

  /// The single stage type needed next, if some flow is exactly one stage
  /// away from complete — regardless of whether the UI has native input for
  /// it. Null if every flow needs more than one more stage (rare — no
  /// server observed doing this) or [flows] is empty. A stage this app has
  /// no native field for (CAPTCHA, terms, anything unrecognized) still has
  /// a well-defined answer here so the UI can fall back to the generic
  /// "complete it in your browser" flow (spec's "Fallback" mechanism) —
  /// REQ-AUTH-009.
  String? get nextStage {
    for (final flow in flows) {
      final remaining = flow.where((s) => !completed.contains(s)).toList();
      if (remaining.length == 1) return remaining.first;
    }
    return null;
  }

  @override
  String toString() =>
      serverError ?? 'Additional verification is required to register.';
}

/// The homeserver's actual UIA requirement for REQ-AUTH-006's "delete
/// account" action, returned by [MatrixBackend.deactivateAccountUiaInfo] —
/// lets the UI decide whether to prompt for a password
/// ([MatrixBackend.deactivateAccount]) or drive a different stage instead
/// ([MatrixBackend.deactivateAccountWithAuth]), most importantly
/// `m.login.sso` for a genuinely SSO-only account that has no password to
/// prompt for at all. `flows`/`completed`/`session` mirror the homeserver's
/// own UIA response body exactly like [RegisterUiaRequiredException] does
/// (see native/barechat_core/src/lib.rs's `uiaa_payload_json`, shared by
/// both call sites) — [needs] is the same "is this the one remaining stage
/// in some flow" check as [RegisterUiaRequiredException.needs].
///
/// There is no dedicated "SSO" completion call to make instead of a
/// password one: ruma-client-api-0.24.0's `uiaa::AuthData` enum has no
/// `Sso` variant at all (confirmed by reading it directly) — `m.login.sso`
/// is completed the exact same way the spec's generic CAPTCHA/terms
/// "Fallback" mechanism works, which this app already implements for
/// registration (REQ-AUTH-009, `_completeGenericUiaFallback` in
/// lib/barechat/ui/login.dart): open the homeserver's own
/// SSO fallback web page (`auth/m.login.sso/fallback/web?session=...`) in a
/// browser, let the user complete SSO there, then acknowledge with a bare
/// `{"session":...}` via [MatrixBackend.deactivateAccountWithAuth].
///
/// [ok] is true in the rare case a homeserver requires no UIA at all for
/// this endpoint — the account is already deleted by the time
/// [MatrixBackend.deactivateAccountUiaInfo] returns (the single
/// `deactivate(None, None, true)` probe call either succeeds outright or
/// 401s naming a stage — there is no side-effect-free way to "just ask"
/// per the spec), so the caller must treat this exactly like
/// [MatrixBackend.deactivateAccount] succeeding, not "no auth needed, call
/// something else".
class DeactivateUiaInfo {
  final bool ok;
  final String session;
  final List<List<String>> flows;
  final List<String> completed;

  const DeactivateUiaInfo({
    this.ok = false,
    this.session = '',
    this.flows = const [],
    this.completed = const [],
  });

  /// True if some flow can be completed next by supplying just [authType]
  /// alone — e.g. `needs('m.login.password')` / `needs('m.login.sso')`.
  bool needs(String authType) => flows.any((flow) {
    final remaining = flow.where((s) => !completed.contains(s)).toList();
    return remaining.length == 1 && remaining.first == authType;
  });
}

/// What kind of local store already exists at a path, as reported by
/// `barechat_store_state`. Queried BEFORE [MatrixBackend.init] so the caller
/// can pass the right `storeKey`: handing a key to a store that was created
/// without one makes matrix-sdk mint a fresh store cipher and then hash keys
/// and encrypt values around rows written without either, orphaning them.
class BCStoreState {
  const BCStoreState({
    required this.exists,
    required this.encrypted,
    required this.needsMigration,
  });

  /// A store is already present at this path.
  final bool exists;

  /// It was created encrypted, so opening it requires its key.
  final bool encrypted;

  /// It predates at-rest encryption: present, but not encrypted. Cannot be
  /// upgraded in place — see [BCStoreState].
  final bool needsMigration;

  /// Nothing on disk yet, so a new store can be created encrypted.
  bool get isFresh => !exists;

  factory BCStoreState.fromJson(Map<String, dynamic> json) => BCStoreState(
    exists: json['exists'] as bool? ?? false,
    encrypted: json['encrypted'] as bool? ?? false,
    needsMigration: json['needs_migration'] as bool? ?? false,
  );

  @override
  String toString() =>
      'BCStoreState(exists: $exists, encrypted: $encrypted, needsMigration: $needsMigration)';
}

/// REQ-AUTH-013 (hard logout, no requirement of its own): implemented by a backend that can tell the server ended the
/// session for good (M_UNKNOWN_TOKEN, soft_logout=false, after the SDK's own
/// refresh failed or did not apply). Separate from [MatrixBackend] so existing
/// implementers need no change; [SyncUseCase] checks for it with an `is` test.
abstract interface class SessionEndedSource {
  bool get sessionEnded;
}

/// Implemented by a backend that can push a wake event to Dart when the core
/// has sync work ready, instead of Dart polling on a timer. Separate from
/// [MatrixBackend] so existing implementers need no change; [SyncUseCase]
/// checks for it with an `is` test.
abstract interface class SyncWakeSource {
  /// purpose: Register a callback invoked (on the Dart mutator isolate) when
  ///   Rust has a sync result/error ready; null unregisters.
  void setSyncWakeListener(void Function()? onWake);

  /// Whether this backend's core can signal wake events at all.
  bool get syncWakeSupported;
}

abstract class MatrixBackend {
  /// [storeKey]: base64 of 32 random bytes encrypting this store at rest (see
  /// StoreKeyService), or null for an unencrypted store. Check [storeState]
  /// first — the two must agree, or the store fails to open.
  Future<void> init({String? dbPath, required StoreKey storeKey});

  /// What is already on disk at [dbPath]. Safe to call before [init]; it takes
  /// no client handle because its whole purpose is answering a question that
  /// determines how [init] must be called.
  Future<BCStoreState> storeState(String dbPath);

  /// REQ-AUTH-XXX (relogin-after-logout): delete every file the
  /// matrix-sdk store at [dbPath] consists of (state, crypto, event-cache,
  /// media, at-rest-encryption marker) so a fresh login can re-create
  /// the directory with a new account's crypto identity. Best-effort;
  /// missing files are not an error. Must be called BEFORE
  /// [init]`(dbPath: dbPath)` for the same path, since init would
  /// otherwise open the existing (wrong-account) store.
  Future<void> wipeStore(String dbPath);
  Future<void> login(String homeserver, String user, String password);
  Future<void> register(
    String homeserver,
    String user,
    String password, {
    String? displayName,
  });
  Future<void> logout();
  bool get isLoggedIn;
  String? get userId;

  Future<BCSyncResult> sync({String? since});
  Future<void> syncStart({String? since});
  Future<BCSyncResult?> syncPoll();

  /// Send a text message. Returns the real server event id once the send is
  /// CONFIRMED. REQ-CHAT-064/065: a message that could only be durably
  /// queued (matrix-sdk's own persisted send queue — still trying, or
  /// waiting to retry after an offline/recoverable error) throws
  /// [MessageQueuedException] instead of returning null or a plain
  /// exception — callers must treat that as "not lost, not confirmed yet",
  /// never as "failed". See [getPendingSends] for how a caller re-discovers
  /// a still-queued message later (e.g. after reopening the room or
  /// restarting the app).
  ///
  /// REQ-MEDIA-075: with a [sendToken] the send is registered under it for as
  /// long as it runs, so [cancelSend] (roomId, token) aborts it before any event
  /// is created on the server; the send then ends with
  /// [MessageCancelledException]. The token must be unique among sends in flight.
  Future<String?> sendMessage(String roomId, String body, {String? sendToken});

  /// REQ-CHAT-064/065: list this room's still-pending (durably queued, not
  /// yet confirmed sent) messages, so a caller can re-render them after
  /// reopening the room or restarting the app instead of losing them from
  /// the local timeline the moment it's reloaded from server history alone.
  /// Each entry: `{"transaction_id","body","msgtype","wedged","created_at_ms"}`
  /// — `wedged: true` means it failed unrecoverably and will NOT be
  /// auto-retried.
  Future<List<Map<String, dynamic>>> getPendingSends(String roomId);

  /// REQ-CALL-001/002/003, REQ-E2EE-006: send a real Matrix VoIP
  /// call-signaling event (`m.call.invite`/`m.call.answer`/
  /// `m.call.candidates`/`m.call.hangup`/...) as its own message-like
  /// timeline event — via `Room::send_raw` on the Rust side, NOT
  /// [sendMessage] (which only ever builds `m.room.message` content).
  /// Encrypted end-to-end automatically when the room is encrypted, exactly
  /// like a normal chat message (see barechat_send_call_event's doc
  /// comment). [contentJson] must be a JSON object string. Returns the new
  /// event's id, or throws on failure.
  Future<String?> sendCallEvent(
    String roomId,
    String eventType,
    String contentJson,
  );
  Future<void> sendReaction(String roomId, String eventId, String reaction);
  Future<void> setTyping(String roomId, bool typing);
  Future<void> markRead(String roomId, String eventId);
  Future<List<BCRoom>> getRooms();
  Future<BCRoom?> getRoom(String roomId);
  Future<List<BCUser>> getMembers(String roomId);

  /// REQ-CHAT-045: ask the core (pure, no network) which of [members] the
  /// message [text] mentions and which `@token`s match nobody. Returns
  /// `{"user_ids": [String], "unmatched": [String]}`; throws on a core error.
  Future<Map<String, dynamic>> resolveMentions(String text, List<BCUser> members);

  /// REQ-FIND-011 (#1574): search the homeserver's user directory by
  /// display name/user id (the user directory search endpoint) —
  /// unlike [getMembers], not scoped to any one room and always a real
  /// network round-trip (job-polled), so a person can be found to start a
  /// new DM without already knowing their exact Matrix ID.
  Future<List<BCUser>> searchUserDirectory(String query, {int limit = 10});
  Future<void> setDisplayName(String name);
  Future<void> changePassword(String oldPassword, String newPassword);

  /// REQ-AUTH-006: permanently deactivate (delete) the account server-side —
  /// distinct from [logout], which only ends this device's session and
  /// leaves the account registered. Completes the `m.login.password` UIA
  /// stage using [password] as proof (see native/barechat_core/src/
  /// lib.rs:barechat_deactivate_account). This is the fast path for the
  /// common (password-account) case; call [deactivateAccountUiaInfo] first
  /// to learn whether the homeserver actually offers `m.login.password` at
  /// all before calling this — a genuinely SSO-only account has no password
  /// to supply here and must instead go through [deactivateAccountWithAuth]
  /// (see [DeactivateUiaInfo]'s doc comment).
  Future<void> deactivateAccount(String password);

  /// REQ-AUTH-006: probe which UIA stage(s) the homeserver actually
  /// requires to deactivate this account, before prompting the user for
  /// anything — see [DeactivateUiaInfo]. Always makes a real network call
  /// (there is no side-effect-free way to list a UIA endpoint's flows per
  /// the spec), so call this once per delete-account attempt, not on every
  /// keystroke or rebuild.
  Future<DeactivateUiaInfo> deactivateAccountUiaInfo();

  /// REQ-AUTH-006: complete deactivation with a specific UIA stage — the
  /// generic counterpart to [deactivateAccount] any stage can use.
  /// [authData] is the exact wire shape the stage expects: for `m.login.sso`
  /// (and anything else this app has no native form for) a bare
  /// `{"session": "..."}` fallback acknowledgement, after the user
  /// completes the stage in a browser on the homeserver's own fallback page
  /// (see [DeactivateUiaInfo]'s doc comment). [session] comes from
  /// [deactivateAccountUiaInfo]'s result.
  Future<void> deactivateAccountWithAuth(Map<String, dynamic> authData);

  /// REQ-AUTH-013: refresh the session's access token if one is available
  /// (the homeserver issued a refresh token at login) — a deliberate no-op,
  /// not an error, when there's nothing to refresh.
  Future<void> refreshAccessToken();
  Future<String> getOwnDisplayName();
  Future<String> getOwnAvatarUrl();
  Future<void> leaveRoom(String roomId);
  /// [via] are the server names the homeserver may ask to join a room it
  /// does not know yet (the `via` of an `m.space.child` event); without them a
  /// federated join fails with "no known servers".
  Future<void> joinRoom(String roomId, {List<String> via = const []});
  Future<void> knockRoom(String roomIdOrAlias, {String? reason});
  Future<void> inviteUser(String roomId, String userId);
  Future<void> kickUser(String roomId, String userId, {String? reason});
  Future<void> banUser(String roomId, String userId, {String? reason});
  Future<void> unbanUser(String roomId, String userId);
  Future<BCMessagesResult> getMessages(
    String roomId, {
    String? from,
    int limit = 30,
  });
  Future<void> redact(String roomId, String eventId, {String? reason});
  /// [encrypt] true/false forces the room's end-to-end encryption on/off at
  /// creation (m.room.encryption in the createRoom initial_state); null
  /// falls back to the "encrypt new rooms by default" setting.
  Future<String?> createRoom({
    String? name,
    String? topic,
    bool isDm,
    List<String>? inviteUserIds,
    bool? encrypt,
  });
  Future<String?> createSpace({
    String? name,
    String? topic,
    List<String>? inviteUserIds,
  });
  Future<void> addSpaceChild(
    String spaceId,
    String childRoomId, {
    bool suggested,
    String? order,
  });
  Future<void> removeSpaceChild(String spaceId, String childRoomId);
  Future<List<BCSpaceChild>> getSpaceChildren(String spaceId);

  /// The space's hierarchy from the server, children the user has not joined
  /// included (one page; [from] is the previous page's `nextBatch`).
  Future<BCHierarchyPage> getSpaceHierarchy(String spaceId, {String? from});

  /// The replies of a thread root from the server (one page).
  Future<BCThreadPage> getThreadRelations(String roomId, String threadRootId,
      {String? from});

  /// Tell the server the thread rooted at [threadRootId] is read up to
  /// [eventId] (a read receipt carrying `thread_id`). Throws on failure.
  Future<void> markThreadRead(
      String roomId, String threadRootId, String eventId);

  /// Read receipts of an event within one thread (`main` or a thread root id),
  /// from the local store.
  Future<List<BCThreadReceipt>> getThreadReceipts(
      String roomId, String threadId, String eventId);
  Future<String?> uploadMedia(
    List<int> data,
    String mimeType, {
    String? filename,
  });

  /// Room-aware upload for timeline attachments (image/video/file/sticker
  /// thumbnail): transparently AES-CTR-256-encrypts the bytes first when
  /// [roomId]'s room is end-to-end encrypted, per the Matrix spec's
  /// "Sending encrypted attachments" — matrix-sdk's room.send() only ever
  /// E2EE's the message envelope, never attachment bytes, so without this
  /// every photo/video/file sent into an "encrypted" room sat in plaintext on
  /// the homeserver's media repo. Returns `{"url": "mxc://..."}` for a plain
  /// upload (unencrypted room — byte-identical behavior to [uploadMedia]) or
  /// `{"file": {"url":..., "key":..., "iv":..., "hashes":..., "v":"v2"}}` for
  /// an encrypted one; merge the result directly into the message `content`
  /// map (or, for a thumbnail, remap into `info.thumbnail_url`/
  /// `info.thumbnail_file`) — both shapes are exactly what the spec expects
  /// there. Returns null on failure.
  Future<Map<String, dynamic>?> uploadMediaForRoom(
    String roomId,
    List<int> data,
    String mimeType, {
    String? filename,
  });

  /// REQ-CHAT-064/065's own recorded gap ("media/voice sends still go
  /// through their own upload+send path, unchanged by this fix"): sends
  /// [data] as a real timeline attachment via matrix-sdk's own persisted
  /// `RoomSendQueue::send_attachment` (see barechat_send_media's doc comment
  /// in native/barechat_core/src/lib.rs) instead of the old two-step
  /// [uploadMediaForRoom] + [sendMessage]. That queue durably caches the
  /// bytes to disk BEFORE any network upload, so a process kill mid-upload
  /// no longer loses the attachment outright — same durability contract
  /// [sendMessage] already has for text.
  ///
  /// msgtype is derived server-side from [mimeType]'s top-level type
  /// (image/audio/video/else-file); there is no separate msgtype parameter.
  /// [isVoice] selects the MSC3245 voice-message shape for an audio mime
  /// type. [width]/[height]/[durationMs] populate the event's `info` block.
  /// [thumbnailBytes]/[thumbnailMimeType]/[thumbnailWidth]/[thumbnailHeight]
  /// send a poster-frame thumbnail alongside the main attachment (video).
  /// [replyEventId] attaches a real reply relation (built by matrix-sdk's
  /// own `Room::make_reply_event`, not a hand-spliced `m.relates_to`).
  ///
  /// Same queued/failed contract as [sendMessage]: throws
  /// [MessageQueuedException] when the send is durably queued but not yet
  /// confirmed (still trying, or waiting to retry after a recoverable/
  /// offline error), and a plain [Exception] on genuine, non-recoverable
  /// failure. Unlike [sendMessage], a confirmed send returns a *map* —
  /// `{"event_id": String, "content": Map<String,dynamic>?}` — not just the
  /// event id: [content] is the real, final `url`/`file`/`info` the server
  /// accepted (captured from the send queue's own `ReplacedLocalEvent`
  /// update once the upload finished), which the caller needs to render the
  /// confirmed bubble immediately. `content` is only ever null if the queue
  /// somehow never announced a content replacement before confirming sent —
  /// should not happen for a real attachment, but callers must not assume
  /// it's always present.
  Future<Map<String, dynamic>?> sendMedia(
    String roomId,
    List<int> data,
    String mimeType,
    String filename, {
    String? caption,
    String? replyEventId,
    int? width,
    int? height,
    int? durationMs,
    bool isVoice = false,
    bool videoNote = false,
    List<int>? thumbnailBytes,
    String? thumbnailMimeType,
    int? thumbnailWidth,
    int? thumbnailHeight,
    String? sendToken,
  });

  /// Cancels an own attachment send that is still uploading or queued, so no
  /// event ever reaches the room (not now, not after a restart or reconnect).
  /// [localId] is the [sendToken] the running [sendMedia] was started with, or
  /// the transaction id of a send that ended as [MessageQueuedException].
  /// Returns true when the send was taken back: a [sendMedia] still running
  /// for that token then ends with [MessageCancelledException]. False means
  /// it was already sent (or the queue no longer holds it) and cannot be
  /// taken back; the caller then deletes the confirmed message instead. A core
  /// error throws.
  Future<bool> cancelSend(String roomId, String localId);

  /// Prepares an already-uploaded sticker ([mxcUrl], from a locally-imported
  /// or room-emote pack — always a *plain* upload, since packs are
  /// state-event content, not timeline content) for sending into [roomId]:
  /// re-downloads and re-encrypts it fresh when the room is encrypted (a
  /// sticker can't retroactively become an encrypted attachment in place),
  /// or passes the url through unchanged — no extra network round trip — when
  /// it isn't. Same `{"url":...}` / `{"file":...}` result contract as
  /// [uploadMediaForRoom].
  Future<Map<String, dynamic>?> prepareStickerMedia(
    String roomId,
    String mxcUrl,
  );

  /// Downloads and decrypts an encrypted attachment (the `file` object from
  /// `content.file` or `info.thumbnail_file`, as a JSON string) to a local
  /// cache file, returning its path for `Image.file`/
  /// `VideoPlayerController.file`/`DeviceFileSource` to render — the bytes
  /// are ciphertext on the wire, so `Image.network`/a network player can't be
  /// pointed at the mxc URL directly the way an unencrypted [msgtype] can.
  /// [jobId] should be stable and unique per attachment (e.g. the event id)
  /// so concurrently decrypting several messages' media doesn't collide on
  /// one job slot. Cached on disk keyed by the attachment's own mxc id, so a
  /// second call for the same attachment is a cache hit.
  Future<String?> decryptMedia(String jobId, String fileJson);

  /// Downloads plain Matrix media (REQ-MEDIA-039/041) through the core, which
  /// owns the authenticated media download request, the bearer token and its
  /// refresh. [request] is
  /// `{"mxc"|"url", "dest": "<file to write>"}`; the answer is
  /// `{"path", "content_type", "size"}` or `{"error": "..."}`.
  Future<Map<String, dynamic>> downloadMedia(Map<String, dynamic> request);

  /// Total bytes currently used by the on-disk decrypted-media cache
  /// (REQ-PLAT-026) — lets a Settings screen show a real, non-zero storage
  /// number instead of leaving BareChat's footprint opaque.
  Future<int> mediaCacheSize();

  /// The homeserver's upload size limit (`m.upload.size`) in bytes, or -1
  /// when unknown (server states no limit, or the lookup failed).
  Future<int> mediaUploadLimit();

  /// Deletes every file in the decrypted-media cache and returns the number
  /// of bytes freed (REQ-PLAT-026's "Clear cache" action). Safe at any time:
  /// [decryptMedia] re-downloads and re-decrypts on the next access to any
  /// attachment whose cache file this removes.
  Future<int> clearMediaCache();

  /// Prunes [decryptMedia]'s on-disk cache (REQ-MEDIA-031, issue #2592) so
  /// it doesn't grow unbounded — deletes cached files older than
  /// [maxAgeSecs] (0 = no age limit), then further deletes oldest-first if
  /// still over [maxTotalMb] megabytes (0 = no size limit). Returns the
  /// number of files removed, or a negative number if the cache directory
  /// itself couldn't be read. Safe to call on every app startup — cheap
  /// local file I/O, no network.
  Future<int> pruneMediaCache({int maxAgeSecs = 0, int maxTotalMb = 0});

  /// Permanent encrypted media archive (docs/adr-local-history.md D6),
  /// separate from the cache above: never touched by [pruneMediaCache], the
  /// core's cache cap or [clearMediaCache]. Keeps a copy of media the user sent.
  Future<void> archiveSentMedia(List<int> bytes);

  /// Total bytes in the permanent media archive.
  Future<int> mediaArchiveSize();

  /// The explicit owner delete action; returns bytes freed.
  Future<int> deleteMediaArchive();
  Future<void> setAvatar(String roomId, String mxcUrl);
  Future<void> setRoomName(String roomId, String name);
  Future<void> setRoomTopic(String roomId, String topic);
  Future<void> pinEvent(String roomId, String eventId);
  Future<void> unpinEvent(String roomId, String eventId);

  /// [msgtype] preserves the original event's type across the edit
  /// (REQ-CHAT-011) — e.g. re-editing an `m.emote`/`m.notice` message keeps
  /// its styling instead of silently downgrading to `m.text`. Defaults to
  /// `m.text` for ordinary messages. [mentionsJson] (REQ-CHAT-045), when
  /// non-null, is a bare `{"user_ids": [...], "room": bool}` object attached
  /// as the edited event's `m.mentions` — same shape `ChatController`
  /// already builds for a plain-compose send.
  ///
  /// [originalContentJson] (REQ-MEDIA-044): the ORIGINAL event's own
  /// `content` (its `url`/`file`/`info`, minus `body`/`msgtype`) as a JSON
  /// object string. REQUIRED whenever [msgtype] is `m.image`/`m.video`/
  /// `m.file`/`m.audio` — without it, the native side has nothing to build
  /// a media-preserving replacement from and refuses the edit rather than
  /// silently converting the message into a text-only replacement (the
  /// data-loss bug this param exists to close: "editing an image's caption"
  /// used to delete the image server-side). Null/omitted for a text/emote/
  /// notice edit, which has no attachment to preserve.
  Future<String?> sendEdit(
    String roomId,
    String editEventId,
    String newText, {
    String msgtype = 'm.text',
    String? mentionsJson,
    String? originalContentJson,
  });

  /// [mentionsJson] (REQ-CHAT-045): see [sendEdit].
  Future<String?> sendReply(
    String roomId,
    String replyToEventId,
    String text, {
    String? mentionsJson,
  });

  /// REQ-CHAT-052: send a well-formed custom state event — a power-user/
  /// developer affordance distinct from ordinary timeline messages.
  /// [contentJson] must be a JSON object string (`{}` is valid, e.g. to
  /// unset a relation). Returns the new event's id, or throws on failure
  /// (e.g. insufficient power level).
  Future<String?> sendStateEvent(
    String roomId,
    String eventType,
    String stateKey,
    String contentJson,
  );

  /// REQ-CHAT-046/REQ-MISC-006 (MSC3489 live location beacon): announces
  /// "I am live-sharing my location" by sending an `m.beacon_info` state
  /// event (state-keyed to the caller's own user id — one active beacon per
  /// user per room). [description] may be empty. [timeoutMs] is how long
  /// the share is meant to last from now, purely informational for other
  /// clients' own liveness computation — `LocationBeaconUseCase` (domain/
  /// location_beacon_usecase.dart) is what actually stops the local
  /// sampling loop and calls [stopLocationBeacon] when it elapses. Returns
  /// the new state event's id, used as [sendBeaconUpdate]'s relation
  /// target.
  Future<String?> startLocationBeacon(
    String roomId,
    String description,
    int timeoutMs,
  );

  /// REQ-CHAT-046/REQ-MISC-006: sends one `m.beacon` position update,
  /// relating back to [beaconInfoEventId] (from [startLocationBeacon]).
  /// [geoUri] is a `geo:lat,lon` URI, same shape as the pre-existing
  /// one-shot `m.location` share.
  Future<String?> sendBeaconUpdate(
    String roomId,
    String beaconInfoEventId,
    String geoUri,
  );

  /// REQ-CHAT-046/REQ-MISC-006: stops the caller's own active beacon in
  /// [roomId] by sending a fresh `m.beacon_info` state event with `live:
  /// false` — the only way MSC3489 has to mark a share as over.
  Future<String?> stopLocationBeacon(String roomId);

  /// REQ-CHAT-013: per-recipient public read receipts (`m.read`) for
  /// [eventId] — the data source for a "Message Info" sent/read breakdown.
  /// Each entry is `{"user_id": ..., "ts": epoch millis, 0 if unknown}`.
  Future<List<Map<String, dynamic>>> getReceipts(String roomId, String eventId);

  /// local-history: the newest own event any other joined member's read
  /// receipt is at or after, from the local receipt store and event cache
  /// (no network). `{"read_up_to_event_id": String?, "read_up_to_ts": int?}`,
  /// both null when none is known.
  Future<Map<String, dynamic>> getReadUpTo(String roomId);

  /// REQ-CHAT-060: [userId]'s last-known presence from the local
  /// sync-populated store (no network round trip). Null when nothing has
  /// ever been observed for that user. Shape: `{"presence": "online" |
  /// "unavailable" | "offline", "last_active_ago": epoch millis,
  /// "currently_active": bool}`.
  Future<Map<String, dynamic>?> getPresence(String userId);
  Future<void> setOwnAvatar(String mxcUrl);
  Future<List<BCDevice>> getDevices(String userId);
  Future<String> backupState();
  /// REQ-FEATURE "Message Persistence And Backup" (features.xml FC #2630).
  Future<void> enableBackup();
  Future<void> setPowerLevel(String roomId, String userId, int level);
  Future<void> forget(String roomId);
  Future<void> enableEncryption(String roomId);

  /// Cancels an own message still in the core's send queue, by transaction id
  /// (the id after `queued-`, or a [MessageQueuedException.localId]). Returns
  /// `aborted` (taken out of the queue, will not be sent), `already_sent` (the
  /// request had gone out) or `not_found` (the queue does not hold it: it was
  /// confirmed and dropped, or never queued). A core error throws.
  Future<String> abortPendingSend(String roomId, String txnId);

  /// Sends a wedged own message again, by transaction id (the
  /// `transaction_id` of a pending entry whose `can_retry` the core set).
  /// Returns `retried` (queued to go out again), `not_wedged`, `not_found` or
  /// `bytes_gone` (an attachment whose cached bytes are no longer there). A
  /// core error throws.
  Future<String> retryPendingSend(String roomId, String txnId);
  Future<void> setUnreadFlag(String roomId, int unread);
  Future<void> setIsDirect(String roomId, int is_direct);
  Future<void> discardRoomKey(String roomId);

  /// REQ-E2EE-007: a REAL purge of this room's local matrix-sdk EventCache
  /// (see native/barechat_core/src/lib.rs's barechat_clear_message_cache
  /// doc comment) — replaces room_settings.dart's previous no-op "Local
  /// cache is managed automatically" SnackBar with an actual backend call.
  Future<void> clearMessageCache(String roomId);
  Future<String?> getRoomNotificationMode(String roomId);
  Future<void> setRoomNotificationMode(String roomId, String mode);
  Future<void> unmuteRoom(String roomId, bool isEncrypted, bool isOneToOne);
  Future<void> setRoomFavourite(String roomId, bool isFavourite);
  Future<void> setRoomLowPriority(String roomId, bool isLowPriority);

  /// REQ-ROOM-030/REQ-FIND-009: mirrors [setRoomFavourite]/
  /// [setRoomLowPriority] but for this app's own custom
  /// `im.barechat.archived` room tag (Matrix has no standard "archived
  /// room" tag).
  Future<void> setRoomArchived(String roomId, bool isArchived);
  /// With [rooms] given, only they are searched; an empty set finds nothing.
  Future<List<BCSearchResult>> searchMessages(
    String query, {
    Set<String>? rooms,
  });
  Future<void> sendPollResponse(
    String roomId,
    String pollEventId,
    List<String> answerIds,
  );
  Future<String?> getAccessToken();

  /// Synchronous variant of [getAccessToken] — the underlying FFI call
  /// (`barechat_get_access_token`) is itself a plain synchronous read of
  /// already-in-memory session state, never a network round trip, so this
  /// doesn't need to be async. Needed for REQ-MEDIA-039/041: authenticated
  /// media (Matrix spec v1.11+, the default on any reasonably current
  /// Synapse — confirmed live against this project's own test homeserver,
  /// Synapse 1.157.2) requires a bearer token on every media GET,
  /// and Flutter's `Image.network`/
  /// `NetworkImage` need their `headers` map available synchronously at
  /// widget-build time, not as a `Future`.
  String? getAccessTokenSync();

  /// REQ-ROOM-025: export the currently logged-in session (homeserver +
  /// user id/device id/access+refresh tokens — everything
  /// native/barechat_core/src/lib.rs's session.json already persists, NOT
  /// room/message history or E2EE key material) as a JSON blob encrypted
  /// at rest with [passphrase] (PBKDF2-HMAC-SHA256 + ChaCha20Poly1305 —
  /// see barechat_export_session's Rust doc comment). The core writes the file
  /// at [path], new and readable by its owner only, and refuses a weak
  /// [passphrase] with [CoreErrorKind.weakPassphrase].
  Future<String> exportSession(String passphrase, String path);

  /// The reverse of [exportSession]: decrypts [exportJson] with
  /// [passphrase] and writes the recovered session into `dbPath` (a fresh,
  /// not-yet-initialized local storage path — see AccountManager's "add
  /// account" flow) so a subsequent `init(dbPath: dbPath)` restores it
  /// exactly like restarting the app after a normal login. Returns the
  /// restored account's homeserver URL (for the caller to pass to whatever
  /// finishes the login flow, e.g. starting sync / registering the account
  /// with AccountManager). Throws with a user-facing message on an
  /// incorrect passphrase or a corrupted/foreign file.
  /// [storeKey]: at-rest key of the store being imported INTO (see
  /// StoreKeyService), not the export file's own [passphrase].
  Future<String> importSession(
    String dbPath,
    String exportJson,
    String passphrase, {
    String? storeKey,
  });

  /// REQ-MISC-016 (MSC4133): set an arbitrary custom field on the caller's
  /// own global profile (e.g. `pronouns`, `website`). Overwrites any
  /// existing value for [key].
  Future<void> setProfileField(String key, String value);

  /// Reads a single profile field for the caller's own profile. Returns
  /// null if the field isn't set; throws on a real request failure.
  Future<String?> getProfileField(String key);

  /// Removes a custom field from the caller's own profile.
  Future<void> deleteProfileField(String key);

  /// Lists every profile field the homeserver returns for the caller's own
  /// profile, excluding `displayname`/`avatar_url` (already covered by
  /// dedicated calls) — i.e. just the custom MSC4133 fields.
  Future<List<Map<String, String>>> listCustomProfileFields();
  Future<String?> getEvent(String roomId, String eventId);
  Future<String?> getStateEvent(String roomId, String eventType);

  /// REQ-EMOJI-006/REQ-EMOJI-019: a room's custom-emoji "image pack" per
  /// MSC2545 (`im.ponies.room_emotes`/`m.image_pack`) — the merged
  /// `images` object (`{"shortcode": {"url": "mxc://...", ...}}`) across
  /// every image-pack state event the room has (see
  /// barechat_get_room_image_pack's own doc comment for why this can't
  /// just reuse [getStateEvent]'s generic top-level merge). Null when the
  /// room itself can't be resolved; `{}` when it has no image pack.
  Future<String?> getRoomImagePack(String roomId);

  /// REQ-EMOJI-006: the caller's own account-wide MSC2545 image pack
  /// (`im.ponies.user_emotes`/`m.image_pack` GLOBAL ACCOUNT DATA, not room
  /// state) — same merged `images`-object shape/contract as
  /// [getRoomImagePack], just with no `room_id` since this isn't scoped to
  /// any one room. Null when logged out; `{}` when the account has no
  /// user-level pack.
  Future<String?> getUserImagePack();
  Future<void> reportContent(String roomId, String eventId, {String? reason});
  Future<void> ignoreUser(String userId);
  Future<void> unignoreUser(String userId);

  /// REQ-MOD-002: the caller's current `m.ignored_user_list` — the Matrix
  /// user ids [ignoreUser]/[unignoreUser] add to/remove from — so the
  /// timeline can filter an ignored user's messages out of the rendered
  /// view (this app's own timeline is built from the raw `/messages` REST
  /// response, which carries no such filtering itself).
  Future<List<String>> getIgnoredUsers();
  Future<void> verifyDevice(String userId, String deviceId);

  /// Deletes [deviceId] from the caller's own account. Throws
  /// [UiaRequiredException] if the homeserver requires a password (UIA) for
  /// this operation — REQ-E2EE-009 — in which case the caller should prompt
  /// for a password and retry via [deleteDeviceWithPassword].
  Future<void> deleteDevice(String deviceId);
  Future<void> deleteDeviceWithPassword(String deviceId, String password);

  /// Renames [deviceId] server-side (not just a local display override) so
  /// the new name is visible to every other client — REQ-E2EE-009.
  Future<void> renameDevice(String deviceId, String displayName);

  /// Whether [key] opens the account's secret storage. Changes nothing, on the
  /// server or here. `state`: `valid`, `wrong_key`, `no_storage` or `error`
  /// (with `error`). No call returns the key of an existing storage: it is
  /// handed out once, when it is created.
  Future<Map<String, dynamic>> checkRecoveryKey(String key);

  /// A NEW recovery key on the user's request; the old one stops working.
  /// `state`: `created` (then `recovery_key` is present, once),
  /// `needs_recovery_key` (this device lacks secrets; nothing changed) or
  /// `error`.
  Future<Map<String, dynamic>> newRecoveryKey();
  Future<Map<String, dynamic>> crossSigningStatus();

  /// Throws [UiaRequiredException] if the homeserver requires a password
  /// (UIA) for this operation — see [bootstrapCrossSigningWithPassword].
  Future<void> bootstrapCrossSigning();
  Future<void> bootstrapCrossSigningWithPassword(String password);

  /// Builds a fresh client for [homeserver] (rather than reusing whatever
  /// client is already attached — see native/barechat_core/src/
  /// lib.rs:barechat_get_sso_url) so the returned SSO URL targets the
  /// homeserver actually entered on the login screen.
  Future<String> getSsoUrl(String homeserver, String redirectUrl);

  /// Builds the Matrix UIA stage fallback web URL (REQ-AUTH-001/020) inside
  /// the core so the Dart UI does not construct homeserver API URLs itself.
  Future<String> uiaFallbackUrl(String homeserver, String stage, String session);

  /// REQ-AUTH-001/009/017/020: complete an SSO/CAS login after the browser
  /// redirected back to the app carrying a `loginToken` query parameter
  /// (extracted by lib/barechat/features/deep_links.dart).
  Future<void> loginWithToken(String homeserver, String loginToken);

  /// REQ-AUTH-020: log in directly with an already-issued access token.
  /// [userId] and [deviceId] are required alongside the token (see
  /// native/barechat_core/src/lib.rs:barechat_login_with_access_token's doc
  /// comment for why matrix-sdk can't derive them from the token alone
  /// before a session exists). Verified against the real homeserver
  /// (`/account/whoami`) before returning — a wrong/expired token throws.
  Future<void> loginWithAccessToken(
    String homeserver,
    String userId,
    String deviceId,
    String accessToken,
  );

  /// REQ-AUTH-011/REQ-AUTH-018: resolve a homeserver (bare server name or
  /// full URL) via real `.well-known` discovery before attempting login,
  /// so connectivity/discovery/certificate problems surface as a distinct,
  /// visible step rather than being folded into the login call itself.
  /// Returns the resolved homeserver base URL on success.
  Future<String> discoverHomeserver(String input);

  /// REQ-AUTH-007 step 1: request a password-reset email. Returns
  /// `{"sid": ..., "client_secret": ...}` — hold onto both and pass them to
  /// [confirmPasswordReset] once the user has clicked the link the
  /// homeserver emailed them.
  Future<Map<String, String>> requestPasswordReset(
    String homeserver,
    String email,
  );

  /// REQ-AUTH-007/REQ-AUTH-029: resend the password-reset email (a fresh
  /// `send_attempt`, same `clientSecret` — see native/barechat_core/src/
  /// lib.rs:barechat_resend_password_reset for why the secret must be
  /// reused). Returns the same shape as [requestPasswordReset].
  Future<Map<String, String>> resendPasswordReset(
    String homeserver,
    String email,
    String clientSecret,
    int sendAttempt,
  );

  /// REQ-AUTH-007 step 2: complete a password reset using the `sid`/
  /// `clientSecret` from [requestPasswordReset], after the user has clicked
  /// the validation link in their email.
  Future<void> confirmPasswordReset(
    String homeserver,
    String sid,
    String clientSecret,
    String newPassword,
  );

  /// REQ-AUTH-025/REQ-AUTH-027/REQ-AUTH-009: retry registration supplying
  /// one completed UIA stage — a registration token
  /// (`{"type":"m.login.registration_token","token":...}`), a phone/email
  /// 3pid (`{"type":"m.login.msisdn"|"m.login.email.identity",
  /// "threepid_creds":{"sid":...,"client_secret":...}}`), or a generic
  /// fallback acknowledgement (`{"type":"<stage>"}` after the user completed
  /// it on the homeserver's own fallback web page) — after
  /// [MatrixBackend.register] threw [RegisterUiaRequiredException]. `session`
  /// is filled in automatically from [authData] if present, and taken from
  /// the exception otherwise. Throws [RegisterUiaRequiredException] again if
  /// yet another stage is still needed (e.g. the stage was wrong/expired).
  Future<void> registerWithAuth(
    String homeserver,
    String user,
    String password,
    Map<String, dynamic> authData,
  );

  /// REQ-AUTH-025/REQ-AUTH-029: request a registration verification code by
  /// email. Returns `{"sid":..., "client_secret":..., "submit_url":...}`
  /// ("submit_url" empty when absent) to build the `m.login.email.identity`
  /// stage for [registerWithAuth]. Unlike SMS below, this app doesn't call
  /// [submitVerificationToken] for the email case even when `submit_url` is
  /// present — matching REQ-AUTH-007's already-established design, an email
  /// verification is completed by the user clicking the link the homeserver
  /// emails them (out of band), not by typing a code back into this app.
  Future<Map<String, String>> requestRegistrationTokenEmail(
    String homeserver,
    String email,
    int sendAttempt,
  );

  /// REQ-AUTH-025/REQ-AUTH-029: request a registration verification code by
  /// SMS (`country` is a two-letter ISO 3166 code). Returns
  /// `{"sid":..., "client_secret":..., "submit_url":...}` ("submit_url"
  /// empty when absent) to build the `m.login.msisdn` stage for
  /// [registerWithAuth]. When `submit_url` is non-empty, the code the user
  /// receives by SMS must be sent there via [submitVerificationToken]
  /// *before* that stage will validate — see native/barechat_core/src/
  /// lib.rs:submit_verification_token's doc comment for the real bug this
  /// closes (this app previously collected the code but never sent it
  /// anywhere).
  Future<Map<String, String>> requestRegistrationTokenMsisdn(
    String homeserver,
    String country,
    String phoneNumber,
    int sendAttempt,
  );

  /// REQ-AUTH-025: submit a received SMS (or, in principle, email)
  /// verification code to `submitUrl` (from [requestRegistrationTokenMsisdn]/
  /// [requestRegistrationTokenEmail]) so the `sid` is validated server-side
  /// before it's used in a UIA stage via [registerWithAuth].
  Future<void> submitVerificationToken(
    String submitUrl,
    String sid,
    String clientSecret,
    String token,
  );

  /// REQ-MISC-013: restore encrypted room history on a fresh device using a
  /// previously generated recovery key.
  Future<void> recoverBackup(String recoveryKey);

  /// REQ-E2EE-001 / REQ-CHAT-050: interactive SAS device verification.
  /// Requests pending from other devices, discovered via sync.
  Future<List<Map<String, dynamic>>> verificationIncoming();

  /// Start verifying [deviceId] belonging to [userId] (self-verification of
  /// one of the current user's own other devices, in BareChat's UI).
  Future<void> verificationStart(String userId, String deviceId);

  /// Accept an incoming request (from [verificationIncoming]) and start
  /// driving it from this side.
  Future<void> verificationAccept(String userId, String flowId);

  /// Poll the active flow's status. Shape: `{"phase": "none"|"requested"|
  /// "ready"|"sas_started"|"accepted"|"emoji"|"confirmed"|"done"|"cancelled"|
  /// "unsupported_method", "emojis": [...], "reason": "...", ...}`.
  Future<Map<String, dynamic>> verificationStatus();

  /// The emoji/decimal comparison matched.
  Future<void> verificationConfirm();

  /// The emoji/decimal comparison did NOT match — cancels with a specific
  /// reason rather than a generic cancel.
  Future<void> verificationMismatch();

  /// Cancel whichever verification flow is active.
  Future<void> verificationCancel();

  // ───── Stories (REQ-CHAT-016 / REQ-MISC-018) ─────
  //
  // Ephemeral photo/video posts with viewer lists. One dedicated Matrix room
  // per user who posts a story (custom room type `im.barechat.story`,
  // created lazily and always encrypted before anything is ever posted —
  // see native/barechat_core/src/lib.rs's "stories" section for the exact
  // room-creation/encryption/idempotency contract). A story item is a plain
  // `m.room.message` (`msgtype: "im.barechat.story"`) sent into that room,
  // auto-encrypted like any other message. `story_overlay_text` on a story
  // item reuses the exact `||spoiler||` marker convention already
  // implemented by ui/utils.dart's `parseSpoilers()` — render it through
  // that, don't invent a new syntax.

  /// Idempotent: returns this account's own story room, creating (and
  /// encrypting) one on first use. Safe to call repeatedly — always
  /// resolves to the same room id for this account.
  Future<String?> ensureStoryRoom();

  /// Uploads [data] (room-aware — always the encrypted shape, since a story
  /// room is always encrypted) and posts it as a story into [roomId]
  /// (typically the id [ensureStoryRoom] returned). [storyMediaMsgtype] is
  /// `"m.image"` or `"m.video"`. [overlayText] empty means no overlay —
  /// pass through [ui/utils.dart]'s `parseSpoilers()` convention when
  /// rendering, don't strip/reinterpret it here. [overlayDx]/[overlayDy]
  /// are normalized (0.0-1.0) anchor positions for the overlay text;
  /// -1.0 (the default) means "not set" — a sentinel, since `Option<f64>`
  /// can't cross the FFI boundary. Returns the new event's id.
  Future<String?> postStory(
    String roomId,
    List<int> data,
    String mimeType,
    String storyMediaMsgtype, {
    String? filename,
    String overlayText = '',
    double overlayDx = -1.0,
    double overlayDy = -1.0,
  });

  /// Invites [userId] to view this account's story (REQ-MISC-018), creating
  /// the story room first if this is the very first invite ever sent.
  Future<void> inviteStoryViewer(String userId);

  /// Removes [userId] from this account's own story room (revokes their
  /// ability to view future — and, since Matrix membership is required to
  /// read encrypted room history, further — stories). Throws if this
  /// account has never posted a story (nothing to remove anyone from).
  Future<void> removeStoryViewer(String userId);

  /// Everyone currently invited-or-joined to this account's own story room
  /// (excluding self) — the data source for REQ-MISC-018's visibility
  /// settings screen. Each entry: `{"user_id", "display_name", "avatar_url"}`.
  /// An empty list (not an error) when this account has never posted a
  /// story yet.
  Future<List<Map<String, dynamic>>> listStoryViewers();

  /// One entry per *other* user whose story room this account is a member
  /// of (invited or joined) with at least one story posted in the last 24h
  /// — the data source for a stories bar/tray. Each entry: `{"room_id",
  /// "user_id", "display_name", "avatar_url", "latest_ts", "has_unseen"}`.
  /// `has_unseen` reflects whatever [markStorySeen] last recorded for that
  /// room.
  Future<List<Map<String, dynamic>>> storyFeed();

  /// This story room's items from the last 24h (for [roomId], typically one
  /// entry from [storyFeed] or [ensureStoryRoom]'s own room). Each entry:
  /// `{"event_id", "sender", "ts", "story_media_msgtype", "file", "info",
  /// "overlay_text", "overlay_dx", "overlay_dy", "redacted"}`. A redacted
  /// item is still included with `"redacted": true` and no media fields —
  /// never silently dropped — so a viewer can skip/gray it out itself
  /// instead of rendering an empty placeholder (FC #269).
  Future<List<Map<String, dynamic>>> getStoryItems(String roomId);

  /// Local-only (no network) bookkeeping: records that this device has seen
  /// up to [eventId] in [roomId]'s story room. Purely a per-device read
  /// marker (see the Rust-side doc comment for why this isn't synced via
  /// account_data) — feeds [storyFeed]'s `has_unseen`.
  Future<void> markStorySeen(String roomId, String eventId);

  /// Redacts this account's own story item [eventId] in [roomId].
  Future<void> deleteStory(String roomId, String eventId);

  void dispose();
}
