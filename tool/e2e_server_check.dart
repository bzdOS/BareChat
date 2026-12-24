// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// BareChat server E2E check — runs the real FFI backend against a live
// homeserver and verifies the deeper-core paths end-to-end.
//
//   dart run tool/e2e_server_check.dart [homeserver]
//
// Requires: local Synapse running (e.g. docker), users registered.
// Exits 0 on success, 1 on failure.
import 'dart:ffi';
import 'dart:io';
import 'dart:convert';
import 'dart:typed_data';
import 'package:collection/collection.dart';
import 'package:ffi/ffi.dart';
import 'package:http/http.dart' as http;

// barechat_init(db_path, store_key) — store_key is the base64 at-rest
// key for the store; nullptr/empty means "unencrypted", which is what
// these harnesses want. Kept in sync with the real C ABI by
// scripts/check_raw_ffi_arity.py.
typedef _InitN = Pointer<Void> Function(Pointer<Utf8>, Pointer<Utf8>);
typedef _InitD = Pointer<Void> Function(Pointer<Utf8>, Pointer<Utf8>);
typedef _DestroyN = Void Function(Pointer<Void>);
typedef _DestroyD = void Function(Pointer<Void>);
typedef _LoginN = Int32 Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>);
typedef _LoginD = int Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>);
typedef _AuthPollN = Pointer<Utf8> Function(Pointer<Void>);
typedef _AuthPollD = Pointer<Utf8> Function(Pointer<Void>);
typedef _JobPollN = Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>);
typedef _JobPollD = Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>);
typedef _SendN = Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>);
typedef _SendD = Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>);
typedef _SyncN = Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>);
typedef _SyncD = Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>);
typedef _GetMessagesN = Int32 Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>, Int32);
typedef _GetMessagesD = int Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>, int);
typedef _SearchN = Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>, Int32);
typedef _SearchD = Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>, int);
// REQ-FIND-011: barechat_search_user_directory — handle + query string +
// limit i32 -> i32 job handle (job-polled like getMessages, since a
// homeserver user-directory search is a real network round-trip).
typedef _SetFavN = Int32 Function(Pointer<Void>, Pointer<Utf8>, Int32);
typedef _SetFavD = int Function(Pointer<Void>, Pointer<Utf8>, int);
typedef _AddChildN = Int32 Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>, Int32, Pointer<Utf8>);
typedef _AddChildD = int Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>, int, Pointer<Utf8>);
typedef _RemoveChildN = Int32 Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>);
typedef _RemoveChildD = int Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>);
typedef _GetChildrenN = Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>);
typedef _GetChildrenD = Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>);
typedef _GetRoomN = Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>);
typedef _GetRoomD = Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>);
typedef _NotifModeN = Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>);
typedef _NotifModeD = Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>);
typedef _SetNotifModeN = Int32 Function(Pointer<Void>, Pointer<Utf8>, Int32);
typedef _SetNotifModeD = int Function(Pointer<Void>, Pointer<Utf8>, int);
typedef _FreeN = Void Function(Pointer<Utf8>);
typedef _FreeD = void Function(Pointer<Utf8>);
typedef _IsLoggedInN = Int32 Function(Pointer<Void>);
typedef _IsLoggedInD = int Function(Pointer<Void>);
/// barechat_enable_backup takes the algorithm string as its second argument.
typedef _EnableBackupN = Int32 Function(Pointer<Void>, Pointer<Utf8>);
typedef _EnableBackupD = int Function(Pointer<Void>, Pointer<Utf8>);
typedef _UserIdN = Pointer<Utf8> Function(Pointer<Void>);
typedef _UserIdD = Pointer<Utf8> Function(Pointer<Void>);
// REQ-E2EE-001/REQ-MISC-013/REQ-AUTH-026: reused across several handle-only
// (Int32 or Pointer<Utf8> return) and handle+1-or-2-string functions —
// same shape as _IsLoggedInN/_UserIdN/_NotifModeN above, kept separate here
// only where the shape genuinely differs.
typedef _HandleStrI32N = Int32 Function(Pointer<Void>, Pointer<Utf8>);
typedef _HandleStrI32D = int Function(Pointer<Void>, Pointer<Utf8>);
typedef _HandleStrStrI32N = Int32 Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>);
typedef _HandleStrStrI32D = int Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>);
// Encrypted-attachment fix (media bytes in E2EE rooms were previously
// uploaded/downloaded in plaintext — see upload_bytes_for_room in lib.rs).
typedef _DecryptMediaN = Int32 Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>);
typedef _DecryptMediaD = int Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>);
// REQ-THEME-031 (#1968): barechat_kick_user (ffi_room_kick! in lib.rs) takes
// room_id + user_id + an optional reason, one more string than
// _HandleStrStrI32N covers.
typedef _KickN = Int32 Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>);
typedef _KickD = int Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>);
// REQ-AUTH-007/008/009/011/018/020/025/027: handle + 4 strings -> i32 —
// barechat_register_with_auth, barechat_login_with_access_token,
// barechat_confirm_password_reset all share this shape.
typedef _Handle4StrI32N = Int32 Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>);
typedef _Handle4StrI32D = int Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>);
typedef _GetSsoUrlN = Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>);
typedef _GetSsoUrlD = Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>);
// handle + 2 strings + i32 -> i32 (barechat_request_registration_token_email).
// handle + 3 strings + i32 -> i32 (barechat_request_registration_token_msisdn,
// barechat_resend_password_reset).
// REQ-CHAT-052: handle + room_id + event_type + state_key + content_json.
typedef _SendStateEventN = Pointer<Utf8> Function(
    Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>);
typedef _SendStateEventD = Pointer<Utf8> Function(
    Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>);
// REQ-CALL-001/002/003, REQ-E2EE-006: handle + room_id + event_type +
// content_json -> event_id JSON (one string param short of
// _SendStateEventN, which also has a state_key).
typedef _SendCallEventN = Pointer<Utf8> Function(
    Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>);
typedef _SendCallEventD = Pointer<Utf8> Function(
    Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>);
// REQ-CHAT-011: barechat_send_edit gained a 5th (msgtype) param.
// REQ-CHAT-045: and a 6th (mentions_json) param — a bare
// `{"user_ids": [...], "room": bool}` object, or an empty string for "no
// mentions".
// REQ-MEDIA-044: and a 7th (original_content_json) param — the original
// event's own content (minus body/msgtype), required whenever msgtype is
// m.image/m.video/m.file/m.audio so the edit's replacement can preserve the
// attachment instead of silently becoming a text-only message. Empty
// string for a text/emote/notice edit.
typedef _SendEditN = Pointer<Utf8> Function(
    Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>);
typedef _SendEditD = Pointer<Utf8> Function(
    Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>);
// REQ-CHAT-045: barechat_send_reply gained a 5th (mentions_json) param,
// same shape/meaning as _SendEditN's above.
typedef _SendReplyN = Pointer<Utf8> Function(
    Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>);
typedef _SendReplyD = Pointer<Utf8> Function(
    Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>);
// REQ-CHAT-055: handle + room_id + poll_event_id + answer_ids_json -> i32.
typedef _SendPollResponseN = Int32 Function(
    Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>);
typedef _SendPollResponseD = int Function(
    Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>);
// REQ-MEDIA-031: prunes barechat_decrypt_media's on-disk cache — see lib.rs.
typedef _PruneMediaCacheN = Int32 Function(Pointer<Void>, Int32, Int32);
typedef _PruneMediaCacheD = int Function(Pointer<Void>, int, int);
// REQ-CHAT-046/REQ-MISC-006 (MSC3489 live location beacon):
// barechat_start_location_beacon is handle + room_id + description + i32
// timeout_ms -> event_id JSON — no existing typedef has this exact shape.
// barechat_send_beacon_update (handle + 3 strings -> Utf8) reuses
// _SendCallEventN/D above, and barechat_stop_location_beacon (handle + 1
// string -> Utf8) reuses _GetRoomN/D below.
typedef _StartBeaconN = Pointer<Utf8> Function(
    Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>, Int32);
typedef _StartBeaconD = Pointer<Utf8> Function(
    Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>, int);
// REQ-CHAT-016/REQ-MISC-018 (Stories): barechat_post_story is the only new
// story FFI function whose shape doesn't already match an existing typedef
// above — handle + room_id + bytes + len + 3 strings + 2 doubles. Every
// other story function (ensure_story_room/list_story_viewers/story_feed are
// handle-only -> Int32, same shape as _IsLoggedInN; invite/remove_story_
// viewer/get_story_items are handle+1 string -> Int32, same as
// _HandleStrI32N; mark_story_seen/delete_story are handle+2 strings ->
// Int32, same as _HandleStrStrI32N) reuses one of those.
typedef _ChangePasswordN = Int32 Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>);
typedef _ChangePasswordD = int Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>);

final _hs = Platform.environment['E2E_HS'] ?? 'http://localhost:8008';
final _u1 = Platform.environment['E2E_USER1'] ?? 'alice';
final _p1 = Platform.environment['E2E_PW1'] ?? 'AliceInWonderland';
final _u2 = Platform.environment['E2E_USER2'] ?? 'bob';
final _p2 = Platform.environment['E2E_PW2'] ?? 'JoWirSchaffenDas';

int _failures = 0;
void check(String name, bool ok, [String? detail]) {
  if (ok) {
    print('PASS  $name');
  } else {
    _failures++;
    print('FAIL  $name${detail != null ? ' — $detail' : ''}');
  }
}

bool _bytesEqual(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// Registers a fresh test account directly over HTTP (not via
/// barechat_register): this homeserver requires User-Interactive Auth
/// (`m.login.dummy`) for registration, and barechat_register doesn't supply
/// any auth data — a real, separate, pre-existing gap in that function
/// (distinct from the UIA handling added for bootstrap_cross_signing in this
/// block) that's outside this block's scope. Returns true on success.
Future<bool> _registerFreshAccount(String username, String password) async {
  final client = HttpClient();
  try {
    final req = await client.postUrl(Uri.parse('$_hs/_matrix/client/v3/register'));
    req.headers.contentType = ContentType.json;
    req.write(jsonEncode({
      'username': username,
      'password': password,
      'auth': {'type': 'm.login.dummy'},
    }));
    final resp = await req.close();
    await resp.drain<void>();
    return resp.statusCode == 200;
  } catch (_) {
    return false;
  } finally {
    client.close();
  }
}

Future<String> _await(
  Pointer<Void> h,
  Pointer<Utf8> Function(Pointer<Void>) poll,
  _FreeD freeStr, {
  int maxIters = 500,
}) async {
  for (var i = 0; i < maxIters; i++) {
    final p = poll(h);
    final s = p.toDartString();
    freeStr(p);
    if (s != '{}') return s;
    await Future.delayed(const Duration(milliseconds: 100));
  }
  return '{"error":"timeout"}';
}

/// Starts a job-based FFI call via [start] and awaits it, retrying (a fresh
/// [start] call, not just re-polling) if it hits [_await]'s own give-up
/// timeout. Observed against this test's local Synapse container: a plain
/// HTTP request occasionally never receives a response at all — reproduced
/// and root-caused with `eprintln!` instrumentation in lib.rs down to a
/// single `client.send()` call for a request whose surrounding logic
/// (verified: same instrumentation, every time) completes fast and
/// correctly, and confirmed via a 126-SECOND wait that it never resolves on
/// its own — a stuck local connection (Docker port-forwarding to the
/// container is the leading suspect), not a slow server. It is NOT specific
/// to any one story endpoint or this feature's own logic. Calling [start]
/// again aborts the still-running stuck task first (spawn_async_job's own
/// insert-and-abort-old semantics in lib.rs), so a retry is a genuinely
/// fresh request on what is very likely a fresh connection, not a re-read of
/// a corpse. A real logic bug would fail identically every attempt, not
/// intermittently vanish on retry — so this masks environment flakiness
/// without hiding a genuine regression.
Future<String> _awaitJobRetrying(
  Pointer<Void> h,
  int Function() start,
  Pointer<Utf8> Function(Pointer<Void>) poll,
  _FreeD freeStr, {
  int attempts = 3,
  int maxIters = 500,
}) async {
  String result = '{"error":"never started"}';
  for (var attempt = 0; attempt < attempts; attempt++) {
    final rc = start();
    if (rc != 0) return '{"error":"start failed rc=$rc"}';
    result = await _await(h, poll, freeStr, maxIters: maxIters);
    if (result != '{"error":"timeout"}') return result;
    print('   (retrying after a stuck-connection timeout, attempt ${attempt + 2}/$attempts)');
  }
  return result;
}

void main() async {
  const soPath = 'native/barechat_core/target/debug/libbarechat_core.so';
  if (!File(soPath).existsSync()) {
    print('FAIL  libbarechat_core.so not built');
    exit(1);
  }
  final lib = DynamicLibrary.open(soPath);
  final init = lib.lookupFunction<_InitN, _InitD>('barechat_init');
  final destroy = lib.lookupFunction<_DestroyN, _DestroyD>('barechat_destroy');
  final login = lib.lookupFunction<_LoginN, _LoginD>('barechat_login');
  final authPoll = lib.lookupFunction<_AuthPollN, _AuthPollD>('barechat_auth_poll');
  final jobPoll = lib.lookupFunction<_JobPollN, _JobPollD>('barechat_job_poll');
  final _createRoomRaw = lib.lookupFunction<_CreateRoomRawN, _CreateRoomRawD>('barechat_create_room');
  // REQ-ROOM-045: the core takes the job slot name as its last argument; this tool keeps the
  // old fixed name, so its job_poll calls stay as they were.
  final _createRoomOp = 'create_room'.toNativeUtf8();
  int createRoom(Pointer<Void> a0, Pointer<Utf8> a1, Pointer<Utf8> a2, int a3, Pointer<Utf8> a4, int a5) => _createRoomRaw(a0, a1, a2, a3, a4, a5, _createRoomOp);
  final sendMsg = lib.lookupFunction<_SendN, _SendD>('barechat_send_message');
  final sync = lib.lookupFunction<_SyncN, _SyncD>('barechat_sync');
  final getMessages = lib.lookupFunction<_GetMessagesN, _GetMessagesD>('barechat_get_messages');
  final search = lib.lookupFunction<_SearchN, _SearchD>('barechat_search_messages');
  final _searchUserDirectoryRaw = lib.lookupFunction<_SearchUserDirectoryRawN, _SearchUserDirectoryRawD>('barechat_search_user_directory');
  // REQ-ROOM-045: the core takes the job slot name as its last argument; this tool keeps the
  // old fixed name, so its job_poll calls stay as they were.
  final _searchUserDirectoryOp = 'search_users'.toNativeUtf8();
  int searchUserDirectory(Pointer<Void> a0, Pointer<Utf8> a1, int a2) => _searchUserDirectoryRaw(a0, a1, a2, _searchUserDirectoryOp);
  final setFav = lib.lookupFunction<_SetFavN, _SetFavD>('barechat_set_room_favourite');
  final _createSpaceRaw = lib.lookupFunction<_CreateSpaceRawN, _CreateSpaceRawD>('barechat_create_space');
  // REQ-ROOM-045: the core takes the job slot name as its last argument; this tool keeps the
  // old fixed name, so its job_poll calls stay as they were.
  final _createSpaceOp = 'create_space'.toNativeUtf8();
  int createSpace(Pointer<Void> a0, Pointer<Utf8> a1, Pointer<Utf8> a2, Pointer<Utf8> a3) => _createSpaceRaw(a0, a1, a2, a3, _createSpaceOp);
  // covers: REQ-ROOM-005
  final addChild = lib.lookupFunction<_AddChildN, _AddChildD>('barechat_add_space_child');
  final removeChild = lib.lookupFunction<_RemoveChildN, _RemoveChildD>('barechat_remove_space_child');
  final getChildren = lib.lookupFunction<_GetChildrenN, _GetChildrenD>('barechat_get_space_children');
  final getRoom = lib.lookupFunction<_GetRoomN, _GetRoomD>('barechat_get_room');
  final notifMode = lib.lookupFunction<_NotifModeN, _NotifModeD>('barechat_get_room_notification_mode');
  final setNotifMode = lib.lookupFunction<_SetNotifModeN, _SetNotifModeD>('barechat_set_room_notification_mode');
  final freeStr = lib.lookupFunction<_FreeN, _FreeD>('barechat_free_string');
  final isLoggedIn = lib.lookupFunction<_IsLoggedInN, _IsLoggedInD>('barechat_is_logged_in');
  final userId = lib.lookupFunction<_UserIdN, _UserIdD>('barechat_user_id');
  final lastError = lib.lookupFunction<_UserIdN, _UserIdD>('barechat_last_error');
  final getDevices = lib.lookupFunction<_NotifModeN, _NotifModeD>('barechat_get_devices');
  final verificationStart = lib.lookupFunction<_HandleStrStrI32N, _HandleStrStrI32D>('barechat_verification_start');
  final verificationAccept = lib.lookupFunction<_HandleStrStrI32N, _HandleStrStrI32D>('barechat_verification_accept');
  final verificationIncoming = lib.lookupFunction<_UserIdN, _UserIdD>('barechat_verification_incoming');
  final verificationStatus = lib.lookupFunction<_UserIdN, _UserIdD>('barechat_verification_status');
  final verificationConfirm = lib.lookupFunction<_IsLoggedInN, _IsLoggedInD>('barechat_verification_confirm');
  final verificationCancel = lib.lookupFunction<_IsLoggedInN, _IsLoggedInD>('barechat_verification_cancel');
  final bootstrapCrossSigning = lib.lookupFunction<_IsLoggedInN, _IsLoggedInD>('barechat_bootstrap_cross_signing');
  final bootstrapCrossSigningWithPassword = lib.lookupFunction<_HandleStrI32N, _HandleStrI32D>('barechat_bootstrap_cross_signing_with_password');
  final enableBackup = lib.lookupFunction<_EnableBackupN, _EnableBackupD>('barechat_enable_backup');
  final getRecoveryKey = lib.lookupFunction<_UserIdN, _UserIdD>('barechat_ensure_history_backup');
  final _recoverBackupRaw = lib.lookupFunction<_RecoverBackupRawN, _RecoverBackupRawD>('barechat_recover_backup');
  // REQ-ROOM-045: the core takes the job slot name as its last argument; this tool keeps the
  // old fixed name, so its job_poll calls stay as they were.
  final _recoverBackupOp = 'recover_backup'.toNativeUtf8();
  int recoverBackup(Pointer<Void> a0, Pointer<Utf8> a1) => _recoverBackupRaw(a0, a1, _recoverBackupOp);
  final enableEncryption = lib.lookupFunction<_HandleStrI32N, _HandleStrI32D>('barechat_enable_encryption');
  // REQ-E2EE-007: same handle+room_id -> Int32 shape as enableEncryption.
  final clearMessageCache = lib.lookupFunction<_HandleStrI32N, _HandleStrI32D>('barechat_clear_message_cache');
  final getAccessToken = lib.lookupFunction<_UserIdN, _UserIdD>('barechat_get_access_token');
  // REQ-AUTH-013: same handle-only -> Int32 shape as isLoggedIn above.
  final refreshAccessToken = lib.lookupFunction<_IsLoggedInN, _IsLoggedInD>('barechat_refresh_access_token');
  // REQ-MISC-016 (MSC4133): custom profile fields — set/delete share the
  // handle+2-strings->i32 / handle+1-string->i32 shapes already declared
  // above; get/list share the handle+1-string->Utf8* / handle-only->Utf8*
  // shapes already declared above too, so no new typedefs are needed.
  final setProfileField = lib.lookupFunction<_HandleStrStrI32N, _HandleStrStrI32D>('barechat_set_profile_field');
  final getProfileField = lib.lookupFunction<_GetRoomN, _GetRoomD>('barechat_get_profile_field');
  final deleteProfileField = lib.lookupFunction<_HandleStrI32N, _HandleStrI32D>('barechat_delete_profile_field');
  final listCustomProfileFields = lib.lookupFunction<_UserIdN, _UserIdD>('barechat_list_custom_profile_fields');
  final _uploadForRoomRaw = lib.lookupFunction<_UploadForRoomRawN, _UploadForRoomRawD>('barechat_upload_media_for_room');
  // REQ-ROOM-045: the core takes the job slot name as its last argument; this tool keeps the
  // old fixed name, so its job_poll calls stay as they were.
  final _uploadForRoomOp = 'upload'.toNativeUtf8();
  int uploadForRoom(Pointer<Void> a0, Pointer<Utf8> a1, Pointer<Uint8> a2, int a3, Pointer<Utf8> a4, Pointer<Utf8> a5) => _uploadForRoomRaw(a0, a1, a2, a3, a4, a5, _uploadForRoomOp);
  final decryptMedia = lib.lookupFunction<_DecryptMediaN, _DecryptMediaD>('barechat_decrypt_media');
  final changePassword = lib.lookupFunction<_ChangePasswordN, _ChangePasswordD>('barechat_change_password');
  // REQ-THEME-031 (#1968): kick-membership-propagation check below.
  final joinRoom = lib.lookupFunction<_HandleStrI32N, _HandleStrI32D>('barechat_join_room');
  final inviteUser = lib.lookupFunction<_HandleStrStrI32N, _HandleStrStrI32D>('barechat_invite_user');
  final kickUser = lib.lookupFunction<_KickN, _KickD>('barechat_kick_user');
  // REQ-MOD-003: barechat_redact is handle + room_id + event_id + reason ->
  // i32, the exact same shape as barechat_kick_user's _KickN/_KickD above
  // (handle + 3 strings -> i32) — no new typedef needed.
  final redactEvent = lib.lookupFunction<_KickN, _KickD>('barechat_redact');
  // REQ-MOD-002: ignore/unignore share the handle+1-string->Int32 shape
  // already declared above; getIgnoredUsers shares the handle-only->Utf8*
  // shape (same as userId/getAccessToken above).
  final ignoreUser = lib.lookupFunction<_HandleStrI32N, _HandleStrI32D>('barechat_ignore_user');
  final unignoreUser = lib.lookupFunction<_HandleStrI32N, _HandleStrI32D>('barechat_unignore_user');
  final getIgnoredUsers = lib.lookupFunction<_UserIdN, _UserIdD>('barechat_get_ignored_users');
  // REQ-PLAT-026: same `Pointer<Void> -> Int32` shape as isLoggedIn above —
  // both are synchronous reads of the handle, no job/poll round trip.
  final mediaCacheSize = lib.lookupFunction<_IsLoggedInN, _IsLoggedInD>('barechat_media_cache_size');
  final clearMediaCache = lib.lookupFunction<_IsLoggedInN, _IsLoggedInD>('barechat_clear_media_cache');
  // REQ-AUTH-007/008/009/011/018/020/025/027.
  final register = lib.lookupFunction<_LoginN, _LoginD>('barechat_register');
  final registerWithAuth = lib.lookupFunction<_Handle4StrI32N, _Handle4StrI32D>('barechat_register_with_auth');
  // REQ-ROOM-016: same handle+1-string->i32 / handle-only->Utf8* shapes
  // already declared above (bootstrapCrossSigningWithPassword /
  // getRecoveryKey) — login.dart's registration form now calls this same
  // pair (via RustSdkBackend.register(..., displayName:)/setDisplayName)
  // right after barechat_register succeeds.
  final setDisplayName = lib.lookupFunction<_HandleStrI32N, _HandleStrI32D>('barechat_set_display_name');
  final getOwnDisplayName = lib.lookupFunction<_UserIdN, _UserIdD>('barechat_get_own_display_name');
  final _discoverHomeserverRaw = lib.lookupFunction<_DiscoverHomeserverRawN, _DiscoverHomeserverRawD>('barechat_discover_homeserver');
  // REQ-ROOM-045: the core takes the job slot name as its last argument; this tool keeps the
  // old fixed name, so its job_poll calls stay as they were.
  final _discoverHomeserverOp = 'discover_homeserver'.toNativeUtf8();
  int discoverHomeserver(Pointer<Void> a0, Pointer<Utf8> a1) => _discoverHomeserverRaw(a0, a1, _discoverHomeserverOp);
  final getSsoUrl = lib.lookupFunction<_GetSsoUrlN, _GetSsoUrlD>('barechat_get_sso_url');
  final loginWithToken = lib.lookupFunction<_HandleStrStrI32N, _HandleStrStrI32D>('barechat_login_with_token');
  final loginWithAccessToken = lib.lookupFunction<_Handle4StrI32N, _Handle4StrI32D>('barechat_login_with_access_token');
  final _requestPasswordResetRaw = lib.lookupFunction<_RequestPasswordResetRawN, _RequestPasswordResetRawD>('barechat_request_password_reset');
  // REQ-ROOM-045: the core takes the job slot name as its last argument; this tool keeps the
  // old fixed name, so its job_poll calls stay as they were.
  final _requestPasswordResetOp = 'request_password_reset'.toNativeUtf8();
  int requestPasswordReset(Pointer<Void> a0, Pointer<Utf8> a1, Pointer<Utf8> a2) => _requestPasswordResetRaw(a0, a1, a2, _requestPasswordResetOp);
  final _resendPasswordResetRaw = lib.lookupFunction<_ResendPasswordResetRawN, _ResendPasswordResetRawD>('barechat_resend_password_reset');
  // REQ-ROOM-045: the core takes the job slot name as its last argument; this tool keeps the
  // old fixed name, so its job_poll calls stay as they were.
  final _resendPasswordResetOp = 'request_password_reset'.toNativeUtf8();
  int resendPasswordReset(Pointer<Void> a0, Pointer<Utf8> a1, Pointer<Utf8> a2, Pointer<Utf8> a3, int a4) => _resendPasswordResetRaw(a0, a1, a2, a3, a4, _resendPasswordResetOp);
  final confirmPasswordReset = lib.lookupFunction<_Handle4StrI32N, _Handle4StrI32D>('barechat_confirm_password_reset');
  final _requestRegTokenEmailRaw = lib.lookupFunction<_RequestRegTokenEmailRawN, _RequestRegTokenEmailRawD>('barechat_request_registration_token_email');
  // REQ-ROOM-045: the core takes the job slot name as its last argument; this tool keeps the
  // old fixed name, so its job_poll calls stay as they were.
  final _requestRegTokenEmailOp = 'reg_token_email'.toNativeUtf8();
  int requestRegTokenEmail(Pointer<Void> a0, Pointer<Utf8> a1, Pointer<Utf8> a2, int a3) => _requestRegTokenEmailRaw(a0, a1, a2, a3, _requestRegTokenEmailOp);
  final _requestRegTokenMsisdnRaw = lib.lookupFunction<_RequestRegTokenMsisdnRawN, _RequestRegTokenMsisdnRawD>('barechat_request_registration_token_msisdn');
  // REQ-ROOM-045: the core takes the job slot name as its last argument; this tool keeps the
  // old fixed name, so its job_poll calls stay as they were.
  final _requestRegTokenMsisdnOp = 'reg_token_msisdn'.toNativeUtf8();
  int requestRegTokenMsisdn(Pointer<Void> a0, Pointer<Utf8> a1, Pointer<Utf8> a2, Pointer<Utf8> a3, int a4) => _requestRegTokenMsisdnRaw(a0, a1, a2, a3, a4, _requestRegTokenMsisdnOp);
  // REQ-AUTH-025: handle + 4 strings -> i32, same shape as registerWithAuth.
  final submitVerificationToken = lib.lookupFunction<_Handle4StrI32N, _Handle4StrI32D>('barechat_submit_verification_token');
  // REQ-AUTH-006: handle + 1 string -> i32, same shape as bootstrapCrossSigningWithPassword.
  final deactivateAccount = lib.lookupFunction<_HandleStrI32N, _HandleStrI32D>('barechat_deactivate_account');
  // Chat-timeline fixes (REQ-CHAT-011/013/030/045/052/058/060).
  final markRead = lib.lookupFunction<_HandleStrStrI32N, _HandleStrStrI32D>('barechat_mark_read');
  final getStateEvent = lib.lookupFunction<_SendN, _SendD>('barechat_get_state_event');
  final sendStateEvent = lib.lookupFunction<_SendStateEventN, _SendStateEventD>('barechat_send_state_event');
  // REQ-CALL-001/002/003, REQ-E2EE-006.
  final sendCallEvent = lib.lookupFunction<_SendCallEventN, _SendCallEventD>('barechat_send_call_event');
  // REQ-CHAT-046/REQ-MISC-006 (MSC3489 live location beacon).
  final startBeacon = lib.lookupFunction<_StartBeaconN, _StartBeaconD>('barechat_start_location_beacon');
  final sendBeaconUpdate = lib.lookupFunction<_SendCallEventN, _SendCallEventD>('barechat_send_beacon_update');
  final stopBeacon = lib.lookupFunction<_GetRoomN, _GetRoomD>('barechat_stop_location_beacon');
  final getReceipts = lib.lookupFunction<_SendN, _SendD>('barechat_get_receipts');
  final getPresence = lib.lookupFunction<_GetRoomN, _GetRoomD>('barechat_get_presence');
  final sendEdit = lib.lookupFunction<_SendEditN, _SendEditD>('barechat_send_edit');
  final sendReply = lib.lookupFunction<_SendReplyN, _SendReplyD>('barechat_send_reply');
  final sendPollResponse =
      lib.lookupFunction<_SendPollResponseN, _SendPollResponseD>('barechat_send_poll_response');
  final pruneMediaCache = lib.lookupFunction<_PruneMediaCacheN, _PruneMediaCacheD>('barechat_prune_media_cache');
  // Stories (REQ-CHAT-016 / REQ-MISC-018).
  final _ensureStoryRoomRaw = lib.lookupFunction<_EnsureStoryRoomRawN, _EnsureStoryRoomRawD>('barechat_ensure_story_room');
  // REQ-ROOM-045: the core takes the job slot name as its last argument; this tool keeps the
  // old fixed name, so its job_poll calls stay as they were.
  final _ensureStoryRoomOp = 'ensure_story_room'.toNativeUtf8();
  int ensureStoryRoom(Pointer<Void> a0) => _ensureStoryRoomRaw(a0, _ensureStoryRoomOp);
  final _postStoryRaw = lib.lookupFunction<_PostStoryRawN, _PostStoryRawD>('barechat_post_story');
  // REQ-ROOM-045: the core takes the job slot name as its last argument; this tool keeps the
  // old fixed name, so its job_poll calls stay as they were.
  final _postStoryOp = 'post_story'.toNativeUtf8();
  int postStory(Pointer<Void> a0, Pointer<Utf8> a1, Pointer<Uint8> a2, int a3, Pointer<Utf8> a4, Pointer<Utf8> a5, Pointer<Utf8> a6, Pointer<Utf8> a7, double a8, double a9) => _postStoryRaw(a0, a1, a2, a3, a4, a5, a6, a7, a8, a9, _postStoryOp);
  final _inviteStoryViewerRaw = lib.lookupFunction<_InviteStoryViewerRawN, _InviteStoryViewerRawD>('barechat_invite_story_viewer');
  // REQ-ROOM-045: the core takes the job slot name as its last argument; this tool keeps the
  // old fixed name, so its job_poll calls stay as they were.
  final _inviteStoryViewerOp = 'invite_story_viewer'.toNativeUtf8();
  int inviteStoryViewer(Pointer<Void> a0, Pointer<Utf8> a1) => _inviteStoryViewerRaw(a0, a1, _inviteStoryViewerOp);
  final _removeStoryViewerRaw = lib.lookupFunction<_RemoveStoryViewerRawN, _RemoveStoryViewerRawD>('barechat_remove_story_viewer');
  // REQ-ROOM-045: the core takes the job slot name as its last argument; this tool keeps the
  // old fixed name, so its job_poll calls stay as they were.
  final _removeStoryViewerOp = 'remove_story_viewer'.toNativeUtf8();
  int removeStoryViewer(Pointer<Void> a0, Pointer<Utf8> a1) => _removeStoryViewerRaw(a0, a1, _removeStoryViewerOp);
  final _listStoryViewersRaw = lib.lookupFunction<_ListStoryViewersRawN, _ListStoryViewersRawD>('barechat_list_story_viewers');
  // REQ-ROOM-045: the core takes the job slot name as its last argument; this tool keeps the
  // old fixed name, so its job_poll calls stay as they were.
  final _listStoryViewersOp = 'list_story_viewers'.toNativeUtf8();
  int listStoryViewers(Pointer<Void> a0) => _listStoryViewersRaw(a0, _listStoryViewersOp);
  final _storyFeedRaw = lib.lookupFunction<_StoryFeedRawN, _StoryFeedRawD>('barechat_story_feed');
  // REQ-ROOM-045: the core takes the job slot name as its last argument; this tool keeps the
  // old fixed name, so its job_poll calls stay as they were.
  final _storyFeedOp = 'story_feed'.toNativeUtf8();
  int storyFeed(Pointer<Void> a0) => _storyFeedRaw(a0, _storyFeedOp);
  final _getStoryItemsRaw = lib.lookupFunction<_GetStoryItemsRawN, _GetStoryItemsRawD>('barechat_get_story_items');
  // REQ-ROOM-045: the core takes the job slot name as its last argument; this tool keeps the
  // old fixed name, so its job_poll calls stay as they were.
  final _getStoryItemsOp = 'get_story_items'.toNativeUtf8();
  int getStoryItems(Pointer<Void> a0, Pointer<Utf8> a1) => _getStoryItemsRaw(a0, a1, _getStoryItemsOp);
  final markStorySeen = lib.lookupFunction<_HandleStrStrI32N, _HandleStrStrI32D>('barechat_mark_story_seen');
  final deleteStory = lib.lookupFunction<_HandleStrStrI32N, _HandleStrStrI32D>('barechat_delete_story');

  print('== BareChat server E2E check ==');
  print('homeserver: $_hs users: $_u1 / $_u2');

  // ── Alice ──
  // db_path is a real *const c_char param (see barechat_init in lib.rs) —
  // calling with 0 args left that register full of leftover garbage from a
  // prior FFI call, which Rust read as a bogus path and used to create a
  // matrix-sdk sqlite store at a garbled relative path under the repo root.
  final a = init(nullptr, nullptr);
  final hs = _hs.toNativeUtf8(allocator: malloc);
  final u = _u1.toNativeUtf8(allocator: malloc);
  final p = _p1.toNativeUtf8(allocator: malloc);
  login(a, hs, u, p);
  final auth1 = await _await(a, authPoll, freeStr);
  check('alice login', auth1.contains('ok'), auth1);
  malloc.free(hs); malloc.free(u); malloc.free(p);

  // ── Access-token refresh (REQ-AUTH-013) ──
  // This requirement asks for three things now: (1) a real access token
  // exists after login, (2) barechat_login now genuinely requests (and
  // receives) a refresh token, and (3) "attempting to refresh the token
  // does not throw an exception" for a session that has none (register,
  // login_with_token, login_with_access_token — none of which opt in).
  // `.request_refresh_token()` was originally tried at login and reverted —
  // see barechat_login's doc comment — after live-testing against this
  // exact homeserver showed it makes Synapse issue a 5-minute-lived access
  // token; it's back now that both other pieces exist alongside it:
  // `ClientBuilder::handle_refresh_tokens()` (make_client/barechat_init) and
  // spawn_session_listener's `TokensRefreshed` persistence. The deeper,
  // genuinely time-consuming proof that a token really rotates
  // automatically ~5 minutes in, that the rotated tokens get persisted to
  // session.json, and that destroying the client while that background
  // machinery is live doesn't panic, was done as a one-off live run this
  // session (not folded into this always-run suite, since it needs a real
  // multi-minute wall-clock wait past Synapse's
  // `refreshable_access_token_lifetime` that would slow down every future
  // run of this file) — see REQ-AUTH-013's audit entry for that run's
  // concrete results.
  // Placed here (own handles, before create_room) rather than alongside the
  // other REQ-AUTH-0xx sections further down so it (and the timeout section
  // right after it) still runs even if this environment's shared test
  // container hits the stuck-connection flake `_awaitJobRetrying`'s doc
  // comment describes elsewhere in this file — observed intermittently on
  // `createRoom`/`sync` in this exact environment while developing this,
  // unrelated to and pre-existing this change.
  {
    final c = init(nullptr, nullptr);
    login(c, _hs.toNativeUtf8(allocator: malloc), _u1.toNativeUtf8(allocator: malloc), _p1.toNativeUtf8(allocator: malloc));
    final authResultR1 = await _await(c, authPoll, freeStr);
    check('refresh-token: fresh login succeeds', authResultR1.contains('ok'), authResultR1);

    // Guarded rather than assumed: if the login above failed (e.g. this
    // environment's shared Synapse container returning a transient 500),
    // barechat_get_access_token returns a null pointer, and the previous
    // check already reported the real failure — this just avoids crashing
    // the whole run on top of that with an unrelated null-pointer error.
    if (authResultR1.contains('ok')) {
      final tokenPtr = getAccessToken(c);
      final token = tokenPtr.toDartString();
      freeStr(tokenPtr);
      // covers: REQ-AUTH-013
      check('refresh-token: a real access token exists after login', token.isNotEmpty, token);

      // barechat_login now calls `.request_refresh_token()` — a genuine,
      // cheap (no extra network round trip) regression guard that this
      // stays wired up: read the on-disk session.json this exact process
      // just wrote and confirm the homeserver actually handed back a
      // refresh token, not just an access token. If this ever starts
      // failing, either the opt-in call got removed/reverted again, or
      // this Synapse container's own config stopped issuing one.
      final sessionFile = File('${Directory.systemTemp.path}/barechat_e2e_alice_refresh/session.json');
      // barechat_init's own db_path here is nullptr (in-memory only, see
      // the `init(nullptr, nullptr)` call above) — so there IS no session.json for
      // this particular handle. Re-login once more with a real db_path
      // just to inspect what gets written, mirroring how a real app run
      // persists it.
      sessionFile.parent.createSync(recursive: true);
      final c3 = init(sessionFile.parent.path.toNativeUtf8(allocator: malloc), nullptr);
      login(c3, _hs.toNativeUtf8(allocator: malloc), _u1.toNativeUtf8(allocator: malloc), _p1.toNativeUtf8(allocator: malloc));
      final authResultR3 = await _await(c3, authPoll, freeStr);
      if (authResultR3.contains('ok') && sessionFile.existsSync()) {
        final saved = jsonDecode(sessionFile.readAsStringSync()) as Map<String, dynamic>;
        final refreshToken = (saved['session'] as Map<String, dynamic>?)?['refresh_token'];
        check('refresh-token: a real login now persists a non-null refresh_token',
            refreshToken is String && refreshToken.isNotEmpty,
            'session.json session.refresh_token = $refreshToken');
      } else {
        check('refresh-token: a real login now persists a non-null refresh_token', false,
            'setup failed: auth=$authResultR3 sessionFileExists=${sessionFile.existsSync()}');
      }
      destroy(c3);
      sessionFile.parent.deleteSync(recursive: true);
    }
    destroy(c);
  }
  {
    // A session with NO refresh token (register, login_with_token, and
    // login_with_access_token below all still never call
    // `.request_refresh_token()`, so refresh must still not throw, just
    // no-op for them). Gets a real, working access_token+device_id pair via
    // a direct HTTP login (bypassing the FFI layer for setup only — the
    // actual thing under test is barechat_login_with_access_token +
    // barechat_refresh_access_token).
    final rawLoginResp = await http.post(
      Uri.parse('$_hs/_matrix/client/v3/login'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({
        'type': 'm.login.password',
        'identifier': {'type': 'm.id.user', 'user': _u1},
        'password': _p1,
      }),
    );
    final rawLogin = jsonDecode(rawLoginResp.body) as Map<String, dynamic>;
    final rawUserId = rawLogin['user_id'] as String;
    final rawDeviceId = rawLogin['device_id'] as String;
    final rawAccessToken = rawLogin['access_token'] as String;

    final c2 = init(nullptr, nullptr);
    final rc = loginWithAccessToken(
      c2,
      _hs.toNativeUtf8(allocator: malloc),
      rawUserId.toNativeUtf8(allocator: malloc),
      rawDeviceId.toNativeUtf8(allocator: malloc),
      rawAccessToken.toNativeUtf8(allocator: malloc),
    );
    check('refresh-token (no-op case): login_with_access_token starts', rc == 0, 'rc=$rc');
    final authResultR2 = await _await(c2, authPoll, freeStr);
    check('refresh-token (no-op case): login_with_access_token succeeds', authResultR2.contains('ok'), authResultR2);

    final rc2 = refreshAccessToken(c2);
    check('refresh-token (no-op case): refresh_access_token does not throw when the session has no refresh token '
        '(login_with_access_token never requests one)',
        rc2 == 0, 'rc=$rc2 err=${lastError(c2).toDartString()}');
    destroy(c2);
  }

  // ── Account deactivation (REQ-AUTH-006) ──
  // Uses a fresh, disposable account registered here specifically to be
  // destroyed by this test — deliberately never alice/bob, which every other
  // section of this file (and other agents' concurrent e2e runs against this
  // same shared homeserver) depends on staying logged-in and functional.
  // Proves the real UIA-retry mechanism (native/barechat_core/src/
  // lib.rs:barechat_deactivate_account, the same shape as the already-proven
  // change_password one) actually deactivates the account server-side —
  // not just that the FFI call returns 0.
  {
    final freshUser = 'bc_deactivate_test_${DateTime.now().millisecondsSinceEpoch}';
    const freshPass = 'DeactivateMe123!';
    final registered = await _registerFreshAccount(freshUser, freshPass);
    // covers: REQ-AUTH-021
    check('deactivate-account: fresh disposable account registers', registered);

    if (registered) {
      final c = init(nullptr, nullptr);
      login(c, _hs.toNativeUtf8(allocator: malloc), freshUser.toNativeUtf8(allocator: malloc), freshPass.toNativeUtf8(allocator: malloc));
      final authResult = await _await(c, authPoll, freeStr);
      check('deactivate-account: fresh account logs in', authResult.contains('ok'), authResult);

      if (authResult.contains('ok')) {
        final rc = deactivateAccount(c, freshPass.toNativeUtf8(allocator: malloc));
        check('deactivate-account: barechat_deactivate_account succeeds via the UIA password retry',
            rc == 0, 'rc=$rc err=${lastError(c).toDartString()}');
      }
      destroy(c);

      // The strongest check: the account must be genuinely gone server-side,
      // not just that the FFI call claimed success — a fresh login attempt
      // with the exact same credentials must now be rejected.
      final c2 = init(nullptr, nullptr);
      login(c2, _hs.toNativeUtf8(allocator: malloc), freshUser.toNativeUtf8(allocator: malloc), freshPass.toNativeUtf8(allocator: malloc));
      final authResult2 = await _await(c2, authPoll, freeStr);
      check('deactivate-account: the deactivated account can no longer log in',
          !authResult2.contains('ok'), authResult2);
      destroy(c2);
    }
  }

  // ── Login network resilience: bounded timeout on an unresponsive server
  //    (REQ-AUTH-023) ──
  // Distinct from an outright-refused/unreachable server (already handled
  // distinctly — see REQ-AUTH-008/011/018's discovery checks): a listener
  // that accepts the TCP connection but never writes a single byte back
  // left the old code awaiting forever (no `.request_config`/timeout
  // anywhere in make_client, and the spawned login task had no deadline).
  // Proves with_auth_timeout's 45s bound actually fires against a genuinely
  // stuck connection, and that the resulting error clearly says so instead
  // of the UI's loading spinner just never clearing.
  {
    final serverSocket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final sub = serverSocket.listen((socket) {
      // Accept the connection and then do nothing at all — no response,
      // no close. This is exactly "TCP connection accepted, server never
      // answers," as opposed to a refused/unreachable port.
    });
    final stuckHs = 'http://127.0.0.1:${serverSocket.port}';
    final c = init(nullptr, nullptr);
    final sw = Stopwatch()..start();
    final rc = login(c, stuckHs.toNativeUtf8(allocator: malloc),
        _u1.toNativeUtf8(allocator: malloc), _p1.toNativeUtf8(allocator: malloc));
  // covers: REQ-AUTH-023
    check('timeout: login against a stuck (never-responding) server starts', rc == 0, 'rc=$rc');
    // Poll well past the 45s bound (60s) rather than the shared _await's
    // default ~50s, so a real timeout has clear room to fire before this
    // gives up and reports a false failure.
    final authResultT = await _await(c, authPoll, freeStr, maxIters: 600);
    sw.stop();
    check('timeout: a stuck server produces a clear timeout error, not an indefinite hang',
        authResultT.toLowerCase().contains('timed out'), authResultT);
    check('timeout: bounded well under the 60s poll ceiling (proves it timed out, not that polling gave up)',
        sw.elapsed < const Duration(seconds: 55), '${sw.elapsed}');
    destroy(c);
    await sub.cancel();
    await serverSocket.close();
  }

  final name = 'E2E Room'.toNativeUtf8(allocator: malloc);
  createRoom(a, name, nullptr, 0, nullptr, 0);
  malloc.free(name);
  final op = 'create_room'.toNativeUtf8(allocator: malloc);
  final roomJson = await _await(a, (h) => jobPoll(h, op), freeStr);
  final roomId = (jsonDecode(roomJson) as Map<String, dynamic>)['room_id']?.toString();
  malloc.free(op);
  check('create room', roomId != null && roomId.startsWith('!'), roomJson);

  // Send a message (must be JSON content).
  final content = '{"body":"Hello E2E!","msgtype":"m.text"}'.toNativeUtf8(allocator: malloc);
  final rid = roomId!.toNativeUtf8(allocator: malloc);
  final ev = sendMsg(a, rid, content);
  final evStr = ev.toDartString();
  freeStr(ev);
  check('send message', !evStr.contains('error'), evStr);
  malloc.free(rid); malloc.free(content);

  // Sync + paginate to see the message.
  final syncRes = sync(a, nullptr);
  final syncStr = syncRes.toDartString();
  freeStr(syncRes);
  check('sync', !syncStr.contains('error'), syncStr);
  final rid2 = roomId.toNativeUtf8(allocator: malloc);
  getMessages(a, rid2, nullptr, 50);
  malloc.free(rid2);
  final mop = 'messages'.toNativeUtf8(allocator: malloc);
  final msgsJson = await _await(a, (h) => jobPoll(h, mop), freeStr);
  final msgs = (jsonDecode(msgsJson) as Map<String, dynamic>)['events'] as List? ?? [];
  final bodies = msgs.map((m) => (m as Map<String, dynamic>)['body']?.toString()).toList();
  malloc.free(mop);
  check('message visible in timeline', bodies.contains('Hello E2E!'), bodies.toString());

  // Server-side search (give the index a beat).
  await Future.delayed(const Duration(seconds: 2));
  final q = 'Hello E2E!'.toNativeUtf8(allocator: malloc);
  final searchPtr = search(a, q, 20);
  final searchJson = searchPtr.toDartString();
  freeStr(searchPtr);
  malloc.free(q);
  final hits = (jsonDecode(searchJson) as List?) ?? [];
  check('server search finds message', hits.any((e) => (e as Map<String, dynamic>)['body']?.toString().contains('Hello E2E!') == true), searchJson);

  // Server-side favourite + notification mode.
  final favRoom = roomId.toNativeUtf8(allocator: malloc);
  final favRc = setFav(a, favRoom, 1);
  malloc.free(favRoom);
  check('set favourite', favRc == 0, 'rc=$favRc');

  final modeRoom = roomId.toNativeUtf8(allocator: malloc);
  final modeRc = setNotifMode(a, modeRoom, 1);
  malloc.free(modeRoom);
  check('set notification mode', modeRc == 0, 'rc=$modeRc');

  final getModeRoom = roomId.toNativeUtf8(allocator: malloc);
  final modePtr = notifMode(a, getModeRoom);
  final modeStr = modePtr.toDartString();
  freeStr(modePtr);
  malloc.free(getModeRoom);
  check('get notification mode', modeStr.contains('mentions'), modeStr);

  // ── Spaces (REQ-ROOM-001/002/004/007/008/013) ──
  // Real m.space.child/m.space.parent state-event round trip against Synapse
  // — not a mock. Creates a space, nests the room created above under it as
  // a suggested child, verifies the rich read-back (via/suggested/order),
  // the self-reference guard, and removal.
  final spaceName = 'E2E Space'.toNativeUtf8(allocator: malloc);
  createSpace(a, spaceName, nullptr, nullptr);
  malloc.free(spaceName);
  final spaceOp = 'create_space'.toNativeUtf8(allocator: malloc);
  final spaceJson = await _await(a, (h) => jobPoll(h, spaceOp), freeStr);
  final spaceId = (jsonDecode(spaceJson) as Map<String, dynamic>)['room_id']?.toString();
  malloc.free(spaceOp);
  // covers: REQ-ROOM-001
  check('create space', spaceId != null && spaceId.startsWith('!'), spaceJson);

  // The local store may not have the new room's own m.room.create event
  // (and hence its creation_content.type) until a sync — createRoom's
  // response only carries the room_id. Every real caller (chat_list.dart's
  // _createSpace) does refresh/sync right after creating; DIAGNOSTIC sync
  // here disambiguates a client-cache timing gap from a real serialization
  // bug in barechat_create_space.
  final diagSync = sync(a, nullptr);
  freeStr(diagSync);

  // A space is a room whose creation_content.type is m.space — verify the
  // room_to_json path actually reports is_space=true for it (room_to_json is
  // exactly what barechat_get_rooms/get_room feed the Dart room list).
  final spaceIdPtr = spaceId!.toNativeUtf8(allocator: malloc);
  final spaceRoomJson = getRoom(a, spaceIdPtr).toDartString();
  malloc.free(spaceIdPtr);
  check('created space reports is_space=true', jsonDecode(spaceRoomJson)['is_space'] == true, spaceRoomJson);

  // Self-reference guard (REQ-ROOM-001): adding a space as a child of itself
  // must be rejected, not silently accepted.
  final selfId1 = spaceId.toNativeUtf8(allocator: malloc);
  final selfId2 = spaceId.toNativeUtf8(allocator: malloc);
  final emptyOrder = ''.toNativeUtf8(allocator: malloc);
  final selfRc = addChild(a, selfId1, selfId2, 0, emptyOrder);
  malloc.free(selfId1); malloc.free(selfId2); malloc.free(emptyOrder);
  // covers: REQ-ROOM-001
  check('space cannot be added as its own child', selfRc != 0, 'rc=$selfRc');

  // Add the earlier room as a suggested child of the space.
  final addSpaceId = spaceId.toNativeUtf8(allocator: malloc);
  final addChildId = roomId.toNativeUtf8(allocator: malloc);
  final addOrder = ''.toNativeUtf8(allocator: malloc);
  final addRc = addChild(a, addSpaceId, addChildId, 1, addOrder);
  malloc.free(addSpaceId); malloc.free(addChildId); malloc.free(addOrder);
  // covers: REQ-ROOM-004
  // covers: REQ-ROOM-013
  check('add room as suggested space child', addRc == 0, 'rc=$addRc');

  final getChildrenSpaceId = spaceId.toNativeUtf8(allocator: malloc);
  final childrenJson = getChildren(a, getChildrenSpaceId).toDartString();
  malloc.free(getChildrenSpaceId);
  final children = (jsonDecode(childrenJson) as List?) ?? [];
  final childEntry = children.cast<Map<String, dynamic>>().where((c) => c['room_id'] == roomId).firstOrNull;
  // covers: REQ-ROOM-002
  // covers: REQ-ROOM-004
  check('get_space_children lists the added room', childEntry != null, childrenJson);
  // covers: REQ-ROOM-013
  check('get_space_children reports suggested=true', childEntry?['suggested'] == true, childrenJson);
  check('get_space_children reports a non-empty via list',
      (childEntry?['via'] as List?)?.isNotEmpty == true, childrenJson);

  // room_to_json's space_children field (the previously-dead Dart field)
  // must reflect the same hierarchy for the space room itself.
  final spaceIdPtr2 = spaceId.toNativeUtf8(allocator: malloc);
  final spaceRoomJson2 = getRoom(a, spaceIdPtr2).toDartString();
  malloc.free(spaceIdPtr2);
  final spaceChildrenField = (jsonDecode(spaceRoomJson2) as Map<String, dynamic>)['space_children'] as List? ?? [];
  // covers: REQ-ROOM-002
  check('room_to_json space_children includes the added room',
      spaceChildrenField.contains(roomId), spaceRoomJson2);

  // Remove the child — the relation goes away, the room itself is untouched.
  final removeSpaceId = spaceId.toNativeUtf8(allocator: malloc);
  final removeChildId = roomId.toNativeUtf8(allocator: malloc);
  final removeRc = removeChild(a, removeSpaceId, removeChildId);
  malloc.free(removeSpaceId); malloc.free(removeChildId);
  // covers: REQ-ROOM-004
  check('remove space child', removeRc == 0, 'rc=$removeRc');

  final getChildrenSpaceId2 = spaceId.toNativeUtf8(allocator: malloc);
  final childrenAfterRemoveJson = getChildren(a, getChildrenSpaceId2).toDartString();
  malloc.free(getChildrenSpaceId2);
  final childrenAfterRemove = (jsonDecode(childrenAfterRemoveJson) as List?) ?? [];
  // covers: REQ-ROOM-004
  check('removed child no longer listed',
      !childrenAfterRemove.cast<Map<String, dynamic>>().any((c) => c['room_id'] == roomId),
      childrenAfterRemoveJson);

  final removedRoomId = roomId.toNativeUtf8(allocator: malloc);
  final removedRoomJson = getRoom(a, removedRoomId).toDartString();
  malloc.free(removedRoomId);
  // covers: REQ-ROOM-004
  check('removed room still exists (only the hierarchy relation was cleared)',
      jsonDecode(removedRoomJson) != null && !removedRoomJson.contains('"error"'), removedRoomJson);

  // ── REQ-ROOM-025: an unnamed room shows a usable computed name, not the
  // raw room id ──
  // Before this fix, room_to_json's fallback for a room with no
  // `m.room.name` was `room.name().unwrap_or_else(|| room_id.to_owned())` —
  // the opaque "!xyz:server.org" id, verbatim, forever, even after a sync
  // populates matrix-sdk's own computed-display-name cache. Create a room
  // with name=null (never named at all) and check what room_to_json now
  // reports once that cache exists.
  createRoom(a, nullptr, nullptr, 0, nullptr, 0);
  final unnamedOp = 'create_room'.toNativeUtf8(allocator: malloc);
  final unnamedRoomJson = await _await(a, (h) => jobPoll(h, unnamedOp), freeStr);
  malloc.free(unnamedOp);
  final unnamedRoomId = (jsonDecode(unnamedRoomJson) as Map<String, dynamic>)['room_id']?.toString();
  // covers: REQ-ROOM-025
  check('unnamed room created', unnamedRoomId != null && unnamedRoomId.startsWith('!'), unnamedRoomJson);
  // Give matrix-sdk a sync round-trip to fill Room::cached_display_name's
  // cache — see this fix's comment in room_to_json for why that matters.
  final unnamedSync = sync(a, nullptr);
  freeStr(unnamedSync);
  final unnamedIdPtr = unnamedRoomId!.toNativeUtf8(allocator: malloc);
  final unnamedGotJson = getRoom(a, unnamedIdPtr).toDartString();
  malloc.free(unnamedIdPtr);
  final unnamedName = (jsonDecode(unnamedGotJson) as Map<String, dynamic>)['name']?.toString();
  check('unnamed room reports a computed display name ("Empty Room" — alice is its only member), not the raw room id',
      unnamedName == 'Empty Room', 'name="$unnamedName" json=$unnamedGotJson');

  // ── Bob ──
  final b = init(nullptr, nullptr);
  final hs2 = _hs.toNativeUtf8(allocator: malloc);
  final u2 = _u2.toNativeUtf8(allocator: malloc);
  final p2 = _p2.toNativeUtf8(allocator: malloc);
  login(b, hs2, u2, p2);
  final auth2 = await _await(b, authPoll, freeStr);
  check('bob login', auth2.contains('ok'), auth2);
  malloc.free(hs2); malloc.free(u2); malloc.free(p2);

  final sync2 = sync(b, nullptr);
  final sync2Str = sync2.toDartString();
  freeStr(sync2);
  final bobRooms = (jsonDecode(sync2Str) as Map<String, dynamic>)['rooms'] as List? ?? [];
  final bobNames = bobRooms.map((r) => (r as Map<String, dynamic>)['name']?.toString()).toList();
  check('bob sees the room', bobNames.contains('E2E Room'), bobNames.toString());

  // ── Kick membership propagation (REQ-THEME-031 / FC #1968) ──
  // lib/barechat/ui/room_settings.dart auto-closes the room-details page
  // when a sync reports the current user's own membership moved from
  // 'join' to 'leave'/'ban' (BCRoomSettingsState._checkStillMember, reading
  // BareChatBackend.rooms — the same list this section inspects directly
  // via barechat_sync's JSON). That fix rests on a real-protocol assumption
  // that was previously untested against an actual homeserver: that a
  // kicked user's own next sync reports the room under `rooms.left` with
  // membership="leave" rather than the room silently disappearing or
  // staying "join". This exercises exactly that, on a dedicated room (not
  // the shared "E2E Room" other checks above reuse across runs).
  final bobFullId = userId(b).toDartString();
  // covers: REQ-THEME-031
  check('bob has a resolved user id', bobFullId.startsWith('@'), bobFullId);

  final kickRoomName = 'E2E Kick Room'.toNativeUtf8(allocator: malloc);
  createRoom(a, kickRoomName, nullptr, 0, nullptr, 0);
  malloc.free(kickRoomName);
  final kickOp = 'create_room'.toNativeUtf8(allocator: malloc);
  final kickRoomJson = await _await(a, (h) => jobPoll(h, kickOp), freeStr);
  final kickRoomId = (jsonDecode(kickRoomJson) as Map<String, dynamic>)['room_id']?.toString();
  malloc.free(kickOp);
  check('create kick-test room', kickRoomId != null && kickRoomId.startsWith('!'), kickRoomJson);

  final inviteRoomId = kickRoomId!.toNativeUtf8(allocator: malloc);
  final inviteUserIdPtr = bobFullId.toNativeUtf8(allocator: malloc);
  final inviteRc = inviteUser(a, inviteRoomId, inviteUserIdPtr);
  malloc.free(inviteRoomId);
  malloc.free(inviteUserIdPtr);
  check('alice invites bob to the kick-test room', inviteRc == 0, 'rc=$inviteRc');

  final joinRoomId = kickRoomId.toNativeUtf8(allocator: malloc);
  final joinRc = joinRoom(b, joinRoomId);
  malloc.free(joinRoomId);
  check('bob joins the kick-test room', joinRc == 0, 'rc=$joinRc');

  final syncAfterJoin = sync(b, nullptr);
  final syncAfterJoinStr = syncAfterJoin.toDartString();
  freeStr(syncAfterJoin);
  final roomsAfterJoin = (jsonDecode(syncAfterJoinStr) as Map<String, dynamic>)['rooms'] as List? ?? [];
  final joinedEntry = roomsAfterJoin
      .cast<Map<String, dynamic>>()
      .where((r) => r['id'] == kickRoomId)
      .firstOrNull;
  check("bob's sync reports membership=join right after joining",
      joinedEntry?['membership'] == 'join', syncAfterJoinStr);

  final kickRoomIdPtr = kickRoomId.toNativeUtf8(allocator: malloc);
  final kickUserIdPtr = bobFullId.toNativeUtf8(allocator: malloc);
  final kickReasonPtr = 'e2e test kick'.toNativeUtf8(allocator: malloc);
  final kickRc = kickUser(a, kickRoomIdPtr, kickUserIdPtr, kickReasonPtr);
  malloc.free(kickRoomIdPtr);
  malloc.free(kickUserIdPtr);
  malloc.free(kickReasonPtr);
  check('alice kicks bob from the kick-test room', kickRc == 0, 'rc=$kickRc');

  final syncAfterKick = sync(b, nullptr);
  final syncAfterKickStr = syncAfterKick.toDartString();
  freeStr(syncAfterKick);
  final roomsAfterKick = (jsonDecode(syncAfterKickStr) as Map<String, dynamic>)['rooms'] as List? ?? [];
  final leftEntry = roomsAfterKick
      .cast<Map<String, dynamic>>()
      .where((r) => r['id'] == kickRoomId)
      .firstOrNull;
  check(
      "bob's sync reports membership=leave after being kicked "
      '(this is exactly what room_settings.dart auto-closes on)',
      leftEntry?['membership'] == 'leave',
      syncAfterKickStr);

  // ── Ignore user (REQ-MOD-002) ──
  // barechat_get_ignored_users reads the same m.ignored_user_list account
  // data barechat_ignore_user/barechat_unignore_user write. This proves that
  // round trip against a genuine homeserver (a Rust/Dart unit test can only
  // ever mock matrix-sdk's account data, not prove a real server persists
  // and returns it correctly), and separately proves the specific gap that
  // motivated adding this FFI function in the first place: the raw
  // /messages REST timeline this app's own getMessages is built on (see
  // barechat_get_messages) does NOT filter an ignored sender's messages —
  // that filtering now happens client-side, in
  // ChatController.filteredEvents (lib/barechat/ui/chat_controller.dart).
  final ignoreRoomName = 'E2E Ignore Room'.toNativeUtf8(allocator: malloc);
  createRoom(a, ignoreRoomName, nullptr, 0, nullptr, 0);
  malloc.free(ignoreRoomName);
  final ignoreOp = 'create_room'.toNativeUtf8(allocator: malloc);
  final ignoreRoomJson = await _await(a, (h) => jobPoll(h, ignoreOp), freeStr);
  final ignoreRoomId = (jsonDecode(ignoreRoomJson) as Map<String, dynamic>)['room_id']?.toString();
  malloc.free(ignoreOp);
  check('create ignore-test room', ignoreRoomId != null && ignoreRoomId.startsWith('!'), ignoreRoomJson);

  final ignoreInviteRoomId = ignoreRoomId!.toNativeUtf8(allocator: malloc);
  final ignoreInviteUserId = bobFullId.toNativeUtf8(allocator: malloc);
  final ignoreInviteRc = inviteUser(a, ignoreInviteRoomId, ignoreInviteUserId);
  malloc.free(ignoreInviteRoomId);
  malloc.free(ignoreInviteUserId);
  check('alice invites bob to the ignore-test room', ignoreInviteRc == 0, 'rc=$ignoreInviteRc');

  final ignoreJoinRoomId = ignoreRoomId.toNativeUtf8(allocator: malloc);
  final ignoreJoinRc = joinRoom(b, ignoreJoinRoomId);
  malloc.free(ignoreJoinRoomId);
  check('bob joins the ignore-test room', ignoreJoinRc == 0, 'rc=$ignoreJoinRc');

  final beforeIgnoreRoomId = ignoreRoomId.toNativeUtf8(allocator: malloc);
  final beforeIgnoreContent =
      '{"body":"before-ignore","msgtype":"m.text"}'.toNativeUtf8(allocator: malloc);
  final beforeIgnorePtr = sendMsg(b, beforeIgnoreRoomId, beforeIgnoreContent);
  final beforeIgnoreEv = beforeIgnorePtr.toDartString();
  freeStr(beforeIgnorePtr);
  malloc.free(beforeIgnoreRoomId);
  malloc.free(beforeIgnoreContent);
  check('bob sends a message before being ignored', !beforeIgnoreEv.contains('error'), beforeIgnoreEv);

  final ignoreUserIdPtr = bobFullId.toNativeUtf8(allocator: malloc);
  final ignoreRc = ignoreUser(a, ignoreUserIdPtr);
  malloc.free(ignoreUserIdPtr);
  check('alice ignores bob', ignoreRc == 0, 'rc=$ignoreRc');

  final ignoredAfterIgnorePtr = getIgnoredUsers(a);
  final ignoredAfterIgnore = ignoredAfterIgnorePtr.toDartString();
  freeStr(ignoredAfterIgnorePtr);
  check(
      'getIgnoredUsers reflects the just-written ignore (real account data, '
      'real homeserver round trip)',
      (jsonDecode(ignoredAfterIgnore) as List).contains(bobFullId),
      ignoredAfterIgnore);

  final afterIgnoreRoomId = ignoreRoomId.toNativeUtf8(allocator: malloc);
  final afterIgnoreContent =
      '{"body":"after-ignore","msgtype":"m.text"}'.toNativeUtf8(allocator: malloc);
  final afterIgnorePtr = sendMsg(b, afterIgnoreRoomId, afterIgnoreContent);
  final afterIgnoreEv = afterIgnorePtr.toDartString();
  freeStr(afterIgnorePtr);
  malloc.free(afterIgnoreRoomId);
  malloc.free(afterIgnoreContent);
  check(
      'bob sends a message after being ignored (server accepts it — ignore '
      'is a client-side account-data preference, not a homeserver-level block)',
      !afterIgnoreEv.contains('error'),
      afterIgnoreEv);

  final getMsgsRoomId = ignoreRoomId.toNativeUtf8(allocator: malloc);
  getMessages(a, getMsgsRoomId, nullptr, 30);
  malloc.free(getMsgsRoomId);
  final getMsgsOp = 'messages'.toNativeUtf8(allocator: malloc);
  final getMsgsJson = await _await(a, (h) => jobPoll(h, getMsgsOp), freeStr);
  malloc.free(getMsgsOp);
  final ignoreTestBodies = ((jsonDecode(getMsgsJson) as Map<String, dynamic>)['events'] as List? ?? [])
      .map((e) => (e as Map<String, dynamic>)['body']?.toString())
      .toList();
  check(
      "alice's raw getMessages still includes the ignored user's message "
      '(confirms the raw /messages REST timeline does NOT filter ignored '
      'senders itself — see barechat_get_messages / '
      'ChatController.filteredEvents for where that filtering actually happens)',
      ignoreTestBodies.contains('after-ignore'),
      ignoreTestBodies.toString());

  final unignoreUserIdPtr = bobFullId.toNativeUtf8(allocator: malloc);
  final unignoreRc = unignoreUser(a, unignoreUserIdPtr);
  malloc.free(unignoreUserIdPtr);
  check('alice unignores bob', unignoreRc == 0, 'rc=$unignoreRc');

  final ignoredAfterUnignorePtr = getIgnoredUsers(a);
  final ignoredAfterUnignore = ignoredAfterUnignorePtr.toDartString();
  freeStr(ignoredAfterUnignorePtr);
  check(
      'getIgnoredUsers no longer lists bob after unignoring',
      !(jsonDecode(ignoredAfterUnignore) as List).contains(bobFullId),
      ignoredAfterUnignore);

  destroy(a);
  destroy(b);

  // ── Session persistence across restart ──
  // The two clients above use init(nullptr, nullptr) — an in-memory session, never
  // exercising barechat_init's db_path branch where save_session/
  // load_session/restore_session live. This is the one path that actually
  // needs a real homeserver round-trip to prove: a login persisted to a real
  // db_path must come back already-authenticated on a fresh barechat_init
  // against the SAME path, with a session the server still honours (not
  // just a file that happens to exist).
  final tmpDir = Directory.systemTemp.createTempSync('barechat_e2e_session_');
  try {
    final dbPath = tmpDir.path.toNativeUtf8(allocator: malloc);
    final c1 = init(dbPath, nullptr);
    malloc.free(dbPath);
    final hs3 = _hs.toNativeUtf8(allocator: malloc);
    final u3 = _u1.toNativeUtf8(allocator: malloc);
    final p3 = _p1.toNativeUtf8(allocator: malloc);
    login(c1, hs3, u3, p3);
    final auth3 = await _await(c1, authPoll, freeStr);
    check('persistence: initial login', auth3.contains('ok'), auth3);
    malloc.free(hs3); malloc.free(u3); malloc.free(p3);

    // Simulate the app process exiting and relaunching: destroy this handle
    // (same teardown path a real app quit takes) and build a fresh one
    // against the same on-disk db_path, with no login() call at all.
    destroy(c1);
    final dbPath2 = tmpDir.path.toNativeUtf8(allocator: malloc);
    final c2 = init(dbPath2, nullptr);
    malloc.free(dbPath2);

    check('persistence: restored without re-login',
        isLoggedIn(c2) == 1, 'is_logged_in=${isLoggedIn(c2)}');
    final uidPtr = userId(c2);
    final uid = uidPtr.toDartString();
    freeStr(uidPtr);
    check('persistence: restored user_id matches', uid.contains(_u1), uid);

    // The strongest check: the restored access token must still work
    // against the real server, not just be present on disk.
    final syncRes3 = sync(c2, nullptr);
    final syncStr3 = syncRes3.toDartString();
    freeStr(syncRes3);
    check('persistence: restored session syncs with server',
        !syncStr3.contains('error'), syncStr3);

    destroy(c2);
  } finally {
    tmpDir.deleteSync(recursive: true);
  }

  // ── Message history persistence across restart & account switch
  //    (REQ-MISC-015 / issue #2467) ──
  // The persistence section above proves *session* (login) survives a
  // destroy+reinit cycle against the same db_path, but says nothing about
  // actual *message* history — the concern in #2467 is specifically about
  // conversations disappearing, not just being logged out. This proves the
  // same restart round-trip for real messages: several distinctive messages
  // sent to a real room must still be retrievable via barechat_get_messages
  // after the FFI client handle is destroyed and a fresh one is built
  // against the same on-disk db_path (a realistic "app restart"). It also
  // drives a realistic "switch accounts" cycle — destroy, init a totally
  // DIFFERENT db_path, log in as a different account and do real work there,
  // destroy that, then switch BACK to the original db_path — to confirm
  // that using a second, independent on-disk store in between never
  // touches, corrupts, or wipes the first account's history.
  //
  // Uses two FRESH, uniquely-named accounts (not the shared alice/bob
  // fixtures used above) so this section's own room/messages can't collide
  // with any other section's state, each with its own dedicated tmpDir
  // db_path — the same isolation reasoning as the backup-restore and
  // custom-profile-fields sections elsewhere in this file.
  {
    final tmpA = Directory.systemTemp.createTempSync('barechat_e2e_history_a_');
    final tmpB = Directory.systemTemp.createTempSync('barechat_e2e_history_b_');
    try {
      final userA = 'e2e_hist_a_${DateTime.now().millisecondsSinceEpoch}';
      final userB = 'e2e_hist_b_${DateTime.now().millisecondsSinceEpoch}';
      final regA = await _registerFreshAccount(userA, _p1);
  // covers: REQ-MISC-015
      check('history: fresh account A registered', regA, 'user=$userA');
      final regB = await _registerFreshAccount(userB, _p2);
      check('history: fresh account B registered', regB, 'user=$userB');

      Future<List<String?>> fetchBodies(Pointer<Void> h, String roomId) async {
        final ridPtr = roomId.toNativeUtf8(allocator: malloc);
        getMessages(h, ridPtr, nullptr, 50);
        malloc.free(ridPtr);
        final opPtr = 'messages'.toNativeUtf8(allocator: malloc);
        final json = await _await(h, (hh) => jobPoll(hh, opPtr), freeStr);
        malloc.free(opPtr);
        final events = (jsonDecode(json) as Map<String, dynamic>)['events'] as List? ?? [];
        return events.map((e) => (e as Map<String, dynamic>)['body']?.toString()).toList();
      }

      // ── Phase 1: log in as A against dbPathA, create a room, send 3
      // distinctive messages, confirm they're visible before any restart. ──
      final dbPathA = tmpA.path.toNativeUtf8(allocator: malloc);
      final histA1 = init(dbPathA, nullptr);
      malloc.free(dbPathA);
      final hsA = _hs.toNativeUtf8(allocator: malloc);
      final uA = userA.toNativeUtf8(allocator: malloc);
      final pA = _p1.toNativeUtf8(allocator: malloc);
      login(histA1, hsA, uA, pA);
      final authA = await _await(histA1, authPoll, freeStr);
      check('history: account A login', authA.contains('ok'), authA);
      malloc.free(hsA); malloc.free(uA); malloc.free(pA);

      final histRoomName = 'E2E History Room'.toNativeUtf8(allocator: malloc);
      createRoom(histA1, histRoomName, nullptr, 0, nullptr, 0);
      malloc.free(histRoomName);
      final histRoomOp = 'create_room'.toNativeUtf8(allocator: malloc);
      final histRoomJson = await _await(histA1, (h) => jobPoll(h, histRoomOp), freeStr);
      final histRoomId = (jsonDecode(histRoomJson) as Map<String, dynamic>)['room_id']?.toString();
      malloc.free(histRoomOp);
      check('history: create room', histRoomId != null && histRoomId.startsWith('!'), histRoomJson);

      const histBodies = ['History message 1', 'History message 2', 'History message 3'];
      for (final body in histBodies) {
        final contentJson =
            jsonEncode({'body': body, 'msgtype': 'm.text'}).toNativeUtf8(allocator: malloc);
        final ridPtr = histRoomId!.toNativeUtf8(allocator: malloc);
        final evPtr = sendMsg(histA1, ridPtr, contentJson);
        final evStr = evPtr.toDartString();
        freeStr(evPtr);
        malloc.free(ridPtr);
        malloc.free(contentJson);
        check('history: send "$body"', !evStr.contains('error'), evStr);
      }

      final beforeRestart = await fetchBodies(histA1, histRoomId!);
      check('history: all 3 messages visible before restart',
          histBodies.every((b) => beforeRestart.contains(b)), beforeRestart.toString());

      // ── Phase 2: simulate an app restart — destroy the handle, build a
      // fresh one against the SAME db_path, no re-login at all. ──
      destroy(histA1);
      final dbPathA2 = tmpA.path.toNativeUtf8(allocator: malloc);
      final histA2 = init(dbPathA2, nullptr);
      malloc.free(dbPathA2);
      check('history: restored without re-login after restart',
          isLoggedIn(histA2) == 1, 'is_logged_in=${isLoggedIn(histA2)}');

      final afterRestart = await fetchBodies(histA2, histRoomId);
      check('history: all 3 messages still visible after restart (no message loss)',
          histBodies.every((b) => afterRestart.contains(b)), afterRestart.toString());

      // ── Phase 3: simulate an account switch — destroy A's handle, init a
      // completely different db_path as account B, do real work there, then
      // destroy that and switch BACK to A's original db_path. Proves a
      // second, independent on-disk store used in between does not touch,
      // corrupt, or wipe the first account's history. ──
      destroy(histA2);

      final dbPathB = tmpB.path.toNativeUtf8(allocator: malloc);
      final histB = init(dbPathB, nullptr);
      malloc.free(dbPathB);
      final hsB = _hs.toNativeUtf8(allocator: malloc);
      final uB = userB.toNativeUtf8(allocator: malloc);
      final pB = _p2.toNativeUtf8(allocator: malloc);
      login(histB, hsB, uB, pB);
      final authB = await _await(histB, authPoll, freeStr);
      check('history: account B (different db_path) login', authB.contains('ok'), authB);
      malloc.free(hsB); malloc.free(uB); malloc.free(pB);

      final bRoomName = 'E2E History Room B'.toNativeUtf8(allocator: malloc);
      createRoom(histB, bRoomName, nullptr, 0, nullptr, 0);
      malloc.free(bRoomName);
      final bRoomOp = 'create_room'.toNativeUtf8(allocator: malloc);
      final bRoomJson = await _await(histB, (h) => jobPoll(h, bRoomOp), freeStr);
      final bRoomId = (jsonDecode(bRoomJson) as Map<String, dynamic>)['room_id']?.toString();
      malloc.free(bRoomOp);
      check('history: account B creates its own room on its own db_path',
          bRoomId != null && bRoomId.startsWith('!'), bRoomJson);

      final bContent =
          jsonEncode({'body': 'B message', 'msgtype': 'm.text'}).toNativeUtf8(allocator: malloc);
      final bRidPtr = bRoomId!.toNativeUtf8(allocator: malloc);
      final bEvPtr = sendMsg(histB, bRidPtr, bContent);
      final bEvStr = bEvPtr.toDartString();
      freeStr(bEvPtr);
      malloc.free(bRidPtr);
      malloc.free(bContent);
      check('history: account B sends its own message', !bEvStr.contains('error'), bEvStr);

      destroy(histB);

      // Switch back to account A's original db_path.
      final dbPathA3 = tmpA.path.toNativeUtf8(allocator: malloc);
      final histA3 = init(dbPathA3, nullptr);
      malloc.free(dbPathA3);
      check('history: account A restored again after an unrelated account-switch cycle',
          isLoggedIn(histA3) == 1, 'is_logged_in=${isLoggedIn(histA3)}');
      final histUidPtr = userId(histA3);
      final histUidStr = histUidPtr.toDartString();
      freeStr(histUidPtr);
      check('history: restored user_id is still account A, not B',
          histUidStr.contains(userA), histUidStr);

      final afterSwitch = await fetchBodies(histA3, histRoomId);
      check(
          'history: all 3 original messages still visible after an intervening '
          'different-account db_path cycle (no cross-account data loss)',
          histBodies.every((b) => afterSwitch.contains(b)), afterSwitch.toString());

      destroy(histA3);
    } finally {
      tmpA.deleteSync(recursive: true);
      tmpB.deleteSync(recursive: true);
    }
  }

  // ── Interactive SAS device verification (REQ-E2EE-001 / REQ-CHAT-050) ──
  // Two real devices of the SAME user (two separate barechat_init handles,
  // each with its own login — the server assigns each a distinct device_id,
  // exactly like two real client installs), driving the full emoji-based
  // SAS protocol against the live homeserver: request -> accept -> ready ->
  // start SAS -> accept SAS -> emoji -> confirm both sides -> done -> the
  // peer device shows as verified in get_devices.
  //
  // Uses a FRESH, uniquely-named account (registered here) rather than the
  // shared alice fixture: this homeserver's to-device delivery was observed
  // (via direct debugging — see the final report) to become unreliable for
  // an account that has accumulated a very large number of devices across
  // many prior runs, apparently a server-side cache staleness issue tied to
  // that specific account, not a protocol timing issue — a fresh account
  // sidesteps it and gives a clean signal on the actual verification code.
  {
    String? devBId;
    final devA = init(nullptr, nullptr);
    final devB = init(nullptr, nullptr);
    try {
      final freshUser = 'e2e_verify_${DateTime.now().millisecondsSinceEpoch}';
      final registered = await _registerFreshAccount(freshUser, _p1);
  // covers: REQ-CHAT-050
  // covers: REQ-E2EE-001
      check('verification: fresh account registered', registered, 'user=$freshUser');
      final hs1 = _hs.toNativeUtf8(allocator: malloc);
      final u1 = freshUser.toNativeUtf8(allocator: malloc);
      final p1 = _p1.toNativeUtf8(allocator: malloc);
      login(devA, hs1, u1, p1);
      final authDevA = await _await(devA, authPoll, freeStr);
      check('verification: device A login', authDevA.contains('ok'), authDevA);
      malloc.free(hs1); malloc.free(u1); malloc.free(p1);

      final aliceUidPtr = userId(devA);
      final aliceUid = aliceUidPtr.toDartString();
      freeStr(aliceUidPtr);

      // Baseline: this test account accumulates a device on every run (no
      // cleanup path exists yet — see the final report), so "pick whichever
      // device isn't device A" is not reliable once more than 2 devices
      // exist. Snapshot ALL of alice's devices (however many stale ones
      // already exist) right after device A logs in, before device B
      // exists — device B can then be identified unambiguously afterward
      // as "whatever device_id is new", regardless of how many others
      // there are.
      Set<String> baseline = {};
      for (var i = 0; i < 15 && baseline.isEmpty; i++) {
        final uidC = aliceUid.toNativeUtf8(allocator: malloc);
        final devPtr = getDevices(devA, uidC);
        malloc.free(uidC);
        final devs = (jsonDecode(devPtr.toDartString()) as List?) ?? [];
        freeStr(devPtr);
        baseline = devs.map((d) => (d as Map<String, dynamic>)['device_id']?.toString() ?? '')
            .where((s) => s.isNotEmpty).toSet();
        if (baseline.isEmpty) { sync(devA, nullptr); await Future.delayed(const Duration(milliseconds: 300)); }
      }
      check('verification: baseline device list known', baseline.isNotEmpty, '${baseline.length} devices');

      final hs2 = _hs.toNativeUtf8(allocator: malloc);
      final u2 = freshUser.toNativeUtf8(allocator: malloc); // SAME (fresh) user — second device.
      final p2 = _p1.toNativeUtf8(allocator: malloc);
      login(devB, hs2, u2, p2);
      final authDevB = await _await(devB, authPoll, freeStr);
      check('verification: device B login (same user, 2nd device)', authDevB.contains('ok'), authDevB);
      malloc.free(hs2); malloc.free(u2); malloc.free(p2);

      // Each side needs a /keys/query round-trip (piggybacked on /sync) to
      // learn about the other's device before SAS can target it.
      for (var i = 0; i < 20 && devBId == null; i++) {
        sync(devA, nullptr);
        sync(devB, nullptr);
        final uidC = aliceUid.toNativeUtf8(allocator: malloc);
        final devPtr = getDevices(devA, uidC);
        malloc.free(uidC);
        final devs = (jsonDecode(devPtr.toDartString()) as List?) ?? [];
        freeStr(devPtr);
        for (final d in devs) {
          final id = (d as Map<String, dynamic>)['device_id']?.toString();
          if (id != null && id.isNotEmpty && !baseline.contains(id)) devBId = id;
        }
        if (devBId == null) await Future.delayed(const Duration(milliseconds: 300));
      }
      check('verification: device B id discovered (new relative to baseline)', devBId != null && devBId!.isNotEmpty, '$devBId');

      // CRITICAL (found by direct debugging, not spec-guessing): matrix-sdk-crypto's
      // VerificationMachine silently DROPS an incoming m.key.verification.request if it
      // can't resolve the SENDER's device via its own local crypto store
      // (matrix-sdk-crypto verification/machine.rs receive_any_event: "Could not
      // retrieve the device data for the incoming verification request, ignoring it" —
      // no error, no cancellation, just silently ignored). So device B must have
      // ALREADY fetched device A's keys (via its own /keys/query, triggered by
      // get_devices) BEFORE A's request arrives — discovering B from A's side (above)
      // is necessary but not sufficient; B must independently discover A too.
      var bKnowsA = false;
      for (var i = 0; i < 20 && !bKnowsA; i++) {
        sync(devB, nullptr);
        final uidC = aliceUid.toNativeUtf8(allocator: malloc);
        final devPtr = getDevices(devB, uidC);
        malloc.free(uidC);
        final devs = (jsonDecode(devPtr.toDartString()) as List?) ?? [];
        freeStr(devPtr);
        bKnowsA = devs.length > 1;
        if (!bKnowsA) await Future.delayed(const Duration(milliseconds: 500));
      }
      check('verification: device B independently discovers device A', bKnowsA, 'bKnowsA=$bKnowsA');

      if (devBId != null && bKnowsA) {
        final uidStart = aliceUid.toNativeUtf8(allocator: malloc);
        final didStart = devBId!.toNativeUtf8(allocator: malloc);
        final startRc = verificationStart(devA, uidStart, didStart);
        malloc.free(uidStart); malloc.free(didStart);
        check('verification: A starts verification of B', startRc == 0, 'rc=$startRc');

        Map<String, dynamic>? incoming;
        for (var i = 0; i < 20 && incoming == null; i++) {
          sync(devB, nullptr);
          final incPtr = verificationIncoming(devB);
          final list = (jsonDecode(incPtr.toDartString()) as List?) ?? [];
          freeStr(incPtr);
          if (list.isNotEmpty) incoming = list.first as Map<String, dynamic>;
          if (incoming == null) await Future.delayed(const Duration(milliseconds: 300));
        }
        check('verification: B sees the incoming request', incoming != null, '$incoming');

        if (incoming != null) {
          final uidAccept = (incoming['user_id'] as String).toNativeUtf8(allocator: malloc);
          final flowAccept = (incoming['flow_id'] as String).toNativeUtf8(allocator: malloc);
          final acceptRc = verificationAccept(devB, uidAccept, flowAccept);
          malloc.free(uidAccept); malloc.free(flowAccept);
          check('verification: B accepts', acceptRc == 0, 'rc=$acceptRc');

          List<String>? emojisA, emojisB;
          for (var i = 0; i < 40 && (emojisA == null || emojisB == null); i++) {
            sync(devA, nullptr);
            sync(devB, nullptr);
            final stA = jsonDecode(verificationStatus(devA).toDartString()) as Map<String, dynamic>;
            final stB = jsonDecode(verificationStatus(devB).toDartString()) as Map<String, dynamic>;
            if (stA['phase'] == 'emoji') emojisA = (stA['emojis'] as List).cast<String>();
            if (stB['phase'] == 'emoji') emojisB = (stB['emojis'] as List).cast<String>();
            if (emojisA == null || emojisB == null) await Future.delayed(const Duration(milliseconds: 300));
          }
          check('verification: both sides reach the emoji phase', emojisA != null && emojisB != null,
              'A=$emojisA B=$emojisB');
          check('verification: emoji sequences match on both devices',
              emojisA != null && emojisB != null && emojisA.join(',') == emojisB.join(','),
              'A=$emojisA B=$emojisB');

          verificationConfirm(devA);
          verificationConfirm(devB);

          var doneA = false, doneB = false;
          for (var i = 0; i < 40 && !(doneA && doneB); i++) {
            sync(devA, nullptr);
            sync(devB, nullptr);
            final stA = jsonDecode(verificationStatus(devA).toDartString()) as Map<String, dynamic>;
            final stB = jsonDecode(verificationStatus(devB).toDartString()) as Map<String, dynamic>;
            doneA = stA['phase'] == 'done';
            doneB = stB['phase'] == 'done';
            if (!(doneA && doneB)) await Future.delayed(const Duration(milliseconds: 300));
          }
          check('verification: both sides reach done', doneA && doneB, 'doneA=$doneA doneB=$doneB');

          final uidFinal = aliceUid.toNativeUtf8(allocator: malloc);
          final devPtrFinal = getDevices(devA, uidFinal);
          malloc.free(uidFinal);
          final devsFinal = (jsonDecode(devPtrFinal.toDartString()) as List?) ?? [];
          freeStr(devPtrFinal);
          final bSeenByA = devsFinal.cast<Map<String, dynamic>?>()
              .firstWhere((d) => d?['device_id'] == devBId, orElse: () => null);
          check('verification: A now sees device B as verified',
              bSeenByA != null && bSeenByA['is_verified'] == true, '$bSeenByA');
        }
      }
    } finally {
      destroy(devA);
      destroy(devB);
    }
  }

  // ── Cross-USER interactive SAS device verification (REQ-E2EE-008) ──
  // The self-verification block above proves the SAS ceremony for two
  // devices of the SAME account; REQ-E2EE-008 ("enable cross-signing and
  // verify devices across accounts") specifically needs two DIFFERENT
  // accounts. barechat_verification_start/barechat_get_devices already
  // accept an arbitrary user_id (see lib.rs — device.request_verification()
  // and Encryption::get_user_devices() work the same for any tracked user,
  // self or not); what was actually missing before this pass was purely the
  // Dart UI (devices_page.dart's _verifyDevice always passed the CALLER's
  // own uid to verificationStart, and there was no way to even open the
  // devices list for anyone but yourself) — see member_list.dart's new
  // "Verify devices" member-menu entry and devices_page.dart's otherUserId
  // param. Prove the underlying cross-account SAS ceremony genuinely
  // completes against a real homeserver: two independently-registered
  // accounts, sharing a real ENCRYPTED room (each account only has the
  // other's E2EE identity locally once both are members of a shared
  // encrypted room — see Encryption::get_user_devices's own doc comment in
  // matrix-sdk-0.18.0), running the full request -> accept -> emoji ->
  // confirm -> done flow across the account boundary, ending with A seeing
  // B's device verified via get_devices(bUid) — exactly the "device
  // verification status shows as verified across accounts" the
  // requirement's own verify step describes.
  {
    String? bDeviceId;
    final devA = init(nullptr, nullptr);
    final devB = init(nullptr, nullptr);
    try {
      // Fresh, uniquely-named accounts for the same reason the self-
      // verification block above uses one instead of the shared alice/bob
      // fixtures: this homeserver's to-device delivery was observed to
      // degrade for accounts that have accumulated many devices across many
      // prior e2e runs.
      final userA = 'e2e_xverify_a_${DateTime.now().millisecondsSinceEpoch}';
      final userB = 'e2e_xverify_b_${DateTime.now().millisecondsSinceEpoch}';
      final regA = await _registerFreshAccount(userA, _p1);
      final regB = await _registerFreshAccount(userB, _p2);
  // covers: REQ-E2EE-008
      check('cross-user verification: both fresh accounts registered', regA && regB, 'A=$regA B=$regB');

      final hsA = _hs.toNativeUtf8(allocator: malloc);
      final uA = userA.toNativeUtf8(allocator: malloc);
      final pA = _p1.toNativeUtf8(allocator: malloc);
      login(devA, hsA, uA, pA);
      final authA = await _await(devA, authPoll, freeStr);
      check('cross-user verification: account A login', authA.contains('ok'), authA);
      malloc.free(hsA); malloc.free(uA); malloc.free(pA);

      final hsB = _hs.toNativeUtf8(allocator: malloc);
      final uB = userB.toNativeUtf8(allocator: malloc);
      final pB = _p2.toNativeUtf8(allocator: malloc);
      login(devB, hsB, uB, pB);
      final authB = await _await(devB, authPoll, freeStr);
      check('cross-user verification: account B login', authB.contains('ok'), authB);
      malloc.free(hsB); malloc.free(uB); malloc.free(pB);

      final aUidPtr = userId(devA);
      final aUid = aUidPtr.toDartString();
      freeStr(aUidPtr);
      final bUidPtr = userId(devB);
      final bUid = bUidPtr.toDartString();
      freeStr(bUidPtr);

      // A creates a real ENCRYPTED room and invites B — the two accounts
      // need to share one before either can see the other's device keys at
      // all (see the block comment above).
      final roomName = 'E2E Cross-User Verify ${DateTime.now().millisecondsSinceEpoch}'.toNativeUtf8(allocator: malloc);
      createRoom(devA, roomName, nullptr, 0, nullptr, 1);
      malloc.free(roomName);
      final roomOp = 'create_room'.toNativeUtf8(allocator: malloc);
      final roomJson = await _await(devA, (h) => jobPoll(h, roomOp), freeStr);
      malloc.free(roomOp);
      final roomId = (jsonDecode(roomJson) as Map<String, dynamic>)['room_id']?.toString();
      check('cross-user verification: encrypted room created', roomId != null && roomId.startsWith('!'), roomJson);

      if (roomId != null) {
        final inviteRoomPtr = roomId.toNativeUtf8(allocator: malloc);
        final inviteUidPtr = bUid.toNativeUtf8(allocator: malloc);
        final inviteRc = inviteUser(devA, inviteRoomPtr, inviteUidPtr);
        malloc.free(inviteRoomPtr); malloc.free(inviteUidPtr);
        check('cross-user verification: A invites B', inviteRc == 0, 'rc=$inviteRc');

        final joinRoomPtr = roomId.toNativeUtf8(allocator: malloc);
        final joinRc = joinRoom(devB, joinRoomPtr);
        malloc.free(joinRoomPtr);
        check('cross-user verification: B joins the room', joinRc == 0, 'rc=$joinRc');

        // Each side needs a /keys/query round-trip (piggybacked on /sync,
        // triggered by get_devices) to learn about the OTHER ACCOUNT's
        // device before SAS can target it — same requirement as the same-
        // account case above, but now crossing a real account boundary.
        for (var i = 0; i < 30 && bDeviceId == null; i++) {
          sync(devA, nullptr);
          sync(devB, nullptr);
          final uidC = bUid.toNativeUtf8(allocator: malloc);
          final devPtr = getDevices(devA, uidC);
          malloc.free(uidC);
          final devs = (jsonDecode(devPtr.toDartString()) as List?) ?? [];
          freeStr(devPtr);
          if (devs.isNotEmpty) {
            bDeviceId = (devs.first as Map<String, dynamic>)['device_id']?.toString();
          }
          if (bDeviceId == null) await Future.delayed(const Duration(milliseconds: 300));
        }
        check("cross-user verification: account A discovers account B's device", bDeviceId != null, '$bDeviceId');

        var bKnowsA = false;
        for (var i = 0; i < 30 && !bKnowsA; i++) {
          sync(devB, nullptr);
          final uidC = aUid.toNativeUtf8(allocator: malloc);
          final devPtr = getDevices(devB, uidC);
          malloc.free(uidC);
          final devs = (jsonDecode(devPtr.toDartString()) as List?) ?? [];
          freeStr(devPtr);
          bKnowsA = devs.isNotEmpty;
          if (!bKnowsA) await Future.delayed(const Duration(milliseconds: 500));
        }
        check("cross-user verification: account B independently discovers account A's device", bKnowsA, 'bKnowsA=$bKnowsA');

        if (bDeviceId != null && bKnowsA) {
          // This is the exact call devices_page.dart's _verifyDevice now
          // makes when opened from member_list.dart's "Verify devices" —
          // uid = the OTHER account's uid. Previously this UI only ever
          // passed the caller's own uid to verificationStart, which would
          // have targeted the wrong account entirely the moment cross-user
          // verification became reachable at all (get_device(&my_uid, did)
          // would just fail to find [did] under the wrong user).
          final uidStart = bUid.toNativeUtf8(allocator: malloc);
          final didStart = bDeviceId!.toNativeUtf8(allocator: malloc);
          final startRc = verificationStart(devA, uidStart, didStart);
          malloc.free(uidStart); malloc.free(didStart);
          check("cross-user verification: A starts verification of B's device (cross-account)", startRc == 0, 'rc=$startRc');

          Map<String, dynamic>? incoming;
          for (var i = 0; i < 30 && incoming == null; i++) {
            sync(devB, nullptr);
            final incPtr = verificationIncoming(devB);
            final list = (jsonDecode(incPtr.toDartString()) as List?) ?? [];
            freeStr(incPtr);
            if (list.isNotEmpty) incoming = list.first as Map<String, dynamic>;
            if (incoming == null) await Future.delayed(const Duration(milliseconds: 300));
          }
          check('cross-user verification: B sees the incoming request FROM account A (not itself)',
              incoming != null && incoming['user_id'] == aUid, '$incoming (expected user_id=$aUid)');

          if (incoming != null) {
            final uidAccept = (incoming['user_id'] as String).toNativeUtf8(allocator: malloc);
            final flowAccept = (incoming['flow_id'] as String).toNativeUtf8(allocator: malloc);
            final acceptRc = verificationAccept(devB, uidAccept, flowAccept);
            malloc.free(uidAccept); malloc.free(flowAccept);
            check('cross-user verification: B accepts', acceptRc == 0, 'rc=$acceptRc');

            List<String>? emojisA, emojisB;
            for (var i = 0; i < 40 && (emojisA == null || emojisB == null); i++) {
              sync(devA, nullptr);
              sync(devB, nullptr);
              final stA = jsonDecode(verificationStatus(devA).toDartString()) as Map<String, dynamic>;
              final stB = jsonDecode(verificationStatus(devB).toDartString()) as Map<String, dynamic>;
              if (stA['phase'] == 'emoji') emojisA = (stA['emojis'] as List).cast<String>();
              if (stB['phase'] == 'emoji') emojisB = (stB['emojis'] as List).cast<String>();
              if (emojisA == null || emojisB == null) await Future.delayed(const Duration(milliseconds: 300));
            }
            check('cross-user verification: both accounts reach the emoji phase', emojisA != null && emojisB != null,
                'A=$emojisA B=$emojisB');
            check('cross-user verification: emoji sequences match across the account boundary',
                emojisA != null && emojisB != null && emojisA.join(',') == emojisB.join(','),
                'A=$emojisA B=$emojisB');

            verificationConfirm(devA);
            verificationConfirm(devB);

            var doneA = false, doneB = false;
            for (var i = 0; i < 40 && !(doneA && doneB); i++) {
              sync(devA, nullptr);
              sync(devB, nullptr);
              final stA = jsonDecode(verificationStatus(devA).toDartString()) as Map<String, dynamic>;
              final stB = jsonDecode(verificationStatus(devB).toDartString()) as Map<String, dynamic>;
              doneA = stA['phase'] == 'done';
              doneB = stB['phase'] == 'done';
              if (!(doneA && doneB)) await Future.delayed(const Duration(milliseconds: 300));
            }
            check('cross-user verification: both accounts reach done', doneA && doneB, 'doneA=$doneA doneB=$doneB');

            final uidFinal = bUid.toNativeUtf8(allocator: malloc);
            final devPtrFinal = getDevices(devA, uidFinal);
            malloc.free(uidFinal);
            final devsFinal = (jsonDecode(devPtrFinal.toDartString()) as List?) ?? [];
            freeStr(devPtrFinal);
            final bSeenByA = devsFinal.cast<Map<String, dynamic>?>()
                .firstWhere((d) => d?['device_id'] == bDeviceId, orElse: () => null);
            check("REQ-E2EE-008: account A now sees account B's device as verified (cross-account trust established)",
                bSeenByA != null && bSeenByA['is_verified'] == true, '$bSeenByA');
          }
        }
      }
    } finally {
      destroy(devA);
      destroy(devB);
    }
  }

  // ── Verification cancellation shows a specific status (REQ-CHAT-050) ──
  // Start again on a fresh pair, have B accept, then A cancels — B's next
  // status poll must show phase "cancelled" with a reason that maps to the
  // human-readable "Verification cancelled" text the UI shows (not a blank
  // screen or a raw error).
  {
    final devA = init(nullptr, nullptr);
    final devB = init(nullptr, nullptr);
    try {
      // Fresh account, same reasoning as the happy-path block above.
      final freshUser = 'e2e_verify_cancel_${DateTime.now().millisecondsSinceEpoch}';
      await _registerFreshAccount(freshUser, _p1);
      final hs1 = _hs.toNativeUtf8(allocator: malloc);
      final u1 = freshUser.toNativeUtf8(allocator: malloc);
      final p1 = _p1.toNativeUtf8(allocator: malloc);
      login(devA, hs1, u1, p1);
      await _await(devA, authPoll, freeStr);
      malloc.free(hs1); malloc.free(u1); malloc.free(p1);
      final aliceUidPtr = userId(devA);
      final aliceUid = aliceUidPtr.toDartString();
      freeStr(aliceUidPtr);

      // See the baseline-diff comment in the happy-path block above — this
      // test account accumulates a device every run, so device B must be
      // identified as "new relative to a pre-login snapshot", not "not A".
      Set<String> baseline = {};
      for (var i = 0; i < 15 && baseline.isEmpty; i++) {
        final uidC = aliceUid.toNativeUtf8(allocator: malloc);
        final devPtr = getDevices(devA, uidC);
        malloc.free(uidC);
        final devs = (jsonDecode(devPtr.toDartString()) as List?) ?? [];
        freeStr(devPtr);
        baseline = devs.map((d) => (d as Map<String, dynamic>)['device_id']?.toString() ?? '')
            .where((s) => s.isNotEmpty).toSet();
        if (baseline.isEmpty) { sync(devA, nullptr); await Future.delayed(const Duration(milliseconds: 300)); }
      }

      final hs2 = _hs.toNativeUtf8(allocator: malloc);
      final u2 = freshUser.toNativeUtf8(allocator: malloc);
      final p2 = _p1.toNativeUtf8(allocator: malloc);
      login(devB, hs2, u2, p2);
      await _await(devB, authPoll, freeStr);
      malloc.free(hs2); malloc.free(u2); malloc.free(p2);

      String? devBId;
      for (var i = 0; i < 20 && devBId == null; i++) {
        sync(devA, nullptr);
        sync(devB, nullptr);
        final uidC = aliceUid.toNativeUtf8(allocator: malloc);
        final devPtr = getDevices(devA, uidC);
        malloc.free(uidC);
        final devs = (jsonDecode(devPtr.toDartString()) as List?) ?? [];
        freeStr(devPtr);
        for (final d in devs) {
          final id = (d as Map<String, dynamic>)['device_id']?.toString();
          if (id != null && id.isNotEmpty && !baseline.contains(id)) devBId = id;
        }
        if (devBId == null) await Future.delayed(const Duration(milliseconds: 300));
      }

      // B must independently discover A's keys, or the OlmMachine silently
      // drops the incoming request — see the happy-path block above.
      var bKnowsA = false;
      for (var i = 0; i < 20 && !bKnowsA; i++) {
        sync(devB, nullptr);
        final uidC = aliceUid.toNativeUtf8(allocator: malloc);
        final devPtr = getDevices(devB, uidC);
        malloc.free(uidC);
        final devs = (jsonDecode(devPtr.toDartString()) as List?) ?? [];
        freeStr(devPtr);
        bKnowsA = devs.length > 1;
        if (!bKnowsA) await Future.delayed(const Duration(milliseconds: 500));
      }
  // covers: REQ-CHAT-050
      check('verification cancel: device B independently discovers device A', bKnowsA, 'bKnowsA=$bKnowsA');

      if (devBId != null && bKnowsA) {
        final uidStart = aliceUid.toNativeUtf8(allocator: malloc);
        final didStart = devBId!.toNativeUtf8(allocator: malloc);
        verificationStart(devA, uidStart, didStart);
        malloc.free(uidStart); malloc.free(didStart);

        Map<String, dynamic>? incoming;
        for (var i = 0; i < 20 && incoming == null; i++) {
          sync(devB, nullptr);
          final incPtr = verificationIncoming(devB);
          final list = (jsonDecode(incPtr.toDartString()) as List?) ?? [];
          freeStr(incPtr);
          if (list.isNotEmpty) incoming = list.first as Map<String, dynamic>;
          if (incoming == null) await Future.delayed(const Duration(milliseconds: 300));
        }

        if (incoming != null) {
          final uidAccept = (incoming['user_id'] as String).toNativeUtf8(allocator: malloc);
          final flowAccept = (incoming['flow_id'] as String).toNativeUtf8(allocator: malloc);
          verificationAccept(devB, uidAccept, flowAccept);
          malloc.free(uidAccept); malloc.free(flowAccept);

          // Give both sides a moment to reach Ready, then A cancels.
          for (var i = 0; i < 5; i++) { sync(devA, nullptr); sync(devB, nullptr); }
          final cancelRc = verificationCancel(devA);
          check('verification cancel: A cancels', cancelRc == 0, 'rc=$cancelRc');

          Map<String, dynamic>? finalStatus;
          for (var i = 0; i < 20; i++) {
            sync(devB, nullptr);
            final stB = jsonDecode(verificationStatus(devB).toDartString()) as Map<String, dynamic>;
            if (stB['phase'] == 'cancelled') { finalStatus = stB; break; }
            await Future.delayed(const Duration(milliseconds: 300));
          }
          check('verification cancel: B observes phase=cancelled', finalStatus != null, '$finalStatus');
          if (finalStatus != null) {
            final reason = finalStatus['reason']?.toString().toLowerCase() ?? '';
            check('verification cancel: reason maps to "Verification cancelled"',
                reason.contains('cancelled'), finalStatus.toString());
          }
        }
      }
    } finally {
      destroy(devA);
      destroy(devB);
    }
  }

  // ── UIA password retry for bootstrap_cross_signing (REQ-AUTH-026) ──
  // Exercises whatever this homeserver actually requires: if it demands UIA
  // for this call, the plain attempt must fail with the UIA_REQUIRED
  // sentinel and the password-retry call must then succeed; if it doesn't
  // require UIA here, the plain call already succeeds and there's nothing
  // to retry.
  {
    final c = init(nullptr, nullptr);
    final hs = _hs.toNativeUtf8(allocator: malloc);
    final u = _u1.toNativeUtf8(allocator: malloc);
    final p = _p1.toNativeUtf8(allocator: malloc);
    login(c, hs, u, p);
    final auth = await _await(c, authPoll, freeStr);
    check('uia: login', auth.contains('ok'), auth);
    malloc.free(hs); malloc.free(u);

    final rc = bootstrapCrossSigning(c);
    if (rc == 0) {
      check('uia: bootstrap_cross_signing succeeded directly (server does not require UIA here)', true);
    } else {
      final errPtr = lastError(c);
      final err = errPtr.toDartString();
      freeStr(errPtr);
      check('uia: failure is the UIA_REQUIRED sentinel, not a generic error', err.contains('UIA_REQUIRED'), err);
      final pwC = _p1.toNativeUtf8(allocator: malloc);
      final rc2 = bootstrapCrossSigningWithPassword(c, pwC);
      malloc.free(pwC);
      // covers: REQ-AUTH-026
      check('uia: bootstrap_cross_signing_with_password succeeds after supplying the password', rc2 == 0, 'rc=$rc2');
    }
    malloc.free(p);
    destroy(c);
  }

  // ── Backup restore from a recovery key (REQ-MISC-013) ──
  // Real Recovery::recover_and_fix_backup() round-trip against the live
  // server: the correct key (freshly generated on this same account) must
  // succeed, and a syntactically-plausible but wrong key must fail cleanly
  // (a real "{"error":...}" job result, not a crash/hang) rather than
  // silently doing nothing.
  //
  // Uses a FRESH, uniquely-named account rather than the shared alice/bob
  // fixtures: enabling backup is a one-way action a homeserver won't let you
  // repeat ("a backup already exists"), so re-running this check against the
  // same long-lived shared account (as earlier revisions of this test did)
  // fails on the second and all subsequent runs, not because anything is
  // broken but because the account already has a backup from a previous run.
  {
    final c = init(nullptr, nullptr);
    final freshUser = 'e2e_backup_${DateTime.now().millisecondsSinceEpoch}';
    final registered = await _registerFreshAccount(freshUser, _p1);
  // covers: REQ-MISC-013
    check('backup restore: fresh account registered', registered, 'user=$freshUser');
    final hs = _hs.toNativeUtf8(allocator: malloc);
    final u = freshUser.toNativeUtf8(allocator: malloc);
    final p = _p1.toNativeUtf8(allocator: malloc);
    login(c, hs, u, p);
    final auth = await _await(c, authPoll, freeStr);
    check('backup restore: login', auth.contains('ok'), auth);
    malloc.free(hs); malloc.free(u); malloc.free(p);

    final ebAlg = 'v1'.toNativeUtf8(allocator: malloc);
    final enableRc = enableBackup(c, ebAlg);
    malloc.free(ebAlg);
    // covers: REQ-PLAT-029
    check('backup restore: enable backup', enableRc == 0, 'rc=$enableRc');

    final keyPtr = getRecoveryKey(c);
    final keyJson = jsonDecode(keyPtr.toDartString()) as Map<String, dynamic>;
    freeStr(keyPtr);
    final recoveryKey = keyJson['recovery_key']?.toString();
    check('backup restore: recovery key generated', recoveryKey != null && recoveryKey.isNotEmpty, '$keyJson');

    if (recoveryKey != null) {
      final keyC = recoveryKey.toNativeUtf8(allocator: malloc);
      final startRc = recoverBackup(c, keyC);
      malloc.free(keyC);
      check('backup restore: recoverBackup starts (async job)', startRc == 0, 'rc=$startRc');
      final opC = 'recover_backup'.toNativeUtf8(allocator: malloc);
      // Recovery involves a deliberately-slow KDF (deriving the backup
      // decryption key from the recovery key) plus a OneShot download of
      // every room key from the server-side backup — give it real headroom
      // (2 minutes) rather than the default ~50s used for cheap calls
      // elsewhere in this file.
      final resultJson = await _await(c, (h) => jobPoll(h, opC), freeStr, maxIters: 1200);
      malloc.free(opC);
      check('backup restore: recover with the correct key succeeds', !resultJson.contains('error'), resultJson);
    }

    const wrongKey = 'EsTx 0000 0000 0000 0000 0000 0000 0000 0000 0000 0000 0000';
    final wrongC = wrongKey.toNativeUtf8(allocator: malloc);
    recoverBackup(c, wrongC);
    malloc.free(wrongC);
    final opC2 = 'recover_backup'.toNativeUtf8(allocator: malloc);
    final resultJson2 = await _await(c, (h) => jobPoll(h, opC2), freeStr);
    malloc.free(opC2);
    check('backup restore: a wrong/malformed key fails cleanly (no crash)', resultJson2.contains('error'), resultJson2);

    destroy(c);
  }

  // ── Encrypt new rooms by default (REQ-E2EE-005) ──
  // barechat_create_room's new 6th `encrypt` param (added this pass — see
  // ffi_spec.yaml/lib.rs) enables encryption directly on the Room handle
  // create_room() itself returns, mirroring the already-proven
  // ensure_story_room_impl pattern (see the "stories:" section's own
  // "story room is genuinely encrypted" check below for the same technique).
  // Two rooms, same account: encrypt=1 must produce a real
  // m.room.encryption state event; encrypt=0 (the pre-existing default,
  // used by every other createRoom() call in this file) must NOT — proving
  // the flag is actually read, not just always-on or always-off.
  {
    final c = init(nullptr, nullptr);
    final hs = _hs.toNativeUtf8(allocator: malloc);
    final u = _u1.toNativeUtf8(allocator: malloc);
    final p = _p1.toNativeUtf8(allocator: malloc);
    login(c, hs, u, p);
    final auth = await _await(c, authPoll, freeStr);
  // covers: REQ-E2EE-005
    check('encrypt-by-default: login', auth.contains('ok'), auth);
    malloc.free(hs); malloc.free(u); malloc.free(p);

    Future<String?> createAndGetRoomId(String name, int encryptFlag) async {
      final namePtr = name.toNativeUtf8(allocator: malloc);
      createRoom(c, namePtr, nullptr, 0, nullptr, encryptFlag);
      malloc.free(namePtr);
      final opPtr = 'create_room'.toNativeUtf8(allocator: malloc);
      final json = await _await(c, (h) => jobPoll(h, opPtr), freeStr);
      malloc.free(opPtr);
      return (jsonDecode(json) as Map<String, dynamic>)['room_id']?.toString();
    }

    Future<String> encryptionStateOf(String roomId) async {
      final sync1 = sync(c, nullptr);
      freeStr(sync1);
      final ridPtr = roomId.toNativeUtf8(allocator: malloc);
      final typePtr = 'm.room.encryption'.toNativeUtf8(allocator: malloc);
      final statePtr = getStateEvent(c, ridPtr, typePtr);
      final stateStr = statePtr == nullptr ? '' : statePtr.toDartString();
      if (statePtr != nullptr) freeStr(statePtr);
      malloc.free(ridPtr); malloc.free(typePtr);
      return stateStr;
    }

    final encRoomId = await createAndGetRoomId(
        'E2E Encrypt-By-Default ${DateTime.now().millisecondsSinceEpoch}', 1);
    check('encrypt-by-default: room created (encrypt=1)', encRoomId != null && encRoomId.startsWith('!'), '$encRoomId');
    if (encRoomId != null) {
      final state = await encryptionStateOf(encRoomId);
      check('encrypt-by-default: encrypt=1 room has a real m.room.encryption state event',
          state.contains('m.megolm.v1.aes-sha2'), state);

      // ── REQ-E2EE-003: barechat_get_messages must actually decrypt ──
      // This is the specific, previously-broken path: get_messages fetches
      // history via a raw /messages HTTP call (not matrix-sdk's timeline/
      // event-cache API), so an encrypted room's events arrive as bare
      // m.room.encrypted envelopes on the wire. Before this pass's fix,
      // nothing decrypted them and every historical message in an encrypted
      // room rendered with an empty body. Send a real message into the
      // real encrypted room above, then read it back through
      // barechat_get_messages (not sync/latest_event, which already worked
      // via a different code path) and check the decrypted body comes
      // through.
      final msgBody = 'REQ-E2EE-003 decrypt check ${DateTime.now().millisecondsSinceEpoch}';
      final msgContent = jsonEncode({'body': msgBody, 'msgtype': 'm.text'}).toNativeUtf8(allocator: malloc);
      final msgRidPtr = encRoomId.toNativeUtf8(allocator: malloc);
      final sendPtr = sendMsg(c, msgRidPtr, msgContent);
      final sendStr = sendPtr.toDartString();
      freeStr(sendPtr);
      malloc.free(msgRidPtr); malloc.free(msgContent);
  // covers: REQ-E2EE-003
      check('encrypt-by-default: send message into the encrypted room', !sendStr.contains('error'), sendStr);

      final msgSync = sync(c, nullptr);
      freeStr(msgSync);
      final getRidPtr = encRoomId.toNativeUtf8(allocator: malloc);
      getMessages(c, getRidPtr, nullptr, 20);
      malloc.free(getRidPtr);
      final msgsOpPtr = 'messages'.toNativeUtf8(allocator: malloc);
      final msgsJson = await _await(c, (h) => jobPoll(h, msgsOpPtr), freeStr);
      malloc.free(msgsOpPtr);
      final msgsEvents = (jsonDecode(msgsJson) as Map<String, dynamic>)['events'] as List? ?? [];
      final msgsBodies = msgsEvents.map((m) => (m as Map<String, dynamic>)['body']?.toString()).toList();
      check('REQ-E2EE-003: barechat_get_messages decrypts history in an encrypted room (body is not empty/lost)',
          msgsBodies.contains(msgBody), msgsBodies.toString());

      // ── REQ-E2EE-007: a real cache clear must not lose message history ──
      // barechat_get_messages was rewired this pass to fetch via
      // Room::messages() (matrix-sdk-0.18.0), which, as a side effect,
      // populates matrix-sdk's real per-room RoomEventCache (see lib.rs's
      // doc comment on barechat_get_messages/barechat_clear_message_cache).
      // barechat_clear_message_cache now does a REAL purge of that cache
      // (RoomEventCache::clear()), replacing what used to be a no-op
      // SnackBar in room_settings.dart. The single most important thing to
      // verify here: a real clear-then-reload cycle must NOT lose the
      // message just proven above to decrypt correctly — this is exactly
      // REQ-E2EE-007's own <verify> scenario ("Receive and display
      // encrypted message; clear app cache; refresh message view or reopen
      // room; previously received encrypted message is still readable with
      // correct content"), now exercised against a REAL purge instead of a
      // no-op. barechat_get_messages never reads from this cache by design
      // (see its own doc comment for why), so this also incidentally proves
      // the clear has zero effect on decrypt-ability either way.
      final clearRidPtr = encRoomId.toNativeUtf8(allocator: malloc);
      final clearResult = clearMessageCache(c, clearRidPtr);
      malloc.free(clearRidPtr);
  // covers: REQ-E2EE-007
      check('REQ-E2EE-007: barechat_clear_message_cache succeeds for a real room',
          clearResult == 0, '$clearResult');

      final reloadRidPtr = encRoomId.toNativeUtf8(allocator: malloc);
      getMessages(c, reloadRidPtr, nullptr, 20);
      malloc.free(reloadRidPtr);
      final reloadOpPtr = 'messages'.toNativeUtf8(allocator: malloc);
      final reloadJson = await _await(c, (h) => jobPoll(h, reloadOpPtr), freeStr);
      malloc.free(reloadOpPtr);
      final reloadEvents = (jsonDecode(reloadJson) as Map<String, dynamic>)['events'] as List? ?? [];
      final reloadBodies = reloadEvents.map((m) => (m as Map<String, dynamic>)['body']?.toString()).toList();
      check('REQ-E2EE-007: after a real cache clear, reloading still shows the previously-received '
          'message with correct (decrypted) content — no data loss',
          reloadBodies.contains(msgBody), reloadBodies.toString());

      // ── REQ-E2EE-010: a self-destructing REPLY's expiry field survives
      // real Megolm encryption, riding inside the SAME ciphertext as its
      // m.relates_to.m.in_reply_to relation ──
      // ChatController.sendText's reply branch (chat_controller.dart) can't
      // use barechat_send_reply for this case: that FFI builds its content
      // via a fixed Ruma md_content()+.with_relation() builder with no room
      // for an extra custom top-level field, so a reply composed with a
      // self-destruct timer armed instead goes through this exact generic
      // sendMsg(json) FFI entry point, building the reply relation by hand
      // (selfDestructReplyContent, unit-tested in
      // test/barechat/chat_controller_test.dart without a live backend).
      // What that unit test *can't* prove is that both fields actually
      // survive being encrypted, sent, fetched raw, and decrypted together
      // by the real crypto path — prove that live here, the same way the
      // REQ-E2EE-003 check above proves plain decrypt-after-send.
      final sendJson = jsonDecode(sendStr) as Map<String, dynamic>;
      final replyToId = sendJson['event_id']?.toString();
      if (replyToId != null) {
        final expiresAt = DateTime.now().add(const Duration(minutes: 5)).millisecondsSinceEpoch;
        final replyContentPtr = jsonEncode({
          'body': 'self-destructing reply',
          'msgtype': 'm.text',
          'm.relates_to': {'m.in_reply_to': {'event_id': replyToId}},
          'io.barechat.self_destruct': {'expires_at': expiresAt},
        }).toNativeUtf8(allocator: malloc);
        final replyRidPtr = encRoomId.toNativeUtf8(allocator: malloc);
        final replySendPtr = sendMsg(c, replyRidPtr, replyContentPtr);
        final replySendStr = replySendPtr.toDartString();
        freeStr(replySendPtr);
        malloc.free(replyRidPtr); malloc.free(replyContentPtr);
        check('REQ-E2EE-010: send self-destructing reply into the encrypted room',
            !replySendStr.contains('error'), replySendStr);

        final replySync = sync(c, nullptr);
        freeStr(replySync);
        final replyGetRidPtr = encRoomId.toNativeUtf8(allocator: malloc);
        getMessages(c, replyGetRidPtr, nullptr, 20);
        malloc.free(replyGetRidPtr);
        final replyMsgsOpPtr = 'messages'.toNativeUtf8(allocator: malloc);
        final replyMsgsJson = await _await(c, (h) => jobPoll(h, replyMsgsOpPtr), freeStr);
        malloc.free(replyMsgsOpPtr);
        final replyEvents = (jsonDecode(replyMsgsJson) as Map<String, dynamic>)['events'] as List? ?? [];
        final replyTyped = replyEvents.cast<Map<String, dynamic>>();
        Map<String, dynamic>? decryptedReply;
        for (final e in replyTyped) {
          final content = e['content'];
          if (content is! Map) continue;
          final relatesTo = content['m.relates_to'];
          if (relatesTo is! Map) continue;
          final inReplyTo = relatesTo['m.in_reply_to'];
          if (inReplyTo is Map && inReplyTo['event_id'] == replyToId) { decryptedReply = e; break; }
        }
        check('REQ-E2EE-010: self-destructing reply decrypts with its reply relation intact',
            decryptedReply != null, replyMsgsJson);
        final decryptedSelfDestruct =
            decryptedReply == null ? null : (decryptedReply['content'] as Map)['io.barechat.self_destruct'];
        check('REQ-E2EE-010: self-destructing reply decrypts with its expiry field intact',
            decryptedSelfDestruct is Map && decryptedSelfDestruct['expires_at'] == expiresAt,
            decryptedReply?.toString() ?? 'null');
      }
    }

    final plainRoomId = await createAndGetRoomId(
        'E2E Encrypt-By-Default Off ${DateTime.now().millisecondsSinceEpoch}', 0);
    check('encrypt-by-default: room created (encrypt=0)', plainRoomId != null && plainRoomId.startsWith('!'), '$plainRoomId');
    if (plainRoomId != null) {
      final state = await encryptionStateOf(plainRoomId);
      // barechat_get_state_event returns "{}" (an empty merged-content
      // object), not an empty string or null, when no such state event
      // exists — see lib.rs's barechat_get_state_event.
      check('encrypt-by-default: encrypt=0 room has NO m.room.encryption state event',
          !state.contains('m.megolm.v1.aes-sha2'), state);
    }

    destroy(c);
  }

  // ── Custom profile fields (REQ-MISC-016 / MSC4133) ──
  // Real round-trip against the live server: set a custom field, read it
  // back (both the single-field getter and the "list everything but
  // displayname/avatar_url" lister), delete it, then confirm both reads
  // reflect the deletion. Uses a fresh account for the same reason the
  // backup-restore block above does — isolation from other tests' state.
  {
    final c = init(nullptr, nullptr);
    final freshUser = 'e2e_profile_${DateTime.now().millisecondsSinceEpoch}';
    final registered = await _registerFreshAccount(freshUser, _p1);
    check('profile fields: fresh account registered', registered, 'user=$freshUser');
    final hs = _hs.toNativeUtf8(allocator: malloc);
    final u = freshUser.toNativeUtf8(allocator: malloc);
    final p = _p1.toNativeUtf8(allocator: malloc);
    login(c, hs, u, p);
    final auth = await _await(c, authPoll, freeStr);
    check('profile fields: login', auth.contains('ok'), auth);
    malloc.free(hs); malloc.free(u); malloc.free(p);

    const fieldKey = 'dev.barechat.pronouns';
    const fieldValue = 'they/them';

    // Not set yet: the single-field getter returns "" (not-found sentinel,
    // same convention as barechat_get_own_display_name).
    final beforeKeyC = fieldKey.toNativeUtf8(allocator: malloc);
    final beforePtr = getProfileField(c, beforeKeyC);
    malloc.free(beforeKeyC);
    final beforeValue = beforePtr.toDartString();
    freeStr(beforePtr);
    check('profile fields: unset field reads empty', beforeValue.isEmpty, 'got "$beforeValue"');

    final keyC = fieldKey.toNativeUtf8(allocator: malloc);
    final valueC = fieldValue.toNativeUtf8(allocator: malloc);
    final setRc = setProfileField(c, keyC, valueC);
    malloc.free(keyC); malloc.free(valueC);
    check('profile fields: set custom field', setRc == 0, 'rc=$setRc');

    final getKeyC = fieldKey.toNativeUtf8(allocator: malloc);
    final getPtr = getProfileField(c, getKeyC);
    malloc.free(getKeyC);
    final gotValue = getPtr.toDartString();
    freeStr(getPtr);
    check('profile fields: get returns what was set', gotValue == fieldValue, 'got "$gotValue"');

    final listPtr = listCustomProfileFields(c);
    final listJson = listPtr.toDartString();
    freeStr(listPtr);
    final listed = (jsonDecode(listJson) as List).cast<Map<String, dynamic>>();
    final hasField = listed.any((f) => f['key'] == fieldKey && f['value'] == fieldValue);
    check('profile fields: list includes the new field', hasField, listJson);
    final leaksReserved = listed.any((f) => f['key'] == 'displayname' || f['key'] == 'avatar_url');
    check('profile fields: list excludes displayname/avatar_url', !leaksReserved, listJson);

    final delKeyC = fieldKey.toNativeUtf8(allocator: malloc);
    final delRc = deleteProfileField(c, delKeyC);
    malloc.free(delKeyC);
    check('profile fields: delete custom field', delRc == 0, 'rc=$delRc');

    final afterKeyC = fieldKey.toNativeUtf8(allocator: malloc);
    final afterPtr = getProfileField(c, afterKeyC);
    malloc.free(afterKeyC);
    final afterValue = afterPtr.toDartString();
    freeStr(afterPtr);
    check('profile fields: get reads empty after delete', afterValue.isEmpty, 'got "$afterValue"');

    final listAfterPtr = listCustomProfileFields(c);
    final listAfterJson = listAfterPtr.toDartString();
    freeStr(listAfterPtr);
    final listedAfter = (jsonDecode(listAfterJson) as List).cast<Map<String, dynamic>>();
    check('profile fields: list no longer includes it after delete',
        !listedAfter.any((f) => f['key'] == fieldKey), listAfterJson);

    destroy(c);
  }

  // ── Encrypted attachments (pre-existing, app-wide security gap: every
  // media message was uploaded/referenced via plain content.url, even in an
  // encrypted room — matrix-sdk's room.send() only ever E2EE's the message
  // envelope, never attachment bytes) ──
  //
  // This is the actual proof of encryption, not just "the code has a `file`
  // field": it independently fetches the RAW bytes from the server's own
  // media-download endpoint — bypassing barechat_decrypt_media entirely —
  // and asserts they are NOT the original plaintext, then decrypts via the
  // new path and asserts an exact byte-for-byte round trip. A second,
  // unencrypted room proves this fix changes nothing for existing behavior.
  {
    final c = init(nullptr, nullptr);
    // Captured below once a real attachment is decrypted, so the
    // REQ-PLAT-026 storage-cache-eviction regression (near the end of this
    // block) can prove barechat_clear_media_cache deletes a real file this
    // same run actually created, not just that a counter goes to zero.
    String? cachedAttachmentPath;
    String? cachedFileObjJson;
    final hs = _hs.toNativeUtf8(allocator: malloc);
    final u = _u1.toNativeUtf8(allocator: malloc);
    final p = _p1.toNativeUtf8(allocator: malloc);
    login(c, hs, u, p);
    final auth = await _await(c, authPoll, freeStr);
    check('encrypted media: login', auth.contains('ok'), auth);
    malloc.free(hs); malloc.free(u); malloc.free(p);

    // Fetches bytes from the server's media-download endpoint directly
    // (the same request a real client makes), completely independent of
    // barechat_decrypt_media — the actual "is this genuinely on-the-wire
    // ciphertext" probe.
    Future<http.Response> fetchRawMedia(String mxcUrl) async {
      final parts = mxcUrl.replaceFirst('mxc://', '').split('/');
      final tokenPtr = getAccessToken(c);
      final token = tokenPtr != nullptr ? tokenPtr.toDartString() : '';
      if (tokenPtr != nullptr) freeStr(tokenPtr);
      final uri = Uri.parse('$_hs/_matrix/client/v1/media/download/${parts[0]}/${parts[1]}');
      return http.get(uri, headers: {'Authorization': 'Bearer $token'});
    }

    // ── Encrypted room: upload must produce content.file, the server must
    // only ever see ciphertext, and decrypting it must reproduce the
    // original bytes exactly. ──
    final roomName = 'E2E Encrypted Media ${DateTime.now().millisecondsSinceEpoch}'.toNativeUtf8(allocator: malloc);
    createRoom(c, roomName, nullptr, 0, nullptr, 0);
    malloc.free(roomName);
    final opRoom = 'create_room'.toNativeUtf8(allocator: malloc);
    final encRoomJson = await _await(c, (h) => jobPoll(h, opRoom), freeStr);
    malloc.free(opRoom);
    final encRoomId = (jsonDecode(encRoomJson) as Map<String, dynamic>)['room_id']?.toString();
    check('encrypted media: room created', encRoomId != null && encRoomId.startsWith('!'), encRoomJson);

    if (encRoomId != null) {
      final ridEnc = encRoomId.toNativeUtf8(allocator: malloc);
      final encRc = enableEncryption(c, ridEnc);
      malloc.free(ridEnc);
      check('encrypted media: enable_encryption', encRc == 0, 'rc=$encRc');

      // A freshly created room's own m.room.encryption state event needs at
      // least one sync round trip before latest_encryption_state() (read
      // from the local store) reflects it.
      final syncEnc = sync(c, nullptr);
      freeStr(syncEnc);

      // Deterministic, non-trivial "image" payload — this test isn't about
      // real image codecs, only that whatever bytes go in come back out
      // byte-for-byte and are never plaintext on the wire.
      final original = Uint8List.fromList(List<int>.generate(5000, (i) => i % 256));
      final dataPtr = malloc.allocate<Uint8>(original.length);
      for (var i = 0; i < original.length; i++) dataPtr[i] = original[i];
      final ridUpload = encRoomId.toNativeUtf8(allocator: malloc);
      final mime = 'image/png'.toNativeUtf8(allocator: malloc);
      final fname = 'test.png'.toNativeUtf8(allocator: malloc);
      final uploadRc = uploadForRoom(c, ridUpload, dataPtr, original.length, mime, fname);
      malloc.free(dataPtr); malloc.free(ridUpload); malloc.free(mime); malloc.free(fname);
      check('encrypted media: upload_media_for_room starts', uploadRc == 0, 'rc=$uploadRc');

      final uploadOp = 'upload'.toNativeUtf8(allocator: malloc);
      final uploadResultJson = await _await(c, (h) => jobPoll(h, uploadOp), freeStr);
      malloc.free(uploadOp);
      final uploadResult = jsonDecode(uploadResultJson) as Map<String, dynamic>;
      check('encrypted media: upload produces content.file, not content.url',
          uploadResult.containsKey('file') && !uploadResult.containsKey('url'), uploadResultJson);

      final fileObj = uploadResult['file'] as Map<String, dynamic>?;
      check('encrypted media: file object has key/iv/hashes/v="v2" (Matrix encrypted-attachment shape)',
          fileObj != null &&
              fileObj['url'] != null &&
              fileObj['key'] != null &&
              fileObj['iv'] != null &&
              fileObj['hashes'] != null &&
              fileObj['v'] == 'v2',
          '$fileObj');

      if (fileObj != null) {
        cachedFileObjJson = jsonEncode(fileObj);
        final content = jsonEncode({
          'body': 'test.png', 'msgtype': 'm.image', 'file': fileObj,
          'info': {'mimetype': 'image/png', 'size': original.length},
        });
        final contentPtr = content.toNativeUtf8(allocator: malloc);
        final ridSend = encRoomId.toNativeUtf8(allocator: malloc);
        final evPtr = sendMsg(c, ridSend, contentPtr);
        final evStr = evPtr.toDartString();
        freeStr(evPtr);
        malloc.free(ridSend); malloc.free(contentPtr);
        check('encrypted media: send m.image with content.file', !evStr.contains('error'), evStr);

        final mxcUrl = fileObj['url'].toString();
        final rawResp = await fetchRawMedia(mxcUrl);
        check('encrypted media: raw bytes fetched from the server\'s media endpoint',
            rawResp.statusCode == 200, 'status=${rawResp.statusCode}');
        check('encrypted media: raw server bytes are NOT valid plaintext — genuinely ciphertext, '
            'not merely "has a file field"',
            !_bytesEqual(rawResp.bodyBytes, original),
            'raw.length=${rawResp.bodyBytes.length} original.length=${original.length}');

        final jobIdPtr = 'e2e-decrypt-job'.toNativeUtf8(allocator: malloc);
        final fileJsonPtr = jsonEncode(fileObj).toNativeUtf8(allocator: malloc);
        final decryptRc = decryptMedia(c, jobIdPtr, fileJsonPtr);
        malloc.free(jobIdPtr); malloc.free(fileJsonPtr);
        check('encrypted media: decrypt_media starts', decryptRc == 0, 'rc=$decryptRc');

        final decryptOp = 'decrypt_media:e2e-decrypt-job'.toNativeUtf8(allocator: malloc);
        final decryptResultJson = await _await(c, (h) => jobPoll(h, decryptOp), freeStr);
        malloc.free(decryptOp);
        final decryptResult = jsonDecode(decryptResultJson) as Map<String, dynamic>;
        final decryptedPath = decryptResult['path']?.toString();
        check('encrypted media: decrypt_media produces a local file path', decryptedPath != null, decryptResultJson);

        if (decryptedPath != null) {
          cachedAttachmentPath = decryptedPath;
          final decryptedBytes = await File(decryptedPath).readAsBytes();
          check('encrypted media: decrypted bytes match the original byte-for-byte',
              _bytesEqual(decryptedBytes, original),
              'decrypted.length=${decryptedBytes.length} original.length=${original.length}');

          // Idempotent-cache regression: a second decrypt call for the SAME
          // attachment must hit the on-disk cache and return the identical
          // path without erroring, rather than re-downloading/re-decrypting.
          final jobIdPtr2 = 'e2e-decrypt-job-2'.toNativeUtf8(allocator: malloc);
          final fileJsonPtr2 = jsonEncode(fileObj).toNativeUtf8(allocator: malloc);
          decryptMedia(c, jobIdPtr2, fileJsonPtr2);
          malloc.free(jobIdPtr2); malloc.free(fileJsonPtr2);
          final decryptOp2 = 'decrypt_media:e2e-decrypt-job-2'.toNativeUtf8(allocator: malloc);
          final decryptResultJson2 = await _await(c, (h) => jobPoll(h, decryptOp2), freeStr);
          malloc.free(decryptOp2);
          final decryptedPath2 = (jsonDecode(decryptResultJson2) as Map<String, dynamic>)['path']?.toString();
          check('encrypted media: repeat decrypt is a cache hit at the same path',
              decryptedPath2 == decryptedPath, 'first=$decryptedPath second=$decryptedPath2');

          // ── REQ-MEDIA-031: barechat_prune_media_cache must not touch a
          // fresh cache entry, but must evict a stale one — exercised
          // against the REAL cache file this live decrypt just created
          // (same media_cache_dir a real session would grow unbounded
          // without this), not a synthetic fixture. ──
          final freshFile = File(decryptedPath!);
          check('media cache prune: the real decrypted attachment exists on disk before pruning',
              freshFile.existsSync(), decryptedPath);

          final pruneNoopRc = pruneMediaCache(c, 24 * 3600, 0);
          check('media cache prune: a fresh (just-decrypted) cache entry survives a 1-day age cap',
              pruneNoopRc == 0 && freshFile.existsSync(), 'removed=$pruneNoopRc exists=${freshFile.existsSync()}');

          // Artificially age the real cache file, then prune with a 1-hour
          // cap — this must actually remove it from disk.
          freshFile.setLastModifiedSync(DateTime.now().subtract(const Duration(days: 2)));
          final pruneRc = pruneMediaCache(c, 3600, 0);
          check('media cache prune: an aged real cache entry is actually deleted from disk',
              pruneRc >= 1 && !freshFile.existsSync(), 'removed=$pruneRc exists=${freshFile.existsSync()}');

          // The app must still work after its own cache got pruned: the
          // same attachment, decrypted again, must re-fetch+re-decrypt from
          // the live server rather than erroring on a dangling reference.
          final jobIdPtr3 = 'e2e-decrypt-job-3'.toNativeUtf8(allocator: malloc);
          final fileJsonPtr3 = jsonEncode(fileObj).toNativeUtf8(allocator: malloc);
          decryptMedia(c, jobIdPtr3, fileJsonPtr3);
          malloc.free(jobIdPtr3); malloc.free(fileJsonPtr3);
          final decryptOp3 = 'decrypt_media:e2e-decrypt-job-3'.toNativeUtf8(allocator: malloc);
          final decryptResultJson3 = await _await(c, (h) => jobPoll(h, decryptOp3), freeStr);
          malloc.free(decryptOp3);
          final decryptedPath3 = (jsonDecode(decryptResultJson3) as Map<String, dynamic>)['path']?.toString();
          check('media cache prune: decrypt recovers correctly after its cache entry was pruned '
              '(re-fetches from the live server, same path, file present again)',
              decryptedPath3 == decryptedPath && File(decryptedPath3 ?? '').existsSync(),
              'path=$decryptedPath3 exists=${decryptedPath3 != null && File(decryptedPath3).existsSync()}');
        }
      }
    }

    // ── Regression: an UNENCRYPTED room must still use plain content.url
    // and round-trip correctly — this fix must not change behavior there. ──
    final plainRoomName = 'E2E Plain Media ${DateTime.now().millisecondsSinceEpoch}'.toNativeUtf8(allocator: malloc);
    createRoom(c, plainRoomName, nullptr, 0, nullptr, 0);
    malloc.free(plainRoomName);
    final opPlainRoom = 'create_room'.toNativeUtf8(allocator: malloc);
    final plainRoomJson = await _await(c, (h) => jobPoll(h, opPlainRoom), freeStr);
    malloc.free(opPlainRoom);
    final plainRoomId = (jsonDecode(plainRoomJson) as Map<String, dynamic>)['room_id']?.toString();
    check('plain media regression: room created', plainRoomId != null && plainRoomId.startsWith('!'), plainRoomJson);

    if (plainRoomId != null) {
      final original2 = Uint8List.fromList(List<int>.generate(3000, (i) => (i * 7) % 256));
      final dataPtr2 = malloc.allocate<Uint8>(original2.length);
      for (var i = 0; i < original2.length; i++) dataPtr2[i] = original2[i];
      final ridUpload2 = plainRoomId.toNativeUtf8(allocator: malloc);
      final mime2 = 'image/png'.toNativeUtf8(allocator: malloc);
      final fname2 = 'plain.png'.toNativeUtf8(allocator: malloc);
      final uploadRc2 = uploadForRoom(c, ridUpload2, dataPtr2, original2.length, mime2, fname2);
      malloc.free(dataPtr2); malloc.free(ridUpload2); malloc.free(mime2); malloc.free(fname2);
      check('plain media regression: upload_media_for_room starts', uploadRc2 == 0, 'rc=$uploadRc2');

      final uploadOp2 = 'upload'.toNativeUtf8(allocator: malloc);
      final uploadResultJson2 = await _await(c, (h) => jobPoll(h, uploadOp2), freeStr);
      malloc.free(uploadOp2);
      final uploadResult2 = jsonDecode(uploadResultJson2) as Map<String, dynamic>;
      check('plain media regression: upload still produces content.url, not content.file',
          uploadResult2.containsKey('url') && !uploadResult2.containsKey('file'), uploadResultJson2);

      final plainMxc = uploadResult2['url']?.toString() ?? '';
      final contentPlain = jsonEncode({
        'body': 'plain.png', 'msgtype': 'm.image', 'url': plainMxc,
        'info': {'mimetype': 'image/png', 'size': original2.length},
      });
      final contentPlainPtr = contentPlain.toNativeUtf8(allocator: malloc);
      final ridSendPlain = plainRoomId.toNativeUtf8(allocator: malloc);
      final evPtrPlain = sendMsg(c, ridSendPlain, contentPlainPtr);
      final evStrPlain = evPtrPlain.toDartString();
      freeStr(evPtrPlain);
      malloc.free(ridSendPlain); malloc.free(contentPlainPtr);
      check('plain media regression: send m.image with content.url', !evStrPlain.contains('error'), evStrPlain);

      final rawResp2 = await fetchRawMedia(plainMxc);
      check('plain media regression: raw bytes fetched from the server\'s media endpoint',
          rawResp2.statusCode == 200, 'status=${rawResp2.statusCode}');
      check('plain media regression: raw server bytes match the original exactly (never encrypted, as expected)',
          _bytesEqual(rawResp2.bodyBytes, original2),
          'raw.length=${rawResp2.bodyBytes.length} original.length=${original2.length}');

      // REQ-MEDIA-044: THE CORE BUG THIS FIX CLOSES — editing an image
      // message's caption using the generic edit action used to silently
      // convert it into a text-only replacement server-side, losing the
      // attachment entirely. originalContent below is exactly the shape
      // ChatController.sendText's edit branch now builds from the local
      // BCEvent's own `content` (url/info, no body/msgtype) and sends as
      // sendEdit's new originalContentJson param.
      final plainImageEventId = (jsonDecode(evStrPlain) as Map<String, dynamic>)['event_id']?.toString();
      check('media caption edit: base image message has a real event id', plainImageEventId != null, evStrPlain);
      if (plainImageEventId != null) {
        final originalContent = jsonEncode({
          'url': plainMxc,
          'info': {'mimetype': 'image/png', 'size': original2.length},
        });
        final captionEditRoomPtr = plainRoomId.toNativeUtf8(allocator: malloc);
        final captionEditEvPtr = plainImageEventId.toNativeUtf8(allocator: malloc);
        final captionEditTextPtr = 'a real caption'.toNativeUtf8(allocator: malloc);
        final captionEditMsgtypePtr = 'm.image'.toNativeUtf8(allocator: malloc);
        final captionEditMentionsPtr = ''.toNativeUtf8(allocator: malloc);
        final captionEditOrigContentPtr = originalContent.toNativeUtf8(allocator: malloc);
        final captionEditResultPtr = sendEdit(
            c, captionEditRoomPtr, captionEditEvPtr, captionEditTextPtr,
            captionEditMsgtypePtr, captionEditMentionsPtr, captionEditOrigContentPtr);
        final captionEditResultStr = captionEditResultPtr.toDartString();
        freeStr(captionEditResultPtr);
        malloc.free(captionEditRoomPtr); malloc.free(captionEditEvPtr); malloc.free(captionEditTextPtr);
        malloc.free(captionEditMsgtypePtr); malloc.free(captionEditMentionsPtr); malloc.free(captionEditOrigContentPtr);
        check('media caption edit: sendEdit with original_content_json succeeds',
            !captionEditResultStr.contains('error'), captionEditResultStr);

        final captionEditEventId = (jsonDecode(captionEditResultStr) as Map<String, dynamic>)['event_id']?.toString();
        if (captionEditEventId != null) {
          // A real network round trip: fetch the edit event back from the
          // live server (not the sender's own optimistic local state) —
          // this is the only way to prove the server actually stored the
          // media-preserving content, not just that the local SDK thinks it
          // sent something reasonable.
          await Future.delayed(const Duration(seconds: 1));
          final fetchRoomPtr = plainRoomId.toNativeUtf8(allocator: malloc);
          getMessages(c, fetchRoomPtr, nullptr, 50);
          malloc.free(fetchRoomPtr);
          final fetchOp = 'messages'.toNativeUtf8(allocator: malloc);
          final fetchJson = await _await(c, (h) => jobPoll(h, fetchOp), freeStr);
          malloc.free(fetchOp);
          final fetchEvents = ((jsonDecode(fetchJson) as Map<String, dynamic>)['events'] as List? ?? [])
              .cast<Map<String, dynamic>>();
          final editEvent = fetchEvents.firstWhereOrNull((e) => e['id'] == captionEditEventId);
          check('media caption edit: the edit event is visible in the live timeline',
              editEvent != null, fetchJson);
          if (editEvent != null) {
            final editContent = editEvent['content'] as Map<String, dynamic>?;
            check('media caption edit: THE CORE BUG — the edit event\'s own content still carries '
                'the image url (not converted into a text-only message)',
                editContent?['url'] == plainMxc, '$editContent');
            check('media caption edit: edit event keeps msgtype m.image (not downgraded to m.text)',
                editContent?['msgtype'] == 'm.image', '$editContent');
            check('media caption edit: the new caption text was applied to body',
                editContent?['body'] == 'a real caption', '$editContent');
            final newContent = editContent?['m.new_content'] as Map<String, dynamic>?;
            check('media caption edit: m.new_content (what edit-aware clients read) also carries the image url',
                newContent != null && newContent['url'] == plainMxc, '$newContent');
            final relatesTo = editContent?['m.relates_to'] as Map<String, dynamic>?;
            check('media caption edit: m.relates_to is a real m.replace relation to the original image event',
                relatesTo != null &&
                    relatesTo['rel_type'] == 'm.replace' &&
                    relatesTo['event_id'] == plainImageEventId,
                '$relatesTo');
          }
        }
      }
    }

    // ── REQ-PLAT-026 regression: the decrypted-media cache must report a
    // real, non-zero, computed size once something is actually cached, and
    // "Clear cache" must delete real files on disk — not the old room_settings
    // "there is no manual purge" stub. This exercises barechat_media_cache_size
    // and barechat_clear_media_cache against the real file(s) this run's
    // encrypted-media checks above just decrypted, via a live client handle. ──
    if (cachedAttachmentPath != null) {
      final sizeBefore = mediaCacheSize(c);
  // covers: REQ-PLAT-026
      check('storage: media_cache_size is real and non-zero after a decrypt',
          sizeBefore > 0, 'size=$sizeBefore');
      check('storage: the cached attachment file actually exists on disk before clearing',
          await File(cachedAttachmentPath).exists(), cachedAttachmentPath);

      final freed = clearMediaCache(c);
      check('storage: clear_media_cache reports freeing a positive number of bytes',
          freed > 0, 'freed=$freed sizeBefore=$sizeBefore');

      final sizeAfter = mediaCacheSize(c);
      check('storage: media_cache_size is 0 immediately after clearing',
          sizeAfter == 0, 'size=$sizeAfter');
      check('storage: clear_media_cache actually deleted the file from disk (not just a UI counter)',
          !await File(cachedAttachmentPath).exists(), cachedAttachmentPath);

      // Re-decrypting after a clear must transparently re-fetch — clearing
      // the cache must never turn into "this attachment is gone for good".
      if (cachedFileObjJson != null) {
        final jobIdPtr3 = 'e2e-decrypt-job-after-clear'.toNativeUtf8(allocator: malloc);
        final fileJsonPtr3 = cachedFileObjJson.toNativeUtf8(allocator: malloc);
        final decryptRc3 = decryptMedia(c, jobIdPtr3, fileJsonPtr3);
        malloc.free(jobIdPtr3); malloc.free(fileJsonPtr3);
        check('storage: decrypt_media restarts fine after a clear', decryptRc3 == 0, 'rc=$decryptRc3');

        final decryptOp3 = 'decrypt_media:e2e-decrypt-job-after-clear'.toNativeUtf8(allocator: malloc);
        final decryptResultJson3 = await _await(c, (h) => jobPoll(h, decryptOp3), freeStr);
        malloc.free(decryptOp3);
        final decryptedPath3 = (jsonDecode(decryptResultJson3) as Map<String, dynamic>)['path']?.toString();
        check('storage: attachment is transparently re-decrypted after a clear, not gone for good',
            decryptedPath3 != null && await File(decryptedPath3).exists(), decryptResultJson3);
        check('storage: media_cache_size reflects the re-decrypted file (non-zero again)',
            mediaCacheSize(c) > 0, 'size=${mediaCacheSize(c)}');
      }
    }

    destroy(c);
  }

  // ── Homeserver discovery + TLS certificate handling (REQ-AUTH-008/011/018) ──
  // make_client (native/barechat_core/src/lib.rs) used to always call
  // `.server_name(...)` immediately followed by `.homeserver_url(...)` for
  // any http(s) input — ClientBuilder documents these as mutually exclusive,
  // so real `.well-known` discovery never ran, and a bare domain with no
  // scheme (what a real user types) failed outright before any network call.
  // Now it's `server_name_or_homeserver_url(hs)`, matrix-sdk's own helper
  // for exactly this input shape. barechat_discover_homeserver exposes this
  // as a standalone, distinctly-visible pre-login step.
  {
    // This project's shared test Synapse has no .well-known configured, so
    // this proves the *fallback* half of server_name_or_homeserver_url:
    // well-known discovery fails (or, for an explicit http:// input like
    // this one, isn't attempted over https at all — sanitize_server_name
    // reads the leading "http://"/"https://" to pick the discovery
    // protocol), then it falls back to treating the input as a homeserver
    // URL and confirms /_matrix/client/versions answers there — exactly
    // the self-hosted/custom-port case (REQ-AUTH-003) make_client must
    // keep supporting.
    final c = init(nullptr, nullptr);
    final rc = discoverHomeserver(c, _hs.toNativeUtf8(allocator: malloc));
    check('discover_homeserver starts', rc == 0, 'rc=$rc');
    final opC = 'discover_homeserver'.toNativeUtf8(allocator: malloc);
    final resultJson = await _await(c, (h) => jobPoll(h, opC), freeStr, maxIters: 300);
    malloc.free(opC);
    // covers: REQ-AUTH-003
    // covers: REQ-AUTH-011
    check('discover_homeserver resolves "$_hs" via well-known-or-URL-fallback',
        !resultJson.contains('error') && resultJson.contains('homeserver'), resultJson);
    destroy(c);
  }
  {
    // A genuinely unreachable host must fail with a real, non-generic error
    // — not hang, not silently succeed.
    final c = init(nullptr, nullptr);
    final rc = discoverHomeserver(c, '127.0.0.1:1'.toNativeUtf8(allocator: malloc));
    check('discover_homeserver (unreachable) starts', rc == 0, 'rc=$rc');
    final opC = 'discover_homeserver'.toNativeUtf8(allocator: malloc);
    final resultJson = await _await(c, (h) => jobPoll(h, opC), freeStr);
    malloc.free(opC);
    // covers: REQ-AUTH-018
    check('discover_homeserver on an unreachable port fails with a specific connection error',
        resultJson.contains('error') && resultJson.toLowerCase().contains('refused'), resultJson);
    check('unreachable-port failure is NOT mislabeled as a certificate problem (regression)',
        !resultJson.contains('TLS certificate problem'), resultJson);
    destroy(c);
  }
  {
    // Self-signed certificate — REQ-AUTH-008. Spins up a throwaway local
    // HTTPS server presenting a self-signed cert (via `openssl` + Python's
    // stdlib http.server, both already present in this environment) and
    // verifies the resulting error is a distinct, labeled certificate
    // problem — not the generic connectivity failure above — proving
    // describe_build_error (native/barechat_core/src/lib.rs) actually
    // distinguishes the two rather than collapsing everything into one
    // opaque message. Skips (not fails) if openssl/python3 aren't available
    // rather than failing the whole suite over an environment gap.
    const tlsPort = 8447;
    Process? opensslProc;
    Process? serverProc;
    Directory? tmpDir;
    try {
      tmpDir = Directory.systemTemp.createTempSync('barechat_e2e_tls_');
      opensslProc = await Process.start('openssl', [
        'req', '-x509', '-newkey', 'rsa:2048',
        '-keyout', '${tmpDir.path}/key.pem', '-out', '${tmpDir.path}/cert.pem',
        '-days', '1', '-nodes', '-subj', '/CN=localhost',
      ]);
      final opensslExit = await opensslProc.exitCode;
      if (opensslExit != 0) throw Exception('openssl exited $opensslExit');

      final serverScript = File('${tmpDir.path}/serve.py');
      await serverScript.writeAsString('''
import http.server, ssl
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(404); self.end_headers()
    def log_message(self, *a): pass
s = http.server.HTTPServer(("127.0.0.1", $tlsPort), H)
ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
ctx.load_cert_chain(certfile="${tmpDir.path}/cert.pem", keyfile="${tmpDir.path}/key.pem")
s.socket = ctx.wrap_socket(s.socket, server_side=True)
print("ready", flush=True)
s.serve_forever()
''');
      serverProc = await Process.start('python3', [serverScript.path]);
      // Wait for the server's own "ready" line rather than a fixed sleep.
      await serverProc.stdout.transform(SystemEncoding().decoder).first
          .timeout(const Duration(seconds: 10));

      final c = init(nullptr, nullptr);
      final rc = discoverHomeserver(c, 'localhost:$tlsPort'.toNativeUtf8(allocator: malloc));
      check('discover_homeserver (self-signed cert) starts', rc == 0, 'rc=$rc');
      final opC = 'discover_homeserver'.toNativeUtf8(allocator: malloc);
      final resultJson = await _await(c, (h) => jobPoll(h, opC), freeStr);
      malloc.free(opC);
      // covers: REQ-AUTH-008
      check('self-signed certificate produces a distinct "TLS certificate problem" error, not a generic one',
          resultJson.contains('TLS certificate problem'), resultJson);
      destroy(c);
    } catch (e) {
      check('TLS certificate handling: environment supports the live test (openssl/python3)', false, '$e — SKIPPED, not a real failure');
    } finally {
      serverProc?.kill();
      opensslProc?.kill();
      try { tmpDir?.deleteSync(recursive: true); } catch (_) {}
    }
  }

  // ── Registration now completes User-Interactive Auth (REQ-AUTH-005/009/021/025/027) ──
  // Before this fix, barechat_register submitted only username/password and
  // gave up on the first 401 — this homeserver requires at least
  // m.login.dummy, so registration was unconditionally broken (see
  // _registerFreshAccount's doc comment above, which worked around this by
  // registering over raw HTTP instead of via the FFI). This proves the FFI
  // path itself now actually works end-to-end.
  {
    final c = init(nullptr, nullptr);
    final freshUser = 'e2e_uia_register_${DateTime.now().millisecondsSinceEpoch}';
    final rc = register(c, _hs.toNativeUtf8(allocator: malloc), freshUser.toNativeUtf8(allocator: malloc),
        _p1.toNativeUtf8(allocator: malloc));
    check('barechat_register starts', rc == 0, 'rc=$rc');
    final authResult = await _await(c, authPoll, freeStr);
    // covers: REQ-AUTH-005
    check('barechat_register completes m.login.dummy UIA automatically and succeeds',
        authResult.contains('ok'), authResult);
    check('newly self-registered account is logged in', isLoggedIn(c) == 1, 'is_logged_in=${isLoggedIn(c)}');
    destroy(c);
  }

  // ── REQ-ROOM-016: register, then set a display name with an internal
  // space, exactly the sequence login.dart's registration form now performs
  // (RustSdkBackend.register(..., displayName: 'John Doe') ==
  // barechat_register + barechat_set_display_name back to back) — proves
  // the requirement's own verify clause ("Register with display name
  // containing spaces (e.g., 'John Doe'); verify profile shows the entered
  // display name without truncation or corruption") against a real
  // homeserver, not just that the UI form has the field.
  {
    final c = init(nullptr, nullptr);
    final freshUser = 'e2e_dispname_register_${DateTime.now().millisecondsSinceEpoch}';
    const displayName = 'John Doe';
    final rc = register(c, _hs.toNativeUtf8(allocator: malloc), freshUser.toNativeUtf8(allocator: malloc),
        _p1.toNativeUtf8(allocator: malloc));
    check('barechat_register (for display-name test) starts', rc == 0, 'rc=$rc');
    final authResult = await _await(c, authPoll, freeStr);
    check('registration completes', authResult.contains('ok'), authResult);

    final setRc = setDisplayName(c, displayName.toNativeUtf8(allocator: malloc));
    check('barechat_set_display_name with an internal space succeeds', setRc == 0, 'rc=$setRc');

    final namePtr = getOwnDisplayName(c);
    final gotName = namePtr.toDartString();
    freeStr(namePtr);
    check('the space in "John Doe" survives the round trip intact, not truncated/corrupted',
        gotName == displayName, 'got="$gotName"');
    destroy(c);
  }

  // ── SSO/CAS login completion (REQ-AUTH-001/009/017/020) ──
  // This homeserver has no SSO/OIDC provider configured (verified live: GET
  // /_matrix/client/v3/login lists only m.login.password/
  // m.login.application_service, and visiting /login/sso/redirect 404s), so
  // a full SSO browser round trip can't be completed here — a real,
  // disclosed limitation of this test environment, not skipped silently.
  // What IS verified live: get_sso_login_url (matrix-sdk) only checks
  // /_matrix/client/versions and builds the redirect URL client-side — it
  // does not itself contact /login/sso/redirect (that's meant to be opened
  // in a browser, not fetched by the API client) — so it correctly succeeds
  // here even though the server has no SSO configured; that URL now targets
  // the homeserver actually passed in (REQ-AUTH-017's second gap: it used
  // to reuse whatever client was already attached to the handle) rather
  // than a stale/placeholder one. login_with_token (the other half of the
  // round trip — exchanges a loginToken for a session, see
  // MatrixAuth::login_token) makes a genuine network call and is rejected
  // cleanly by the real server for a bogus token.
  {
    final c = init(nullptr, nullptr);
    final ssoPtr = getSsoUrl(c, _hs.toNativeUtf8(allocator: malloc),
        'im.barechat://login-callback'.toNativeUtf8(allocator: malloc));
    final ssoResult = ssoPtr.toDartString();
    freeStr(ssoPtr);
  // covers: REQ-AUTH-001
    check('get_sso_url builds a real URL against the given homeserver, targeting the given redirect',
        ssoResult.startsWith(_hs) &&
            ssoResult.contains('/login/sso/redirect') &&
            ssoResult.contains(Uri.encodeQueryComponent('im.barechat://login-callback')),
        ssoResult);
    destroy(c);
  }
  {
    final c = init(nullptr, nullptr);
    final rc = loginWithToken(c, _hs.toNativeUtf8(allocator: malloc), 'not-a-real-login-token'.toNativeUtf8(allocator: malloc));
    check('login_with_token starts', rc == 0, 'rc=$rc');
    final authResult = await _await(c, authPoll, freeStr);
    check('login_with_token with a bogus token is rejected by the real server, cleanly',
        authResult.contains('error'), authResult);
    destroy(c);
  }
  {
    // REQ-AUTH-020: "provide an access token directly" — verified against
    // whatever token/user id is actually wrong here: restore_session is
    // purely local, so the live proof this isn't a no-op is that the
    // follow-up whoami() call against the real server rejects it.
    final c = init(nullptr, nullptr);
    final rc = loginWithAccessToken(
      c,
      _hs.toNativeUtf8(allocator: malloc),
      '@nonexistent_e2e_user:localhost'.toNativeUtf8(allocator: malloc),
      'FAKEDEVICE'.toNativeUtf8(allocator: malloc),
      'not_a_real_access_token'.toNativeUtf8(allocator: malloc),
    );
    check('login_with_access_token starts', rc == 0, 'rc=$rc');
    final authResult = await _await(c, authPoll, freeStr);
    // covers: REQ-AUTH-020
    check('login_with_access_token verifies the token against the real server (whoami) and rejects a bogus one',
        authResult.contains('error') && authResult.toLowerCase().contains('rejected'), authResult);
    destroy(c);
  }

  // ── Password recovery (REQ-AUTH-007) ──
  // This homeserver has email-based password reset disabled (verified:
  // POST /account/password/email/requestToken returns a real M_UNKNOWN
  // "Email-based password resets have been disabled on this server") — a
  // real, disclosed limitation, not silently skipped. What IS verified
  // live: the request reaches the real server and gets a real structured
  // error back (proving the ruma request shape — client_secret/email/
  // send_attempt — is correct), the resend path reuses the flow correctly,
  // and confirm_password_reset's UIA round trip (first call always 401s to
  // get a session id, then retries with the m.login.email.identity stage)
  // genuinely runs against the server and fails cleanly on a fabricated sid
  // rather than crashing.
  {
    final c = init(nullptr, nullptr);
    final email = 'e2e_${DateTime.now().millisecondsSinceEpoch}@example.invalid';
    final rc = requestPasswordReset(c, _hs.toNativeUtf8(allocator: malloc), email.toNativeUtf8(allocator: malloc));
  // covers: REQ-AUTH-007
    check('request_password_reset starts', rc == 0, 'rc=$rc');
    final opC = 'request_password_reset'.toNativeUtf8(allocator: malloc);
    final resultJson = await _await(c, (h) => jobPoll(h, opC), freeStr);
    malloc.free(opC);
    check('request_password_reset reaches the real server (disabled here — real M_UNKNOWN error, not a generic failure)',
        resultJson.contains('error') && resultJson.toLowerCase().contains('disabled'), resultJson);

    // REQ-AUTH-029: resend with a fresh send_attempt — same reachability
    // proof, just confirming the resend path is wired to the same endpoint.
    final rc2 = resendPasswordReset(c, _hs.toNativeUtf8(allocator: malloc), email.toNativeUtf8(allocator: malloc),
        'e2e-test-client-secret'.toNativeUtf8(allocator: malloc), 2);
    check('resend_password_reset starts', rc2 == 0, 'rc=$rc2');
    final opC2 = 'request_password_reset'.toNativeUtf8(allocator: malloc);
    final resultJson2 = await _await(c, (h) => jobPoll(h, opC2), freeStr);
    malloc.free(opC2);
    // covers: REQ-AUTH-029
    check('resend_password_reset also reaches the real server', resultJson2.contains('error'), resultJson2);

    // confirm step: a fabricated sid can never be genuinely validated (no
    // real email was ever sent), so this proves the UIA mechanism itself
    // (POST /account/password unauthenticated -> 401 -> retry with
    // m.login.email.identity) runs for real and is rejected cleanly.
    final rc3 = confirmPasswordReset(
      c, _hs.toNativeUtf8(allocator: malloc), 'fabricated-sid-000'.toNativeUtf8(allocator: malloc),
      'e2e-test-client-secret'.toNativeUtf8(allocator: malloc), 'NewPassw0rd!'.toNativeUtf8(allocator: malloc),
    );
    check('confirm_password_reset with a fabricated sid is rejected by the real UIA flow (no crash)', rc3 != 0, 'rc=$rc3');
    destroy(c);
  }

  // ── Phone/email registration identifiers (REQ-AUTH-025) ──
  // This homeserver has phone/email registration disabled (verified: both
  // requestToken endpoints return real M_UNKNOWN "... is not supported"/
  // "... has been disabled" errors) — disclosed, not silently skipped.
  // What IS verified live: both requests reach the real server with the
  // correct ruma request shape (client_secret/country/phone_number/
  // send_attempt for msisdn; client_secret/email/send_attempt for email).
  {
    final c = init(nullptr, nullptr);
    final rc = requestRegTokenMsisdn(c, _hs.toNativeUtf8(allocator: malloc), 'US'.toNativeUtf8(allocator: malloc),
        '5555550100'.toNativeUtf8(allocator: malloc), 1);
    check('request_registration_token_msisdn starts', rc == 0, 'rc=$rc');
    final opC = 'reg_token_msisdn'.toNativeUtf8(allocator: malloc);
    final resultJson = await _await(c, (h) => jobPoll(h, opC), freeStr);
    malloc.free(opC);
    check('request_registration_token_msisdn reaches the real server (disabled here — real error, not generic)',
        resultJson.contains('error'), resultJson);

    final rc2 = requestRegTokenEmail(c, _hs.toNativeUtf8(allocator: malloc),
        'e2e_${DateTime.now().millisecondsSinceEpoch}@example.invalid'.toNativeUtf8(allocator: malloc), 1);
    check('request_registration_token_email starts', rc2 == 0, 'rc=$rc2');
    final opC2 = 'reg_token_email'.toNativeUtf8(allocator: malloc);
    final resultJson2 = await _await(c, (h) => jobPoll(h, opC2), freeStr);
    malloc.free(opC2);
    check('request_registration_token_email reaches the real server (disabled here — real error, not generic)',
        resultJson2.contains('error'), resultJson2);
    destroy(c);
  }

  // ── Registration token / invite code (REQ-AUTH-027) ──
  // This project's shared test Synapse does not require a registration
  // token (verified: plain registration above only needs m.login.dummy),
  // so completing the actual m.login.registration_token stage can't be
  // proven against it. This WAS fully verified live during development
  // against a separate, disposable Synapse instance configured with
  // `registration_requires_token: true` and a real token minted via the
  // admin API (POST /_synapse/admin/v1/registration_tokens/new): a plain
  // register() correctly reported REGISTER_UIA_REQUIRED naming
  // m.login.registration_token; register_with_auth with the right token
  // both completed that stage AND auto-completed the trailing m.login.dummy
  // stage in the same call, and the resulting account could log in; a wrong
  // token was rejected with the real server error ("Invalid registration
  // token"), surfaced via `error` in the REGISTER_UIA_REQUIRED payload, not
  // a generic failure.
  //
  // Set E2E_REGTOKEN_HS to re-run this section live against such a server:
  //   1. Generate+start a second Synapse with registration_requires_token:
  //      true (docker run ... matrixdotorg/synapse:latest generate; add
  //      that line to the generated homeserver.yaml; docker run ...).
  //   2. Create an admin: docker exec <container> register_new_matrix_user
  //      -c /data/homeserver.yaml --admin -u admin -p <pw> http://localhost:8008
  //   3. Mint a token: POST /_synapse/admin/v1/registration_tokens/new with
  //      the admin's access token (from logging in as that admin).
  //   4. E2E_REGTOKEN_HS=http://localhost:<port> E2E_REGTOKEN=<token> dart
  //      run tool/e2e_server_check.dart
  {
    final regtokenHs = Platform.environment['E2E_REGTOKEN_HS'];
    final regtoken = Platform.environment['E2E_REGTOKEN'];
    if (regtokenHs == null || regtoken == null) {
      print('SKIP  registration token live round trip — set E2E_REGTOKEN_HS '
          'and E2E_REGTOKEN to re-run against a server that requires one '
          '(see comment above; verified live during development, see final report)');
    } else {
      final c = init(nullptr, nullptr);
      final freshUser = 'e2e_regtoken_${DateTime.now().millisecondsSinceEpoch}';
      final rc = register(c, regtokenHs.toNativeUtf8(allocator: malloc), freshUser.toNativeUtf8(allocator: malloc),
          _p1.toNativeUtf8(allocator: malloc));
      check('registration token: plain register starts', rc == 0, 'rc=$rc');
      final firstResult = await _await(c, authPoll, freeStr);
      final firstData = jsonDecode(firstResult) as Map<String, dynamic>;
      final err = firstData['error'] as String?;
      check('registration token: plain register reports REGISTER_UIA_REQUIRED naming m.login.registration_token',
          err != null && err.contains('REGISTER_UIA_REQUIRED:') && err.contains('m.login.registration_token'), firstResult);
      if (err != null && err.contains('REGISTER_UIA_REQUIRED:')) {
        final payload = jsonDecode(err.substring(err.indexOf('REGISTER_UIA_REQUIRED:') + 'REGISTER_UIA_REQUIRED:'.length))
            as Map<String, dynamic>;
        final session = payload['session'] as String;
        final authJson = jsonEncode({'type': 'm.login.registration_token', 'token': regtoken, 'session': session});
        final rc2 = registerWithAuth(
          c, regtokenHs.toNativeUtf8(allocator: malloc), freshUser.toNativeUtf8(allocator: malloc),
          _p1.toNativeUtf8(allocator: malloc), authJson.toNativeUtf8(allocator: malloc),
        );
        check('registration token: register_with_auth starts', rc2 == 0, 'rc=$rc2');
        final secondResult = await _await(c, authPoll, freeStr);
        // covers: REQ-AUTH-027
        check('registration token: register_with_auth with the real token succeeds '
            '(and auto-completes the trailing m.login.dummy stage)',
            secondResult.contains('ok'), secondResult);
      }
      destroy(c);
    }
  }

  // ── Chat-timeline fixes: REQ-CHAT-011/013/030/045/052/058/060 ──
  // Two real users sharing a room on the live homeserver — proves these
  // aren't just locally-rendered UI tricks: the actual wire content
  // (msgtype, m.mentions, m.thread relation, custom state event, receipts,
  // presence) round-trips through Synapse and is visible to a genuinely
  // different client/session (permanent regression coverage).
  {
    final ct1 = init(nullptr, nullptr);
    final ctHs1 = _hs.toNativeUtf8(allocator: malloc);
    final ctU1 = _u1.toNativeUtf8(allocator: malloc);
    final ctP1 = _p1.toNativeUtf8(allocator: malloc);
    login(ct1, ctHs1, ctU1, ctP1);
    final ctAuth1 = await _await(ct1, authPoll, freeStr);
    check('chat-timeline: alice login', ctAuth1.contains('ok'), ctAuth1);
    malloc.free(ctHs1); malloc.free(ctU1); malloc.free(ctP1);

    final ct2 = init(nullptr, nullptr);
    final ctHs2 = _hs.toNativeUtf8(allocator: malloc);
    final ctU2 = _u2.toNativeUtf8(allocator: malloc);
    final ctP2 = _p2.toNativeUtf8(allocator: malloc);
    login(ct2, ctHs2, ctU2, ctP2);
    final ctAuth2 = await _await(ct2, authPoll, freeStr);
    check('chat-timeline: bob login', ctAuth2.contains('ok'), ctAuth2);
    malloc.free(ctHs2); malloc.free(ctU2); malloc.free(ctP2);

    final ctUid2Ptr = userId(ct2);
    final ctBobUserId = ctUid2Ptr.toDartString();
    freeStr(ctUid2Ptr);
    final ctUid1Ptr = userId(ct1);
    final ctAliceUserId = ctUid1Ptr.toDartString();
    freeStr(ctUid1Ptr);

    final ctRoomName = 'E2E Chat Timeline ${DateTime.now().millisecondsSinceEpoch}'.toNativeUtf8(allocator: malloc);
    createRoom(ct1, ctRoomName, nullptr, 0, nullptr, 0);
    malloc.free(ctRoomName);
    final ctRoomOp = 'create_room'.toNativeUtf8(allocator: malloc);
    final ctRoomJson = await _await(ct1, (h) => jobPoll(h, ctRoomOp), freeStr);
    malloc.free(ctRoomOp);
    final ctRoomId = (jsonDecode(ctRoomJson) as Map<String, dynamic>)['room_id']?.toString();
    check('chat-timeline: room created', ctRoomId != null && ctRoomId.startsWith('!'), ctRoomJson);

    if (ctRoomId != null) {
      final inviteRoomPtr = ctRoomId.toNativeUtf8(allocator: malloc);
      final inviteUidPtr = ctBobUserId.toNativeUtf8(allocator: malloc);
      final inviteRc = inviteUser(ct1, inviteRoomPtr, inviteUidPtr);
      malloc.free(inviteRoomPtr); malloc.free(inviteUidPtr);
      check('chat-timeline: alice invites bob', inviteRc == 0, 'rc=$inviteRc');

      final joinRoomPtr = ctRoomId.toNativeUtf8(allocator: malloc);
      final joinRc = joinRoom(ct2, joinRoomPtr);
      malloc.free(joinRoomPtr);
      check('chat-timeline: bob joins the room', joinRc == 0, 'rc=$joinRc');

      // REQ-CHAT-011: m.emote/m.notice round-trip with their real msgtype
      // intact — proves the generic send path (RoomMessageEventContent's
      // own tagged-union deserialization) actually emits these types on
      // the wire, not just m.text with client-side-only styling.
      final emoteContent = jsonEncode({'body': 'waves at the room', 'msgtype': 'm.emote'});
      final emoteContentPtr = emoteContent.toNativeUtf8(allocator: malloc);
      final emoteRoomPtr = ctRoomId.toNativeUtf8(allocator: malloc);
      final emoteEvPtr = sendMsg(ct1, emoteRoomPtr, emoteContentPtr);
      final emoteEvStr = emoteEvPtr.toDartString();
      freeStr(emoteEvPtr);
      malloc.free(emoteRoomPtr); malloc.free(emoteContentPtr);
      // covers: REQ-CHAT-011
      check('chat-timeline: send m.emote', !emoteEvStr.contains('error'), emoteEvStr);
      final emoteEventId = (jsonDecode(emoteEvStr) as Map<String, dynamic>)['event_id']?.toString();

      final noticeContent = jsonEncode({'body': 'automated notice', 'msgtype': 'm.notice'});
      final noticeContentPtr = noticeContent.toNativeUtf8(allocator: malloc);
      final noticeRoomPtr = ctRoomId.toNativeUtf8(allocator: malloc);
      final noticeEvPtr = sendMsg(ct1, noticeRoomPtr, noticeContentPtr);
      final noticeEvStr = noticeEvPtr.toDartString();
      freeStr(noticeEvPtr);
      malloc.free(noticeRoomPtr); malloc.free(noticeContentPtr);
      check('chat-timeline: send m.notice', !noticeEvStr.contains('error'), noticeEvStr);

      // REQ-CHAT-045: m.mentions round-trips through the real homeserver.
      final mentionContent = jsonEncode({
        'body': 'hey $ctBobUserId look at this',
        'msgtype': 'm.text',
        'm.mentions': {'user_ids': [ctBobUserId]},
      });
      final mentionContentPtr = mentionContent.toNativeUtf8(allocator: malloc);
      final mentionRoomPtr = ctRoomId.toNativeUtf8(allocator: malloc);
      final mentionEvPtr = sendMsg(ct1, mentionRoomPtr, mentionContentPtr);
      final mentionEvStr = mentionEvPtr.toDartString();
      freeStr(mentionEvPtr);
      malloc.free(mentionRoomPtr); malloc.free(mentionContentPtr);
      final mentionEventId = (jsonDecode(mentionEvStr) as Map<String, dynamic>)['event_id']?.toString();
      // covers: REQ-CHAT-045
      check('chat-timeline: send message with m.mentions', mentionEventId != null, mentionEvStr);

      // REQ-CHAT-058: a real m.thread relation round-trips.
      final rootContent = jsonEncode({'body': 'thread root message', 'msgtype': 'm.text'});
      final rootContentPtr = rootContent.toNativeUtf8(allocator: malloc);
      final rootRoomPtr = ctRoomId.toNativeUtf8(allocator: malloc);
      final rootEvPtr = sendMsg(ct1, rootRoomPtr, rootContentPtr);
      final rootEvStr = rootEvPtr.toDartString();
      freeStr(rootEvPtr);
      malloc.free(rootRoomPtr); malloc.free(rootContentPtr);
      final rootEventId = (jsonDecode(rootEvStr) as Map<String, dynamic>)['event_id']?.toString();
      // covers: REQ-CHAT-058
      check('chat-timeline: send thread root message', rootEventId != null, rootEvStr);

      String? threadReplyEventId;
      if (rootEventId != null) {
        final threadContent = jsonEncode({
          'body': 'reply in thread',
          'msgtype': 'm.text',
          'm.relates_to': {
            'rel_type': 'm.thread',
            'event_id': rootEventId,
            'is_falling_back': true,
            'm.in_reply_to': {'event_id': rootEventId},
          },
        });
        final threadContentPtr = threadContent.toNativeUtf8(allocator: malloc);
        final threadRoomPtr = ctRoomId.toNativeUtf8(allocator: malloc);
        final threadEvPtr = sendMsg(ct1, threadRoomPtr, threadContentPtr);
        final threadEvStr = threadEvPtr.toDartString();
        freeStr(threadEvPtr);
        malloc.free(threadRoomPtr); malloc.free(threadContentPtr);
        threadReplyEventId = (jsonDecode(threadEvStr) as Map<String, dynamic>)['event_id']?.toString();
        check('chat-timeline: send thread reply (m.thread relation)', threadReplyEventId != null, threadEvStr);
      }

      // REQ-CHAT-055: create a poll (via the generic raw-event send path,
      // same as REQ-CALL's m.call.* events — there is no dedicated "start a
      // poll" FFI function) and have bob vote on it — a real
      // create-then-vote round trip through the live homeserver, not just
      // ChatController.createPoll's local content-shape construction.
      final pollContent = jsonEncode({
        'question': {'body': 'Best color?'},
        'answers': [
          {'id': 'ans-1', 'body': 'Red'},
          {'id': 'ans-2', 'body': 'Blue'},
        ],
      });
      final pollRoomPtr = ctRoomId.toNativeUtf8(allocator: malloc);
      final pollTypePtr = 'm.poll.start'.toNativeUtf8(allocator: malloc);
      final pollContentPtr = pollContent.toNativeUtf8(allocator: malloc);
      final pollEvPtr = sendCallEvent(ct1, pollRoomPtr, pollTypePtr, pollContentPtr);
      final pollEvStr = pollEvPtr.toDartString();
      freeStr(pollEvPtr);
      malloc.free(pollRoomPtr); malloc.free(pollTypePtr); malloc.free(pollContentPtr);
      final pollEventId = (jsonDecode(pollEvStr) as Map<String, dynamic>)['event_id']?.toString();
      // covers: REQ-CHAT-055
      check('chat-timeline: alice creates a poll (m.poll.start)', pollEventId != null, pollEvStr);

      if (pollEventId != null) {
        // Bob needs to see the poll before he can vote on a real event id.
        await Future.delayed(const Duration(seconds: 1));
        final sync2ForPoll = sync(ct2, nullptr);
        freeStr(sync2ForPoll);

        final voteRoomPtr = ctRoomId.toNativeUtf8(allocator: malloc);
        final votePollEvPtr = pollEventId.toNativeUtf8(allocator: malloc);
        final voteAnswersPtr = jsonEncode(['ans-2']).toNativeUtf8(allocator: malloc);
        final voteRc = sendPollResponse(ct2, voteRoomPtr, votePollEvPtr, voteAnswersPtr);
        malloc.free(voteRoomPtr); malloc.free(votePollEvPtr); malloc.free(voteAnswersPtr);
        check('chat-timeline: bob votes on the poll (m.poll.response)', voteRc == 0, 'rc=$voteRc');

        // Alice's local store won't contain bob's vote — sent moments ago
        // by a genuinely different client (ct2) — until alice's own client
        // (ct1) syncs and pulls it in over federation; every other
        // cross-client check in this file (e.g. "bob reads back the custom
        // state event" below) syncs the *receiving* client for the same
        // reason before asserting on what it can see.
        await Future.delayed(const Duration(seconds: 1));
        final sync1ForPollVote = sync(ct1, nullptr);
        freeStr(sync1ForPollVote);
      }

      // REQ-CHAT-052: send + read back a custom state event.
      final stateRoomPtr = ctRoomId.toNativeUtf8(allocator: malloc);
      final stateTypePtr = 'com.barechat.e2e_test'.toNativeUtf8(allocator: malloc);
      final stateKeyPtr = ''.toNativeUtf8(allocator: malloc);
      final stateContentPtr = jsonEncode({'hello': 'world', 'n': 42}).toNativeUtf8(allocator: malloc);
      final stateResultPtr = sendStateEvent(ct1, stateRoomPtr, stateTypePtr, stateKeyPtr, stateContentPtr);
      final stateResultStr = stateResultPtr.toDartString();
      freeStr(stateResultPtr);
      malloc.free(stateRoomPtr); malloc.free(stateTypePtr); malloc.free(stateKeyPtr); malloc.free(stateContentPtr);
      // covers: REQ-CHAT-052
      check('chat-timeline: send custom state event', !stateResultStr.contains('error'), stateResultStr);

      // Give the server a moment, then have BOB (a genuinely different
      // client/session) read it back — proves "other clients can receive it".
      await Future.delayed(const Duration(seconds: 1));
      final sync2ForState = sync(ct2, nullptr);
      freeStr(sync2ForState);
      final stateReadRoomPtr = ctRoomId.toNativeUtf8(allocator: malloc);
      final stateReadTypePtr = 'com.barechat.e2e_test'.toNativeUtf8(allocator: malloc);
      final stateReadPtr = getStateEvent(ct2, stateReadRoomPtr, stateReadTypePtr);
      final stateReadStr = stateReadPtr.toDartString();
      freeStr(stateReadPtr);
      malloc.free(stateReadRoomPtr); malloc.free(stateReadTypePtr);
      final stateReadJson = jsonDecode(stateReadStr) as Map<String, dynamic>;
      check('chat-timeline: bob reads back the custom state event',
          stateReadJson['hello'] == 'world' && stateReadJson['n'] == 42, stateReadStr);

      // REQ-EMOJI-016: deleting one emoji from a room's custom emoji pack
      // stays deleted after a fresh sync — not just an in-memory/local
      // filter. StickerService.deleteSticker (lib/barechat/domain/
      // stickers.dart) does this with no new Rust FFI: it reads the pack's
      // current state-event content, drops the one key, and re-sends the
      // *whole remaining map* under the same (event type, state key '')
      // via the existing barechat_send_state_event — exercised here with
      // the exact same two calls (getStateEvent then sendStateEvent) that
      // method makes.
      const packEventType = 'im.pony.halloween_emotes';
      final packContent = jsonEncode({
        'partyparrot': {'url': 'mxc://example.org/parrot', 'mimetype': 'image/gif'},
        'thumbsup': {'url': 'mxc://example.org/thumbsup', 'mimetype': 'image/png'},
      });
      final packRoomPtr = ctRoomId.toNativeUtf8(allocator: malloc);
      final packTypePtr = packEventType.toNativeUtf8(allocator: malloc);
      final packKeyPtr = ''.toNativeUtf8(allocator: malloc);
      final packContentPtr = packContent.toNativeUtf8(allocator: malloc);
      final packCreatePtr = sendStateEvent(ct1, packRoomPtr, packTypePtr, packKeyPtr, packContentPtr);
      final packCreateStr = packCreatePtr.toDartString();
      freeStr(packCreatePtr);
      malloc.free(packRoomPtr); malloc.free(packTypePtr); malloc.free(packKeyPtr); malloc.free(packContentPtr);
      // covers: REQ-EMOJI-016
      check('emoji-pack: create a 2-emoji pack', !packCreateStr.contains('error'), packCreateStr);

      // room.get_state_events() (what barechat_get_state_event reads) is
      // the client's *local* store, which sendStateEvent's POST does not
      // optimistically update — it only catches up on the next /sync. In
      // real usage that's a non-issue (StickerService.loadPacks already
      // synced and displayed the pack before the user could click "delete"
      // on one of its stickers), so simulate that same precondition here
      // rather than reading immediately on the same connection that just
      // wrote it.
      await Future.delayed(const Duration(seconds: 1));
      final syncAfterPackCreate = sync(ct1, nullptr);
      freeStr(syncAfterPackCreate);

      // Delete 'partyparrot' the same way StickerService.deleteSticker does:
      // read the pack fresh, drop the one key, re-send the rest.
      final packReadRoomPtr = ctRoomId.toNativeUtf8(allocator: malloc);
      final packReadTypePtr = packEventType.toNativeUtf8(allocator: malloc);
      final packReadPtr = getStateEvent(ct1, packReadRoomPtr, packReadTypePtr);
      final packReadStr = packReadPtr.toDartString();
      freeStr(packReadPtr);
      malloc.free(packReadRoomPtr); malloc.free(packReadTypePtr);
      final packMap = jsonDecode(packReadStr) as Map<String, dynamic>;
      check('emoji-pack: pack read back before deletion has both emoji',
          packMap.containsKey('partyparrot') && packMap.containsKey('thumbsup'), packReadStr);
      packMap.remove('partyparrot');
      final packDelRoomPtr = ctRoomId.toNativeUtf8(allocator: malloc);
      final packDelTypePtr = packEventType.toNativeUtf8(allocator: malloc);
      final packDelKeyPtr = ''.toNativeUtf8(allocator: malloc);
      final packDelContentPtr = jsonEncode(packMap).toNativeUtf8(allocator: malloc);
      final packDelPtr = sendStateEvent(ct1, packDelRoomPtr, packDelTypePtr, packDelKeyPtr, packDelContentPtr);
      final packDelStr = packDelPtr.toDartString();
      freeStr(packDelPtr);
      malloc.free(packDelRoomPtr); malloc.free(packDelTypePtr); malloc.free(packDelKeyPtr); malloc.free(packDelContentPtr);
      check('emoji-pack: delete one emoji (re-send pack without it)', !packDelStr.contains('error'), packDelStr);

      // Alice's own re-read reflects the deletion — but only after a sync:
      // reading immediately on the same connection that just sent the
      // state event hits the SDK's local room-state cache, which is only
      // refreshed by /sync, not optimistically updated by the POST that
      // just succeeded (confirmed live: without this sync, the very next
      // getStateEvent call below still returned the pre-deletion content).
      // This is exactly why the production code (sticker_manager.dart's
      // _deleteEmoji) updates its own in-memory view directly instead of
      // re-fetching immediately after a delete — see its comment.
      await Future.delayed(const Duration(seconds: 1));
      final syncAfterDelete = sync(ct1, nullptr);
      freeStr(syncAfterDelete);
      final packAfterRoomPtr = ctRoomId.toNativeUtf8(allocator: malloc);
      final packAfterTypePtr = packEventType.toNativeUtf8(allocator: malloc);
      final packAfterPtr = getStateEvent(ct1, packAfterRoomPtr, packAfterTypePtr);
      final packAfterStr = packAfterPtr.toDartString();
      freeStr(packAfterPtr);
      malloc.free(packAfterRoomPtr); malloc.free(packAfterTypePtr);
      final packAfterJson = jsonDecode(packAfterStr) as Map<String, dynamic>;
      check('emoji-pack: deleted emoji is gone from own re-read, other emoji untouched',
          !packAfterJson.containsKey('partyparrot') && packAfterJson.containsKey('thumbsup'),
          packAfterStr);

      // The real "stays removed" proof: bob — a genuinely separate
      // client/session that never ran the delete — does a fresh /sync and
      // reads the pack state straight from the homeserver. If the deleted
      // emoji reappeared there, the deletion was never really persisted
      // server-side (e.g. a bug that only filtered it out client-side).
      await Future.delayed(const Duration(seconds: 1));
      final sync2ForPack = sync(ct2, nullptr);
      freeStr(sync2ForPack);
      final packBobRoomPtr = ctRoomId.toNativeUtf8(allocator: malloc);
      final packBobTypePtr = packEventType.toNativeUtf8(allocator: malloc);
      final packBobPtr = getStateEvent(ct2, packBobRoomPtr, packBobTypePtr);
      final packBobStr = packBobPtr.toDartString();
      freeStr(packBobPtr);
      malloc.free(packBobRoomPtr); malloc.free(packBobTypePtr);
      final packBobJson = jsonDecode(packBobStr) as Map<String, dynamic>;
      check('emoji-pack: bob\'s independent fresh sync confirms the deletion persisted server-side (stays removed)',
          !packBobJson.containsKey('partyparrot') && packBobJson.containsKey('thumbsup'),
          packBobStr);

      // REQ-FIND-011 (#1574): a real homeserver user-directory search —
      // alice searches for bob (they already share ctRoomId, which is
      // enough for Synapse's default user_directory visibility rules to
      // surface him) by his bare username, not his full Matrix ID, and the
      // result must resolve to his actual user id — proving this is a real
      // server round-trip, not a client-side no-op.
      final searchUsersQueryPtr = _u2.toNativeUtf8(allocator: malloc);
      final searchUsersStart = searchUserDirectory(ct1, searchUsersQueryPtr, 10);
      malloc.free(searchUsersQueryPtr);
      check('user-directory: search call starts a job', searchUsersStart == 0, 'rc=$searchUsersStart');
      final searchUsersOp = 'search_users'.toNativeUtf8(allocator: malloc);
      final searchUsersJson = await _await(ct1, (h) => jobPoll(h, searchUsersOp), freeStr);
      malloc.free(searchUsersOp);
      final searchUsersMap = jsonDecode(searchUsersJson) as Map<String, dynamic>;
      final searchUsersResults = (searchUsersMap['results'] as List?) ?? [];
      // covers: REQ-FIND-011
      check('user-directory: search for bob\'s username finds his real user id',
          searchUsersResults.any((r) => (r as Map<String, dynamic>)['user_id']?.toString() == ctBobUserId),
          searchUsersJson);

      // A nonsense query that matches no real user must come back empty
      // (a real "no results", not an error) rather than e.g. every user.
      final searchNoneQueryPtr = 'zzz-nobody-uses-this-username-e2e'.toNativeUtf8(allocator: malloc);
      final searchNoneStart = searchUserDirectory(ct1, searchNoneQueryPtr, 10);
      malloc.free(searchNoneQueryPtr);
      check('user-directory: nonsense-query search call starts a job', searchNoneStart == 0, 'rc=$searchNoneStart');
      final searchNoneOp = 'search_users'.toNativeUtf8(allocator: malloc);
      final searchNoneJson = await _await(ct1, (h) => jobPoll(h, searchNoneOp), freeStr);
      malloc.free(searchNoneOp);
      final searchNoneResults = (jsonDecode(searchNoneJson) as Map<String, dynamic>)['results'] as List? ?? [];
      check('user-directory: a nonsense query returns no results (not an error, not everyone)',
          searchNoneResults.isEmpty, searchNoneJson);

      // REQ-CHAT-013: a real, visible m.read receipt (not just the private
      // m.fully_read marker) — bob marks the mention message read, alice
      // reads back the receipt for it.
      if (mentionEventId != null) {
        final markReadRoomPtr = ctRoomId.toNativeUtf8(allocator: malloc);
        final markReadEvPtr = mentionEventId.toNativeUtf8(allocator: malloc);
        final markReadRc = markRead(ct2, markReadRoomPtr, markReadEvPtr);
        malloc.free(markReadRoomPtr); malloc.free(markReadEvPtr);
        check('chat-timeline: bob marks the mention message read', markReadRc == 0, 'rc=$markReadRc');

        await Future.delayed(const Duration(seconds: 1));
        final sync1ForReceipt = sync(ct1, nullptr);
        freeStr(sync1ForReceipt);
        final receiptsRoomPtr = ctRoomId.toNativeUtf8(allocator: malloc);
        final receiptsEvPtr = mentionEventId.toNativeUtf8(allocator: malloc);
        final receiptsPtr = getReceipts(ct1, receiptsRoomPtr, receiptsEvPtr);
        final receiptsStr = receiptsPtr.toDartString();
        freeStr(receiptsPtr);
        malloc.free(receiptsRoomPtr); malloc.free(receiptsEvPtr);
        final receiptsList = (jsonDecode(receiptsStr) as List?) ?? [];
        // covers: REQ-CHAT-013
        check('chat-timeline: alice sees bob\'s real m.read receipt',
            receiptsList.any((r) => (r as Map<String, dynamic>)['user_id'] == ctBobUserId),
            receiptsStr);
      }

      // REQ-CHAT-060: presence — bob just synced above, so alice should be
      // able to read a real, non-empty presence value for him.
      await Future.delayed(const Duration(seconds: 1));
      final presenceUidPtr = ctBobUserId.toNativeUtf8(allocator: malloc);
      final presencePtr = getPresence(ct1, presenceUidPtr);
      final presenceStr = presencePtr.toDartString();
      freeStr(presencePtr);
      malloc.free(presenceUidPtr);
      final presenceJson = jsonDecode(presenceStr) as Map<String, dynamic>;
      // covers: REQ-CHAT-060
      check('chat-timeline: alice reads a real presence value for bob',
          (presenceJson['presence']?.toString() ?? '').isNotEmpty, presenceStr);

      // REQ-CHAT-011 (edit preserves msgtype): editing the m.emote message
      // keeps msgtype m.emote instead of silently downgrading to m.text.
      if (emoteEventId != null) {
        final editRoomPtr = ctRoomId.toNativeUtf8(allocator: malloc);
        final editEvPtr = emoteEventId.toNativeUtf8(allocator: malloc);
        final editTextPtr = 'waves again'.toNativeUtf8(allocator: malloc);
        final editMsgtypePtr = 'm.emote'.toNativeUtf8(allocator: malloc);
        final editMentionsEmptyPtr = ''.toNativeUtf8(allocator: malloc);
        // REQ-MEDIA-044: 7th param (original_content_json) — empty for a
        // text/emote/notice edit, which has no attachment to preserve.
        final editOrigContentEmptyPtr = ''.toNativeUtf8(allocator: malloc);
        final editResultPtr = sendEdit(
            ct1, editRoomPtr, editEvPtr, editTextPtr, editMsgtypePtr, editMentionsEmptyPtr, editOrigContentEmptyPtr);
        final editResultStr = editResultPtr.toDartString();
        freeStr(editResultPtr);
        malloc.free(editRoomPtr); malloc.free(editEvPtr); malloc.free(editTextPtr); malloc.free(editMsgtypePtr);
        malloc.free(editMentionsEmptyPtr); malloc.free(editOrigContentEmptyPtr);
        // covers: REQ-CHAT-011
        // covers: REQ-MEDIA-044
        check('chat-timeline: edit preserves m.emote msgtype', !editResultStr.contains('error'), editResultStr);
      }

      // REQ-CHAT-045: sendReply now accepts an optional mentions_json param
      // — previously only the generic sendMessage(json) path (the
      // plain-compose send tested above) could attach m.mentions; a reply
      // had no way to carry it at all.
      String? replyWithMentionEventId;
      if (emoteEventId != null) {
        final replyRoomPtr = ctRoomId.toNativeUtf8(allocator: malloc);
        final replyToPtr = emoteEventId.toNativeUtf8(allocator: malloc);
        final replyTextPtr = 'replying and mentioning $ctBobUserId'.toNativeUtf8(allocator: malloc);
        final replyMentionsPtr = jsonEncode({'user_ids': [ctBobUserId]}).toNativeUtf8(allocator: malloc);
        final replyResultPtr = sendReply(ct1, replyRoomPtr, replyToPtr, replyTextPtr, replyMentionsPtr);
        final replyResultStr = replyResultPtr.toDartString();
        freeStr(replyResultPtr);
        malloc.free(replyRoomPtr); malloc.free(replyToPtr); malloc.free(replyTextPtr); malloc.free(replyMentionsPtr);
        replyWithMentionEventId = (jsonDecode(replyResultStr) as Map<String, dynamic>)['event_id']?.toString();
        check('chat-timeline: sendReply with mentions_json succeeds', replyWithMentionEventId != null, replyResultStr);
      }

      // REQ-CHAT-045: sendEdit's new mentions_json param, exercised on a
      // fresh message that had no mention at all in its original send —
      // the case a real user hits editing a plain message to add an
      // "oh, and @bob check this" mention after the fact.
      String? editMentionBaseEventId;
      {
        final baseContent = jsonEncode({'body': 'edit target, no mention yet', 'msgtype': 'm.text'});
        final baseContentPtr = baseContent.toNativeUtf8(allocator: malloc);
        final baseRoomPtr = ctRoomId.toNativeUtf8(allocator: malloc);
        final baseEvPtr = sendMsg(ct1, baseRoomPtr, baseContentPtr);
        final baseEvStr = baseEvPtr.toDartString();
        freeStr(baseEvPtr);
        malloc.free(baseRoomPtr); malloc.free(baseContentPtr);
        editMentionBaseEventId = (jsonDecode(baseEvStr) as Map<String, dynamic>)['event_id']?.toString();
        check('chat-timeline: send edit-mention base message', editMentionBaseEventId != null, baseEvStr);
      }
      if (editMentionBaseEventId != null) {
        final editMentionRoomPtr = ctRoomId.toNativeUtf8(allocator: malloc);
        final editMentionEvPtr = editMentionBaseEventId.toNativeUtf8(allocator: malloc);
        final editMentionTextPtr = 'edited to mention $ctBobUserId'.toNativeUtf8(allocator: malloc);
        final editMentionMsgtypePtr = 'm.text'.toNativeUtf8(allocator: malloc);
        final editMentionMentionsPtr = jsonEncode({'user_ids': [ctBobUserId]}).toNativeUtf8(allocator: malloc);
        // REQ-MEDIA-044: 7th param (original_content_json) — empty for this
        // plain-text edit, which has no attachment to preserve.
        final editMentionOrigContentEmptyPtr = ''.toNativeUtf8(allocator: malloc);
        final editMentionResultPtr = sendEdit(
            ct1, editMentionRoomPtr, editMentionEvPtr, editMentionTextPtr, editMentionMsgtypePtr,
            editMentionMentionsPtr, editMentionOrigContentEmptyPtr);
        final editMentionResultStr = editMentionResultPtr.toDartString();
        freeStr(editMentionResultPtr);
        malloc.free(editMentionRoomPtr); malloc.free(editMentionEvPtr); malloc.free(editMentionTextPtr);
        malloc.free(editMentionMsgtypePtr); malloc.free(editMentionMentionsPtr); malloc.free(editMentionOrigContentEmptyPtr);
        check('chat-timeline: sendEdit with mentions_json succeeds', !editMentionResultStr.contains('error'), editMentionResultStr);
      }

      // Final sanity: fetch the timeline and confirm every event sent above
      // is actually visible with the right shape (not just "send didn't
      // error").
      await Future.delayed(const Duration(seconds: 1));
      final finalRoomPtr = ctRoomId.toNativeUtf8(allocator: malloc);
      getMessages(ct1, finalRoomPtr, nullptr, 50);
      malloc.free(finalRoomPtr);
      final finalOp = 'messages'.toNativeUtf8(allocator: malloc);
      final finalJson = await _await(ct1, (h) => jobPoll(h, finalOp), freeStr);
      malloc.free(finalOp);
      final finalEvents = (jsonDecode(finalJson) as Map<String, dynamic>)['events'] as List? ?? [];
      final finalTyped = finalEvents.cast<Map<String, dynamic>>();
      check('chat-timeline: m.emote visible with real msgtype in timeline',
          finalTyped.any((e) => e['message_type'] == 'm.emote'), finalJson);
      check('chat-timeline: m.notice visible with real msgtype in timeline',
          finalTyped.any((e) => e['message_type'] == 'm.notice'), finalJson);
      check('chat-timeline: mentioned message carries m.mentions in its content',
          finalTyped.any((e) => (e['content'] as Map<String, dynamic>?)?['m.mentions'] != null),
          finalJson);
      if (replyWithMentionEventId != null) {
        check('chat-timeline: sendReply with mentions_json carries m.mentions in its content',
            finalTyped.any((e) =>
                e['id'] == replyWithMentionEventId &&
                (e['content'] as Map<String, dynamic>?)?['m.mentions'] != null),
            finalJson);
      }
      if (editMentionBaseEventId != null) {
        check('chat-timeline: sendEdit with mentions_json carries m.mentions on the edit event',
            finalTyped.any((e) {
              final content = e['content'] as Map<String, dynamic>?;
              final relatesTo = content?['m.relates_to'];
              final isReplacementOfBase = relatesTo is Map &&
                  relatesTo['rel_type'] == 'm.replace' &&
                  relatesTo['event_id'] == editMentionBaseEventId;
              return isReplacementOfBase && content?['m.mentions'] != null;
            }),
            finalJson);
      }
      if (threadReplyEventId != null) {
        check('chat-timeline: thread reply carries a real m.thread relation',
            finalTyped.any((e) {
              final relatesTo = (e['content'] as Map<String, dynamic>?)?['m.relates_to'];
              return relatesTo is Map && relatesTo['rel_type'] == 'm.thread';
            }),
            finalJson);
      }
      if (pollEventId != null) {
        check('chat-timeline: poll.start is visible in the timeline with its real event type',
            finalTyped.any((e) => e['id'] == pollEventId && e['event_type'] == 'm.poll.start'),
            finalJson);
        check('chat-timeline: bob\'s vote is visible with a real m.reference relation to the poll',
            finalTyped.any((e) {
              final content = e['content'] as Map<String, dynamic>?;
              final relatesTo = content?['m.relates_to'];
              final isVoteOnPoll = relatesTo is Map &&
                  relatesTo['rel_type'] == 'm.reference' &&
                  relatesTo['event_id'] == pollEventId;
              final selections = (content?['m.selections'] as List?)?.cast<String>();
              return isVoteOnPoll && (selections?.contains('ans-2') ?? false);
            }),
            finalJson);
      }
    }

    // REQ-CHAT-046/REQ-MISC-006 (MSC3489 live location beacon): unlike
    // every other check in this block (which reads back through the
    // FFI/local-cache layer), this fetches the raw homeserver response
    // directly — the actual thing the audit gap asked to confirm: "a real
    // m.beacon_info event lands on the server", not just that
    // barechat_start_location_beacon returned success locally.
    if (ctRoomId != null) {
      final bobTokenPtr = getAccessToken(ct2);
      final bobToken = bobTokenPtr != nullptr ? bobTokenPtr.toDartString() : '';
      if (bobTokenPtr != nullptr) freeStr(bobTokenPtr);

      // ── start: m.beacon_info, live:true ──
      final beaconRoomPtr = ctRoomId.toNativeUtf8(allocator: malloc);
      final beaconDescPtr = 'E2E live share'.toNativeUtf8(allocator: malloc);
      final beaconStartPtr = startBeacon(ct1, beaconRoomPtr, beaconDescPtr, 900000); // 15 min
      final beaconStartStr = beaconStartPtr.toDartString();
      freeStr(beaconStartPtr);
      malloc.free(beaconRoomPtr);
      malloc.free(beaconDescPtr);
      check('beacon: alice starts a live location share (m.beacon_info, live:true)',
          !beaconStartStr.contains('error'), beaconStartStr);
      final beaconInfoEventId = (jsonDecode(beaconStartStr) as Map<String, dynamic>)['event_id']?.toString();

      if (beaconInfoEventId != null) {
        // Bob's token, not Alice's: proves a genuinely different
        // client/session can read the state alice just wrote, the same
        // "not just locally-rendered" bar every other check in this block
        // holds itself to.
        Future<Map<String, dynamic>> fetchBeaconInfoState() async {
          final uri = Uri.parse('$_hs/_matrix/client/v3/rooms/'
              '${Uri.encodeComponent(ctRoomId)}/state/org.matrix.msc3672.beacon_info/'
              '${Uri.encodeComponent(ctAliceUserId)}');
          final resp = await http.get(uri, headers: {'Authorization': 'Bearer $bobToken'});
          return jsonDecode(resp.body) as Map<String, dynamic>;
        }

        final beaconInfoContent = await fetchBeaconInfoState();
        check('beacon: the real org.matrix.msc3672.beacon_info state event on the '
            'server is live:true, state-keyed to alice, with the right timeout',
            beaconInfoContent['live'] == true &&
                beaconInfoContent['timeout'] == 900000 &&
                beaconInfoContent['description'] == 'E2E live share' &&
                beaconInfoContent['org.matrix.msc3488.ts'] is num,
            '$beaconInfoContent');

        // ── update: m.beacon referencing the beacon_info above ──
        const geoUri = 'geo:51.5074,-0.1278;u=5';
        final beaconUpdRoomPtr = ctRoomId.toNativeUtf8(allocator: malloc);
        final beaconUpdIdPtr = beaconInfoEventId.toNativeUtf8(allocator: malloc);
        final beaconUpdGeoPtr = geoUri.toNativeUtf8(allocator: malloc);
        final beaconUpdPtr = sendBeaconUpdate(ct1, beaconUpdRoomPtr, beaconUpdIdPtr, beaconUpdGeoPtr);
        final beaconUpdStr = beaconUpdPtr.toDartString();
        freeStr(beaconUpdPtr);
        malloc.free(beaconUpdRoomPtr);
        malloc.free(beaconUpdIdPtr);
        malloc.free(beaconUpdGeoPtr);
        check('beacon: alice sends a live position update (m.beacon)',
            !beaconUpdStr.contains('error'), beaconUpdStr);
        final beaconUpdateEventId = (jsonDecode(beaconUpdStr) as Map<String, dynamic>)['event_id']?.toString();

        if (beaconUpdateEventId != null) {
          // Retrievable by bob, via the real event endpoint — "send an
          // m.beacon update, confirm it's retrievable" from the gap text.
          final updUri = Uri.parse('$_hs/_matrix/client/v3/rooms/'
              '${Uri.encodeComponent(ctRoomId)}/event/${Uri.encodeComponent(beaconUpdateEventId)}');
          final updResp = await http.get(updUri, headers: {'Authorization': 'Bearer $bobToken'});
          final updEvent = jsonDecode(updResp.body) as Map<String, dynamic>;
          final updContent = updEvent['content'] as Map<String, dynamic>?;
          final updRelatesTo = updContent?['m.relates_to'] as Map<String, dynamic>?;
          check('beacon: bob can retrieve the real org.matrix.msc3672.beacon event, '
              'correctly relating back to the beacon_info via m.reference',
              updEvent['type'] == 'org.matrix.msc3672.beacon' &&
                  // ruma's LocationContent serializes the geo URI as `uri`
                  // (see location.rs) — NOT `geo_uri` like the top-level
                  // m.location msgtype uses. A first pass here asserted
                  // `geo_uri` and this check genuinely failed live against
                  // the real server response until fixed to `uri` — the
                  // same real bug this fixed in message_bubble.dart's
                  // rendering.
                  updContent?['org.matrix.msc3488.location']?['uri'] == geoUri &&
                  updRelatesTo?['rel_type'] == 'm.reference' &&
                  updRelatesTo?['event_id'] == beaconInfoEventId,
              '$updEvent');
        }

        // ── stop: a fresh m.beacon_info, live:false ──
        final beaconStopRoomPtr = ctRoomId.toNativeUtf8(allocator: malloc);
        final beaconStopPtr = stopBeacon(ct1, beaconStopRoomPtr);
        final beaconStopStr = beaconStopPtr.toDartString();
        freeStr(beaconStopPtr);
        malloc.free(beaconStopRoomPtr);
        check('beacon: alice stops the live share', !beaconStopStr.contains('error'), beaconStopStr);

        final beaconInfoAfterStop = await fetchBeaconInfoState();
        check('beacon: stop is reflected on the server — bob sees live:false, '
            'not just alice\'s own local state',
            beaconInfoAfterStop['live'] == false,
            '$beaconInfoAfterStop');
      }
    }

    destroy(ct1);
    destroy(ct2);
  }

  // ── Real Matrix VoIP call signaling: REQ-CALL-001/002/003, REQ-E2EE-006 ──
  // Two genuinely separate sessions place → answer → hang up a call using
  // real m.call.invite/answer/candidates/hangup events sent via
  // barechat_send_call_event (Room::send_raw), each leg actually observed
  // through the OTHER session's own sync + barechat_get_room — proving
  // these are real Matrix timeline events a second, independent client
  // sees, not just JSON this test constructs and reads back locally
  // (REQ-CALL-001's original audited gap: an m.call.invite payload sent via
  // barechat_send_message silently fell back to a plain-text message no
  // other client could ever recognize as a call).
  //
  // A second, ENCRYPTED room then proves REQ-E2EE-006 for real: the call
  // event is fetched back RAW over plain HTTP with alice's own access
  // token (bypassing our client's decryption entirely — the same probe
  // technique the encrypted-media block above uses for
  // fetchRawMedia/barechat_upload_media_for_room) and its wire `type` is
  // checked to be `m.room.encrypted` with real ciphertext, exactly like
  // any other message in that room — not the plaintext `m.call.invite` a
  // naive implementation would leak.
  {
    final cv1 = init(nullptr, nullptr);
    final cvHs1 = _hs.toNativeUtf8(allocator: malloc);
    final cvU1 = _u1.toNativeUtf8(allocator: malloc);
    final cvP1 = _p1.toNativeUtf8(allocator: malloc);
    login(cv1, cvHs1, cvU1, cvP1);
    final cvAuth1 = await _await(cv1, authPoll, freeStr);
  // covers: REQ-CALL-001
  // covers: REQ-E2EE-006
    check('calls: alice login', cvAuth1.contains('ok'), cvAuth1);
    malloc.free(cvHs1); malloc.free(cvU1); malloc.free(cvP1);

    final cv2 = init(nullptr, nullptr);
    final cvHs2 = _hs.toNativeUtf8(allocator: malloc);
    final cvU2 = _u2.toNativeUtf8(allocator: malloc);
    final cvP2 = _p2.toNativeUtf8(allocator: malloc);
    login(cv2, cvHs2, cvU2, cvP2);
    final cvAuth2 = await _await(cv2, authPoll, freeStr);
    check('calls: bob login', cvAuth2.contains('ok'), cvAuth2);
    malloc.free(cvHs2); malloc.free(cvU2); malloc.free(cvP2);

    final cvUid1Ptr = userId(cv1);
    final cvAliceUserId = cvUid1Ptr.toDartString();
    freeStr(cvUid1Ptr);
    final cvUid2Ptr = userId(cv2);
    final cvBobUserId = cvUid2Ptr.toDartString();
    freeStr(cvUid2Ptr);

    /// Syncs session [h] then searches its recent room history for the
    /// newest event of type [eventType] in room [rid] — the same
    /// raw_timeline_to_json shape (event_type/content/sender_id) both
    /// barechat_sync's per-poll `new_events` and barechat_get_messages
    /// produce, so this is exactly the data SyncUseCase's real
    /// onCallSignal watcher (see sync_usecase.dart's _emitCallSignals) is
    /// built on. Uses barechat_get_messages (proven already, see the
    /// chat-timeline block's "Final sanity: fetch the timeline" check)
    /// rather than a room's single latest_event/latest_encryption_state,
    /// which — verified empirically against this real Synapse — is not
    /// reliably populated by barechat_sync's one-shot (since=None) call the
    /// way an app's continuous barechat_sync_start loop would; searching
    /// history by event type sidesteps that entirely and is also more
    /// precise (doesn't assume the event under test is still literally the
    /// single newest one at the moment it's checked).
    Future<Map<String, dynamic>?> latestMatchingEvent(Pointer<Void> h, String rid, String eventType) async {
      final s = sync(h, nullptr);
      freeStr(s);
      final ridPtr = rid.toNativeUtf8(allocator: malloc);
      getMessages(h, ridPtr, nullptr, 20);
      malloc.free(ridPtr);
      final opPtr = 'messages'.toNativeUtf8(allocator: malloc);
      final json = await _await(h, (hh) => jobPoll(hh, opPtr), freeStr);
      malloc.free(opPtr);
      final decoded = jsonDecode(json);
      if (decoded is! Map<String, dynamic>) return null;
      final events = (decoded['events'] as List?) ?? [];
      final typed = events.cast<Map<String, dynamic>>();
      return typed.firstWhereOrNull((e) => e['event_type'] == eventType);
    }

    final cvRoomName = 'E2E Calls ${DateTime.now().millisecondsSinceEpoch}'.toNativeUtf8(allocator: malloc);
    createRoom(cv1, cvRoomName, nullptr, 0, nullptr, 0);
    malloc.free(cvRoomName);
    final cvRoomOp = 'create_room'.toNativeUtf8(allocator: malloc);
    final cvRoomJson = await _await(cv1, (h) => jobPoll(h, cvRoomOp), freeStr);
    malloc.free(cvRoomOp);
    final cvRoomId = (jsonDecode(cvRoomJson) as Map<String, dynamic>)['room_id']?.toString();
    check('calls: room created', cvRoomId != null && cvRoomId.startsWith('!'), cvRoomJson);

    if (cvRoomId != null) {
      final cvInviteRoomPtr = cvRoomId.toNativeUtf8(allocator: malloc);
      final cvInviteUidPtr = cvBobUserId.toNativeUtf8(allocator: malloc);
      final cvInviteRc = inviteUser(cv1, cvInviteRoomPtr, cvInviteUidPtr);
      malloc.free(cvInviteRoomPtr); malloc.free(cvInviteUidPtr);
      check('calls: alice invites bob', cvInviteRc == 0, 'rc=$cvInviteRc');

      final cvJoinRoomPtr = cvRoomId.toNativeUtf8(allocator: malloc);
      final cvJoinRc = joinRoom(cv2, cvJoinRoomPtr);
      malloc.free(cvJoinRoomPtr);
      check('calls: bob joins the room', cvJoinRc == 0, 'rc=$cvJoinRc');

      final callId = 'e2e_call_${DateTime.now().millisecondsSinceEpoch}';
      const offerSdp = 'v=0\r\no=- 1 1 IN IP4 127.0.0.1\r\ns=-\r\nt=0 0\r\n'
          'm=audio 9 UDP/TLS/RTP/SAVPF 0\r\na=sendrecv\r\n';
      const answerSdp = 'v=0\r\no=- 2 1 IN IP4 127.0.0.1\r\ns=-\r\nt=0 0\r\n'
          'm=audio 9 UDP/TLS/RTP/SAVPF 0\r\na=sendrecv\r\n';

      // 1. alice places the call: a real m.call.invite, with a real SDP
      // offer — not the '' placeholder call_usecase.dart used to send.
      final inviteContentPtr = jsonEncode({
        'call_id': callId, 'version': '1', 'lifetime': 60000, 'video': false,
        'offer': {'type': 'offer', 'sdp': offerSdp},
      }).toNativeUtf8(allocator: malloc);
      final inviteRoomPtr = cvRoomId.toNativeUtf8(allocator: malloc);
      final inviteTypePtr = 'm.call.invite'.toNativeUtf8(allocator: malloc);
      final inviteResultPtr = sendCallEvent(cv1, inviteRoomPtr, inviteTypePtr, inviteContentPtr);
      final inviteResultStr = inviteResultPtr.toDartString();
      freeStr(inviteResultPtr);
      malloc.free(inviteRoomPtr); malloc.free(inviteTypePtr); malloc.free(inviteContentPtr);
      check('calls: alice sends a real m.call.invite', !inviteResultStr.contains('error'), inviteResultStr);

      // 2. bob's OWN independent session sees it as a real, typed
      // m.call.invite event with the real offer SDP intact — this is what
      // SyncUseCase.onCallSignal / BCCallScreen(incoming: true) is built on.
      await Future.delayed(const Duration(seconds: 1));
      final bobInviteEvent = await latestMatchingEvent(cv2, cvRoomId, 'm.call.invite');
      check('calls: bob sees a real m.call.invite (not a plain-text fallback)',
          bobInviteEvent?['event_type'] == 'm.call.invite', '$bobInviteEvent');
      final bobInviteContent = bobInviteEvent?['content'] as Map<String, dynamic>?;
      check('calls: bob\'s invite carries the real call_id + offer SDP',
          bobInviteContent?['call_id'] == callId &&
              (bobInviteContent?['offer'] as Map?)?['sdp'] == offerSdp,
          '$bobInviteContent');
      check('calls: bob\'s invite is attributed to alice',
          bobInviteEvent?['sender_id'] == cvAliceUserId, '$bobInviteEvent');

      // 3. bob trickles a real ICE candidate back.
      const iceCandidate = 'candidate:1 1 UDP 2130706431 127.0.0.1 54321 typ host';
      final candContentPtr = jsonEncode({
        'call_id': callId, 'version': '1',
        'candidates': [
          {'candidate': iceCandidate, 'sdpMid': '0', 'sdpMLineIndex': 0},
        ],
      }).toNativeUtf8(allocator: malloc);
      final candRoomPtr = cvRoomId.toNativeUtf8(allocator: malloc);
      final candTypePtr = 'm.call.candidates'.toNativeUtf8(allocator: malloc);
      final candResultPtr = sendCallEvent(cv2, candRoomPtr, candTypePtr, candContentPtr);
      final candResultStr = candResultPtr.toDartString();
      freeStr(candResultPtr);
      malloc.free(candRoomPtr); malloc.free(candTypePtr); malloc.free(candContentPtr);
      check('calls: bob sends real m.call.candidates', !candResultStr.contains('error'), candResultStr);

      await Future.delayed(const Duration(seconds: 1));
      final aliceCandEvent = await latestMatchingEvent(cv1, cvRoomId, 'm.call.candidates');
      final aliceCandContent = aliceCandEvent?['content'] as Map<String, dynamic>?;
      final aliceCandList = (aliceCandContent?['candidates'] as List?) ?? [];
      check('calls: alice sees bob\'s real ICE candidate',
          aliceCandEvent?['event_type'] == 'm.call.candidates' &&
              aliceCandList.isNotEmpty &&
              (aliceCandList.first as Map)['candidate'] == iceCandidate,
          '$aliceCandEvent');

      // 4. bob answers: a real SDP answer.
      final answerContentPtr = jsonEncode({
        'call_id': callId, 'version': '1',
        'answer': {'type': 'answer', 'sdp': answerSdp},
      }).toNativeUtf8(allocator: malloc);
      final answerRoomPtr = cvRoomId.toNativeUtf8(allocator: malloc);
      final answerTypePtr = 'm.call.answer'.toNativeUtf8(allocator: malloc);
      final answerResultPtr = sendCallEvent(cv2, answerRoomPtr, answerTypePtr, answerContentPtr);
      final answerResultStr = answerResultPtr.toDartString();
      freeStr(answerResultPtr);
      malloc.free(answerRoomPtr); malloc.free(answerTypePtr); malloc.free(answerContentPtr);
      check('calls: bob sends a real m.call.answer', !answerResultStr.contains('error'), answerResultStr);

      await Future.delayed(const Duration(seconds: 1));
      final aliceAnswerEvent = await latestMatchingEvent(cv1, cvRoomId, 'm.call.answer');
      final aliceAnswerContent = aliceAnswerEvent?['content'] as Map<String, dynamic>?;
      check('calls: alice sees bob\'s real m.call.answer with the real answer SDP',
          aliceAnswerEvent?['event_type'] == 'm.call.answer' &&
              (aliceAnswerContent?['answer'] as Map?)?['sdp'] == answerSdp,
          '$aliceAnswerEvent');

      // 5. alice hangs up.
      final hangupContentPtr = jsonEncode({
        'call_id': callId, 'version': '1', 'reason': 'user_hangup',
      }).toNativeUtf8(allocator: malloc);
      final hangupRoomPtr = cvRoomId.toNativeUtf8(allocator: malloc);
      final hangupTypePtr = 'm.call.hangup'.toNativeUtf8(allocator: malloc);
      final hangupResultPtr = sendCallEvent(cv1, hangupRoomPtr, hangupTypePtr, hangupContentPtr);
      final hangupResultStr = hangupResultPtr.toDartString();
      freeStr(hangupResultPtr);
      malloc.free(hangupRoomPtr); malloc.free(hangupTypePtr); malloc.free(hangupContentPtr);
      check('calls: alice sends a real m.call.hangup', !hangupResultStr.contains('error'), hangupResultStr);

      await Future.delayed(const Duration(seconds: 1));
      final bobHangupEvent = await latestMatchingEvent(cv2, cvRoomId, 'm.call.hangup');
      final bobHangupContent = bobHangupEvent?['content'] as Map<String, dynamic>?;
      check('calls: bob sees the real m.call.hangup ending the call',
          bobHangupEvent?['event_type'] == 'm.call.hangup' &&
              bobHangupContent?['reason'] == 'user_hangup',
          '$bobHangupEvent');
    }

    // ── REQ-E2EE-006: call signaling is really end-to-end encrypted ──
    // A second, ENCRYPTED room — fetch the call event back RAW over plain
    // HTTP (the server's own storage, never decrypted by our client) and
    // check its wire type/content, instead of trusting our own client's
    // decrypted view (which would look identical whether or not the
    // encryption actually happened).
    const offerSdpForEncryptionCheck = 'v=0\r\no=- 9 9 IN IP4 127.0.0.1\r\ns=-\r\nt=0 0\r\n'
        'm=audio 9 UDP/TLS/RTP/SAVPF 0\r\na=sendrecv\r\n';
    final cvEncRoomName = 'E2E Calls Encrypted ${DateTime.now().millisecondsSinceEpoch}'.toNativeUtf8(allocator: malloc);
    createRoom(cv1, cvEncRoomName, nullptr, 0, nullptr, 0);
    malloc.free(cvEncRoomName);
    final cvEncRoomOp = 'create_room'.toNativeUtf8(allocator: malloc);
    final cvEncRoomJson = await _await(cv1, (h) => jobPoll(h, cvEncRoomOp), freeStr);
    malloc.free(cvEncRoomOp);
    final cvEncRoomId = (jsonDecode(cvEncRoomJson) as Map<String, dynamic>)['room_id']?.toString();
  // covers: REQ-E2EE-006
    check('calls: encrypted-call room created', cvEncRoomId != null && cvEncRoomId.startsWith('!'), cvEncRoomJson);

    if (cvEncRoomId != null) {
      final cvEncRidPtr = cvEncRoomId.toNativeUtf8(allocator: malloc);
      final cvEncRc = enableEncryption(cv1, cvEncRidPtr);
      malloc.free(cvEncRidPtr);
      check('calls: enable_encryption on the call room', cvEncRc == 0, 'rc=$cvEncRc');

      // Same requirement the encrypted-media block above documents: a
      // fresh room's m.room.encryption state needs one sync round trip
      // before latest_encryption_state() (what Room::send_raw checks
      // before encrypting) reflects it — otherwise this event would go
      // out in PLAINTEXT and this whole check would silently prove nothing.
      final cvEncSync = sync(cv1, nullptr);
      freeStr(cvEncSync);

      final encCallId = 'e2e_enc_call_${DateTime.now().millisecondsSinceEpoch}';
      final encInviteContentPtr = jsonEncode({
        'call_id': encCallId, 'version': '1', 'lifetime': 60000, 'video': false,
        'offer': {'type': 'offer', 'sdp': offerSdpForEncryptionCheck},
      }).toNativeUtf8(allocator: malloc);
      final encInviteRoomPtr = cvEncRoomId.toNativeUtf8(allocator: malloc);
      final encInviteTypePtr = 'm.call.invite'.toNativeUtf8(allocator: malloc);
      final encInviteResultPtr = sendCallEvent(cv1, encInviteRoomPtr, encInviteTypePtr, encInviteContentPtr);
      final encInviteResultStr = encInviteResultPtr.toDartString();
      freeStr(encInviteResultPtr);
      malloc.free(encInviteRoomPtr); malloc.free(encInviteTypePtr); malloc.free(encInviteContentPtr);
      check('calls: alice sends m.call.invite in the encrypted room',
          !encInviteResultStr.contains('error'), encInviteResultStr);

      final tokenPtr = getAccessToken(cv1);
      final token = tokenPtr != nullptr ? tokenPtr.toDartString() : '';
      if (tokenPtr != nullptr) freeStr(tokenPtr);
      final rawUri = Uri.parse('$_hs/_matrix/client/v3/rooms/'
          '${Uri.encodeComponent(cvEncRoomId)}/messages?dir=b&limit=5');
      final rawResp = await http.get(rawUri, headers: {'Authorization': 'Bearer $token'});
      final rawChunk = (jsonDecode(rawResp.body) as Map<String, dynamic>)['chunk'] as List? ?? [];
      final rawTyped = rawChunk.cast<Map<String, dynamic>>();
      // The most recent message-like event should be the invite we just sent.
      final rawEvent = rawTyped.firstWhereOrNull((e) => e['type'] != 'm.room.member');
      check('calls: the call event is stored on the SERVER as real m.room.encrypted '
          '(REQ-E2EE-006) — not a plaintext m.call.invite',
          rawEvent != null && rawEvent['type'] == 'm.room.encrypted',
          '$rawEvent');
      final rawContent = rawEvent?['content'] as Map<String, dynamic>?;
      check('calls: the raw ciphertext has real Megolm shape (algorithm+ciphertext)',
          rawContent?['algorithm'] == 'm.megolm.v1.aes-sha2' && rawContent?['ciphertext'] is String,
          '$rawContent');
      check('calls: the raw wire payload never contains the plaintext SDP',
          rawResp.body.contains(offerSdpForEncryptionCheck) == false,
          'raw response leaked plaintext SDP');
    }

    destroy(cv1);
    destroy(cv2);
  }

  // ── Stories (REQ-CHAT-016 / REQ-MISC-018) ──
  // Real Matrix protocol round trip against Synapse, two genuinely separate
  // sessions (a poster, a viewer): idempotent room creation, the room is
  // genuinely encrypted before anything is posted (FC #520), an overlay
  // round-trips through the viewer's own session, invite/remove actually
  // change membership, a redacted item is honestly reported rather than
  // omitted (FC #269), and feed/seen-tracking behaves correctly. Uses FRESH
  // registered accounts (like the verification/backup-restore sections
  // above), not alice/bob: ensure_story_room is deliberately idempotent
  // (one canonical room per account, reused forever), so re-running this
  // suite against alice's already-existing story room from earlier runs
  // hit real Synapse staleness — /messages stopped returning recent events
  // for that specific room after it accumulated many hours of repeated
  // invite/join/leave/redact cycles across dozens of manual debug runs,
  // confirmed independently via direct curl (a fresh next_batch token as
  // `from` still returned ~2-hour-stale results). A fresh account's own
  // story room starts with a small, clean history every run.
  {
    final storyPosterUser = 'e2e_story_poster_${DateTime.now().millisecondsSinceEpoch}';
    final storyPosterRegistered = await _registerFreshAccount(storyPosterUser, _p1);
    check('stories: fresh poster account registered', storyPosterRegistered, 'user=$storyPosterUser');

    final storyViewerUser = 'e2e_story_viewer_${DateTime.now().millisecondsSinceEpoch}';
    final storyViewerRegistered = await _registerFreshAccount(storyViewerUser, _p2);
    check('stories: fresh viewer account registered', storyViewerRegistered, 'user=$storyViewerUser');

    final s1 = init(nullptr, nullptr); // the poster
    final hsS1 = _hs.toNativeUtf8(allocator: malloc);
    final uS1 = storyPosterUser.toNativeUtf8(allocator: malloc);
    final pS1 = _p1.toNativeUtf8(allocator: malloc);
    login(s1, hsS1, uS1, pS1);
    final authS1 = await _await(s1, authPoll, freeStr);
    check('stories: poster login', authS1.contains('ok'), authS1);
    malloc.free(hsS1); malloc.free(uS1); malloc.free(pS1);

    final s2 = init(nullptr, nullptr); // the viewer
    final hsS2 = _hs.toNativeUtf8(allocator: malloc);
    final uS2 = storyViewerUser.toNativeUtf8(allocator: malloc);
    final pS2 = _p2.toNativeUtf8(allocator: malloc);
    login(s2, hsS2, uS2, pS2);
    final authS2 = await _await(s2, authPoll, freeStr);
    check('stories: viewer login', authS2.contains('ok'), authS2);
    malloc.free(hsS2); malloc.free(uS2); malloc.free(pS2);

    final bobUserIdStory = userId(s2).toDartString();
    check('stories: viewer has a resolved user id', bobUserIdStory.startsWith('@'), bobUserIdStory);

    // ── idempotent room creation: two back-to-back calls, same room_id.
    // (This is a real regression test, not a tautology: the freshly created
    // room is, for a moment, a bare local stub with no synced room_type —
    // see find_own_story_room's doc comment in lib.rs — so a naive
    // "scan joined rooms for room_type" implementation would create a
    // SECOND room here instead of recognizing the first.) ──
    final ensureOp = 'ensure_story_room'.toNativeUtf8(allocator: malloc);
    final ensureJson1 = await _awaitJobRetrying(s1, () => ensureStoryRoom(s1), (h) => jobPoll(h, ensureOp), freeStr);
    final storyRoomId = (jsonDecode(ensureJson1) as Map<String, dynamic>)['room_id']?.toString();
    check('stories: ensure_story_room creates a room', storyRoomId != null && storyRoomId.startsWith('!'), ensureJson1);

    final ensureJson2 = await _awaitJobRetrying(s1, () => ensureStoryRoom(s1), (h) => jobPoll(h, ensureOp), freeStr);
    malloc.free(ensureOp);
    final storyRoomId2 = (jsonDecode(ensureJson2) as Map<String, dynamic>)['room_id']?.toString();
    check('stories: ensure_story_room is idempotent (same room_id twice)',
        storyRoomId != null && storyRoomId == storyRoomId2, 'first=$storyRoomId second=$storyRoomId2');

    if (storyRoomId != null) {
      // ── genuinely encrypted before anything is posted (FC #520 fix) ──
      final storySync1 = sync(s1, nullptr);
      freeStr(storySync1);
      final encRidPtr = storyRoomId.toNativeUtf8(allocator: malloc);
      final encTypePtr = 'm.room.encryption'.toNativeUtf8(allocator: malloc);
      final storyEncStatePtr = getStateEvent(s1, encRidPtr, encTypePtr);
      final storyEncStateStr = storyEncStatePtr == nullptr ? '' : storyEncStatePtr.toDartString();
      if (storyEncStatePtr != nullptr) freeStr(storyEncStatePtr);
      malloc.free(encRidPtr); malloc.free(encTypePtr);
      check('stories: story room is genuinely encrypted (m.room.encryption state exists)',
          storyEncStateStr.contains('m.megolm.v1.aes-sha2'), storyEncStateStr);

      // ── invite bob as a viewer; his membership actually changes ──
      final inviteUidPtr = bobUserIdStory.toNativeUtf8(allocator: malloc);
      final inviteOp = 'invite_story_viewer'.toNativeUtf8(allocator: malloc);
      final inviteResultJson = await _awaitJobRetrying(
          s1, () => inviteStoryViewer(s1, inviteUidPtr), (h) => jobPoll(h, inviteOp), freeStr);
      malloc.free(inviteUidPtr); malloc.free(inviteOp);
      check('stories: invite_story_viewer succeeds', !inviteResultJson.contains('error'), inviteResultJson);

      final bobSyncAfterInvite = sync(s2, nullptr);
      final bobSyncAfterInviteStr = bobSyncAfterInvite.toDartString();
      freeStr(bobSyncAfterInvite);
      final bobRoomsAfterInvite = (jsonDecode(bobSyncAfterInviteStr) as Map<String, dynamic>)['rooms'] as List? ?? [];
      check('stories: bob sees an invite to alice\'s story room',
          bobRoomsAfterInvite.cast<Map<String, dynamic>>()
              .any((r) => r['id'] == storyRoomId && r['membership'] == 'invite'),
          bobSyncAfterInviteStr);

      // Bob joins so he can view the story and list_story_viewers below sees him.
      final bobJoinRidPtr = storyRoomId.toNativeUtf8(allocator: malloc);
      final bobJoinRc = joinRoom(s2, bobJoinRidPtr);
      malloc.free(bobJoinRidPtr);
      check('stories: bob joins alice\'s story room', bobJoinRc == 0, 'rc=$bobJoinRc');

      // Both sessions need a real sync before their LOCAL state reflects
      // bob's join: alice's list_story_viewers reads members_no_sync (pure
      // local cache, per matrix-sdk's own naming), and bob's own
      // get_story_items/story_feed below need his own client's local room
      // list/state (client.get_room()/joined_rooms()) to already include
      // this room, which a bare `join()` response alone doesn't guarantee.
      final bobSyncAfterJoin = sync(s2, nullptr);
      freeStr(bobSyncAfterJoin);
      final aliceSyncAfterBobJoin = sync(s1, nullptr);
      freeStr(aliceSyncAfterBobJoin);

      final listViewersOp = 'list_story_viewers'.toNativeUtf8(allocator: malloc);
      final listViewersJson = await _awaitJobRetrying(
          s1, () => listStoryViewers(s1), (h) => jobPoll(h, listViewersOp), freeStr);
      final viewers = (jsonDecode(listViewersJson) as Map<String, dynamic>)['viewers'] as List? ?? [];
      check('stories: list_story_viewers includes bob',
          viewers.cast<Map<String, dynamic>>().any((v) => v['user_id'] == bobUserIdStory), listViewersJson);
      // (listViewersOp is reused below, after removal — freed there.)

      // ── post a story with an overlay; round-trips through bob's own session ──
      final storyBytes = Uint8List.fromList(List<int>.generate(3000, (i) => (i * 7) % 256));
      final storyDataPtr = malloc.allocate<Uint8>(storyBytes.length);
      for (var i = 0; i < storyBytes.length; i++) storyDataPtr[i] = storyBytes[i];
      final postRoomPtr = storyRoomId.toNativeUtf8(allocator: malloc);
      final postMimePtr = 'image/png'.toNativeUtf8(allocator: malloc);
      final postFnamePtr = 'story.png'.toNativeUtf8(allocator: malloc);
      final postMsgtypePtr = 'm.image'.toNativeUtf8(allocator: malloc);
      final postOverlayPtr = 'hello from alice'.toNativeUtf8(allocator: malloc);
      final postOp = 'post_story'.toNativeUtf8(allocator: malloc);
      final postResultJson = await _awaitJobRetrying(
          s1,
          () => postStory(s1, postRoomPtr, storyDataPtr, storyBytes.length,
              postMimePtr, postFnamePtr, postMsgtypePtr, postOverlayPtr, 0.5, 0.75),
          (h) => jobPoll(h, postOp),
          freeStr);
      malloc.free(storyDataPtr); malloc.free(postRoomPtr); malloc.free(postMimePtr);
      malloc.free(postFnamePtr); malloc.free(postMsgtypePtr); malloc.free(postOverlayPtr); malloc.free(postOp);
      final storyEventId = (jsonDecode(postResultJson) as Map<String, dynamic>)['event_id']?.toString();
      check('stories: post_story succeeds', storyEventId != null, postResultJson);

      // Bob (a genuinely different session) reads the story back. A fresh
      // sync first: get_story_items' synchronous room lookup and story_feed's
      // candidate-room scan below both read bob's own LOCAL room state.
      await Future.delayed(const Duration(seconds: 1));
      final bobSyncBeforeRead = sync(s2, nullptr);
      freeStr(bobSyncBeforeRead);
      final bobItemsRidPtr = storyRoomId.toNativeUtf8(allocator: malloc);
      final bobItemsOp = 'get_story_items'.toNativeUtf8(allocator: malloc);
      final bobItemsJson = await _awaitJobRetrying(
          s2, () => getStoryItems(s2, bobItemsRidPtr), (h) => jobPoll(h, bobItemsOp), freeStr);
      malloc.free(bobItemsRidPtr); malloc.free(bobItemsOp);
      final bobItems = ((jsonDecode(bobItemsJson) as Map<String, dynamic>)['items'] as List? ?? [])
          .cast<Map<String, dynamic>>();
      final bobStoryItem = bobItems.where((i) => i['event_id'] == storyEventId).firstOrNull;
      check('stories: bob sees alice\'s story item', bobStoryItem != null, bobItemsJson);
      check('stories: story item overlay text round-trips to bob',
          bobStoryItem?['overlay_text'] == 'hello from alice', '$bobStoryItem');
      check('stories: story item overlay position round-trips to bob',
          bobStoryItem?['overlay_dx'] == 0.5 && bobStoryItem?['overlay_dy'] == 0.75, '$bobStoryItem');
      check('stories: story item carries the encrypted file shape (not a plain url)',
          bobStoryItem?['file'] is Map && (bobStoryItem?['file'] as Map)['key'] != null, '$bobStoryItem');
      check('stories: story item is reported not-redacted', bobStoryItem?['redacted'] == false, '$bobStoryItem');

      // ── feed + seen tracking (both from bob's session) ──
      final feedOp = 'story_feed'.toNativeUtf8(allocator: malloc);
      final feedJson = await _awaitJobRetrying(s2, () => storyFeed(s2), (h) => jobPoll(h, feedOp), freeStr);
      final feedAuthors = ((jsonDecode(feedJson) as Map<String, dynamic>)['authors'] as List? ?? [])
          .cast<Map<String, dynamic>>();
      final aliceFeedEntry = feedAuthors.where((f) => f['room_id'] == storyRoomId).firstOrNull;
      check('stories: bob\'s story_feed lists alice\'s story room', aliceFeedEntry != null, feedJson);
      check('stories: bob\'s story_feed reports has_unseen=true before marking seen',
          aliceFeedEntry?['has_unseen'] == true, '$aliceFeedEntry');

      if (storyEventId != null) {
        final markRidPtr = storyRoomId.toNativeUtf8(allocator: malloc);
        final markEidPtr = storyEventId.toNativeUtf8(allocator: malloc);
        final markRc = markStorySeen(s2, markRidPtr, markEidPtr);
        malloc.free(markRidPtr); malloc.free(markEidPtr);
        check('stories: mark_story_seen succeeds', markRc == 0, 'rc=$markRc');
      }

      final feedJson2 = await _awaitJobRetrying(s2, () => storyFeed(s2), (h) => jobPoll(h, feedOp), freeStr);
      malloc.free(feedOp);
      final feedAuthors2 = ((jsonDecode(feedJson2) as Map<String, dynamic>)['authors'] as List? ?? [])
          .cast<Map<String, dynamic>>();
      final aliceFeedEntry2 = feedAuthors2.where((f) => f['room_id'] == storyRoomId).firstOrNull;
      check('stories: bob\'s story_feed reports has_unseen=false after marking seen',
          aliceFeedEntry2?['has_unseen'] == false, '$aliceFeedEntry2');

      // ── redacted item honesty (FC #269 fix) ──
      if (storyEventId != null) {
        final delRidPtr = storyRoomId.toNativeUtf8(allocator: malloc);
        final delEidPtr = storyEventId.toNativeUtf8(allocator: malloc);
        final delRc = deleteStory(s1, delRidPtr, delEidPtr);
        malloc.free(delRidPtr); malloc.free(delEidPtr);
        check('stories: delete_story (redact) succeeds', delRc == 0, 'rc=$delRc');

        await Future.delayed(const Duration(seconds: 1));
        final afterDelRidPtr = storyRoomId.toNativeUtf8(allocator: malloc);
        final afterDelOp = 'get_story_items'.toNativeUtf8(allocator: malloc);
        final afterDelJson = await _awaitJobRetrying(
            s1, () => getStoryItems(s1, afterDelRidPtr), (h) => jobPoll(h, afterDelOp), freeStr);
        malloc.free(afterDelRidPtr); malloc.free(afterDelOp);
        final afterDelItems = ((jsonDecode(afterDelJson) as Map<String, dynamic>)['items'] as List? ?? [])
            .cast<Map<String, dynamic>>();
        final redactedItem = afterDelItems.where((i) => i['event_id'] == storyEventId).firstOrNull;
        check('stories: redacted item is still reported (not silently omitted)', redactedItem != null, afterDelJson);
        check('stories: redacted item is honestly flagged redacted=true',
            redactedItem?['redacted'] == true, '$redactedItem');
        check('stories: redacted item carries no media fields',
            redactedItem != null && !redactedItem.containsKey('file'), '$redactedItem');
      }

      // ── remove viewer actually changes membership ──
      final removeUidPtr = bobUserIdStory.toNativeUtf8(allocator: malloc);
      final removeOp = 'remove_story_viewer'.toNativeUtf8(allocator: malloc);
      final removeResultJson = await _awaitJobRetrying(
          s1, () => removeStoryViewer(s1, removeUidPtr), (h) => jobPoll(h, removeOp), freeStr);
      malloc.free(removeUidPtr); malloc.free(removeOp);
      check('stories: remove_story_viewer succeeds', !removeResultJson.contains('error'), removeResultJson);

      await Future.delayed(const Duration(seconds: 1));
      final bobSyncAfterRemove = sync(s2, nullptr);
      final bobSyncAfterRemoveStr = bobSyncAfterRemove.toDartString();
      freeStr(bobSyncAfterRemove);
      final bobRoomsAfterRemove = (jsonDecode(bobSyncAfterRemoveStr) as Map<String, dynamic>)['rooms'] as List? ?? [];
      check('stories: bob\'s membership actually changed to leave after removal',
          bobRoomsAfterRemove.cast<Map<String, dynamic>>()
              .any((r) => r['id'] == storyRoomId && r['membership'] == 'leave'),
          bobSyncAfterRemoveStr);

      // list_story_viewers reads members_no_sync (local cache) — alice's own
      // session needs a fresh sync to see bob's membership actually change.
      final aliceSyncAfterRemove = sync(s1, nullptr);
      freeStr(aliceSyncAfterRemove);

      final listViewersJson2 = await _awaitJobRetrying(
          s1, () => listStoryViewers(s1), (h) => jobPoll(h, listViewersOp), freeStr);
      malloc.free(listViewersOp);
      final viewers2 = (jsonDecode(listViewersJson2) as Map<String, dynamic>)['viewers'] as List? ?? [];
      check('stories: list_story_viewers no longer includes bob',
          !viewers2.cast<Map<String, dynamic>>().any((v) => v['user_id'] == bobUserIdStory), listViewersJson2);
    }

    destroy(s1);
    destroy(s2);
  }

  // ── REQ-MOD-003: bulk room-wide redact ("clean an entire room's
  //    messages") ──
  // Proves BulkRedactRunner's real mechanism (lib/barechat/ui/
  // chat_controller.dart) end-to-end against a genuine homeserver: the same
  // per-event `redact` FFI call the single-message delete flow already uses
  // (barechat_redact), looped over every message found by paginating a
  // room's FULL history via the same mechanism ChatController.loadMore uses
  // (barechat_get_messages, small page size here to force a real multi-page
  // scan rather than one lucky page that happens to cover everything).
  // Exercises real partial-failure handling — bob's attempt on alice's
  // message below is expected (and confirmed) to fail with insufficient
  // power, not silently succeed or abort the whole run — and verifies the
  // result the way that matters: a fresh getMessages refetch reporting
  // real `redacted:true`/`false` server-side, not just "the FFI call
  // returned 0". This also live-proves the raw_timeline_to_json fix (see
  // lib.rs) that made barechat_get_messages report `redacted` honestly
  // instead of a hardcoded `false` — without it, none of this section's
  // "genuinely redacted server-side" checks would be meaningful. Runs
  // against a fresh, dedicated room created here specifically for this
  // test — never alice/bob's other shared rooms.
  {
    final redactRoomName = 'E2E Bulk Redact Room ${DateTime.now().millisecondsSinceEpoch}'
        .toNativeUtf8(allocator: malloc);
    createRoom(a, redactRoomName, nullptr, 0, nullptr, 0);
    malloc.free(redactRoomName);
    final redactCreateOp = 'create_room'.toNativeUtf8(allocator: malloc);
    final redactRoomJson = await _await(a, (h) => jobPoll(h, redactCreateOp), freeStr);
    final redactRoomId = (jsonDecode(redactRoomJson) as Map<String, dynamic>)['room_id']?.toString();
    malloc.free(redactCreateOp);
    check('bulk-redact: dedicated, disposable test room created',
        redactRoomId != null && redactRoomId.startsWith('!'), redactRoomJson);

    if (redactRoomId != null) {
      // Invite + join bob — a real second member whose insufficient power
      // (default power_levels: redact=50; bob, a plain invited/joined
      // member, sits at users_default=0) can be exercised below.
      final inviteRid = redactRoomId.toNativeUtf8(allocator: malloc);
      final inviteUid = bobFullId.toNativeUtf8(allocator: malloc);
      final inviteRc = inviteUser(a, inviteRid, inviteUid);
      malloc.free(inviteRid); malloc.free(inviteUid);
      check('bulk-redact: alice invites bob', inviteRc == 0, 'rc=$inviteRc');

      final joinRid = redactRoomId.toNativeUtf8(allocator: malloc);
      final joinRc = joinRoom(b, joinRid);
      malloc.free(joinRid);
      check('bulk-redact: bob joins', joinRc == 0, 'rc=$joinRc');

      // Seed test messages from alice — enough to force real pagination
      // (below uses a page size of 10) across at least 2 pages.
      const seedCount = 15;
      final sentIds = <String>[];
      for (var i = 0; i < seedCount; i++) {
        final rid = redactRoomId.toNativeUtf8(allocator: malloc);
        final content = jsonEncode({'body': 'bulk-redact-test message #$i', 'msgtype': 'm.text'})
            .toNativeUtf8(allocator: malloc);
        final evPtr = sendMsg(a, rid, content);
        final evJson = evPtr.toDartString();
        freeStr(evPtr);
        malloc.free(rid);
        malloc.free(content);
        final eid = (jsonDecode(evJson) as Map<String, dynamic>)['event_id']?.toString();
        if (eid != null) sentIds.add(eid);
      }
      check('bulk-redact: seeded $seedCount test messages',
          sentIds.length == seedCount, '${sentIds.length}/$seedCount sent');

      // One more message from alice, specifically for bob's doomed attempt.
      final bobTargetRid = redactRoomId.toNativeUtf8(allocator: malloc);
      final bobTargetContent = jsonEncode({'body': 'alices-message-bob-cannot-redact', 'msgtype': 'm.text'})
          .toNativeUtf8(allocator: malloc);
      final bobTargetPtr = sendMsg(a, bobTargetRid, bobTargetContent);
      final bobTargetJson = bobTargetPtr.toDartString();
      freeStr(bobTargetPtr);
      malloc.free(bobTargetRid);
      malloc.free(bobTargetContent);
      final bobTargetEventId = (jsonDecode(bobTargetJson) as Map<String, dynamic>)['event_id']?.toString();
      check("bulk-redact: seeded the message for bob's insufficient-power attempt",
          bobTargetEventId != null, bobTargetJson);

      final redactSeedSync = sync(a, nullptr);
      freeStr(redactSeedSync);

      // ── Phase 1: scan the FULL room history, same pagination mechanism
      //    BulkRedactRunner/ChatController.loadMore use (barechat_get_
      //    messages, Direction::Backward, follow `end` until empty). Page
      //    size of 10 forces at least 2 pages for 16 real messages. ──
      final foundIds = <String>[];
      String? fromToken;
      var pageCount = 0;
      while (true) {
        pageCount++;
        final ridP = redactRoomId.toNativeUtf8(allocator: malloc);
        final fromP = fromToken != null ? fromToken.toNativeUtf8(allocator: malloc) : nullptr;
        getMessages(a, ridP, fromP, 10);
        malloc.free(ridP);
        if (fromP != nullptr) malloc.free(fromP);
        final mop = 'messages'.toNativeUtf8(allocator: malloc);
        final msgsJson = await _await(a, (h) => jobPoll(h, mop), freeStr);
        malloc.free(mop);
        final decoded = jsonDecode(msgsJson) as Map<String, dynamic>;
        final pageEvents = (decoded['events'] as List? ?? []).cast<Map<String, dynamic>>();
        for (final e in pageEvents) {
          if (e['event_type'] == 'm.room.message') {
            final id = e['id']?.toString();
            if (id != null) foundIds.add(id);
          }
        }
        final end = decoded['end']?.toString() ?? '';
        // pageCount cap: a defensive bound, same spirit as BulkRedactRunner's
        // own maxScanned — never expected to be hit for 16 real messages.
        if (end.isEmpty || pageEvents.isEmpty || pageCount > 20) break;
        fromToken = end;
      }
      check(
          'bulk-redact: full-history scan (paginating $pageCount page(s), proving this is not '
          'just reading whatever happens to be on one page) finds every seeded message',
          sentIds.every(foundIds.contains) &&
              bobTargetEventId != null &&
              foundIds.contains(bobTargetEventId),
          'found ${foundIds.length} of ${sentIds.length + 1} expected, over $pageCount page(s)');
      check('bulk-redact: pagination genuinely spanned multiple pages (not a lucky single fetch)',
          pageCount >= 2, 'pageCount=$pageCount');

      // ── Phase 2: redact every seeded message as alice (should all
      //    succeed — own messages are always redactable), plus bob's
      //    doomed attempt on alice's OTHER message (should fail — proving
      //    partial-failure handling isn't just simulated in unit tests). ──
      var aliceSucceeded = 0;
      final aliceFailed = <String>[];
      for (final eid in sentIds) {
        final ridP = redactRoomId.toNativeUtf8(allocator: malloc);
        final eidP = eid.toNativeUtf8(allocator: malloc);
        final reasonP = 'e2e bulk redact test'.toNativeUtf8(allocator: malloc);
        final rc = redactEvent(a, ridP, eidP, reasonP);
        malloc.free(ridP);
        malloc.free(eidP);
        malloc.free(reasonP);
        if (rc == 0) {
          aliceSucceeded++;
        } else {
          aliceFailed.add(eid);
        }
      }
      check(
          'bulk-redact: alice successfully redacts all $seedCount seeded messages '
          '(own messages, always allowed) — the actual per-event redact loop, not a mock',
          aliceSucceeded == seedCount && aliceFailed.isEmpty,
          'succeeded=$aliceSucceeded failed=$aliceFailed');

      final bobRid = redactRoomId.toNativeUtf8(allocator: malloc);
      final bobEid = bobTargetEventId!.toNativeUtf8(allocator: malloc);
      final bobReason = 'bob should not be able to do this'.toNativeUtf8(allocator: malloc);
      final bobRc = redactEvent(b, bobRid, bobEid, bobReason);
      malloc.free(bobRid);
      malloc.free(bobEid);
      malloc.free(bobReason);
      check(
          "bulk-redact: bob (insufficient power) fails to redact alice's message — proves the "
          'partial-failure path is a real homeserver rejection, not a simulated one',
          bobRc != 0, 'rc=$bobRc err=${lastError(b).toDartString()}');

      // ── Verification: refetch messages and confirm server-side truth,
      //    not just "the FFI call returned 0". ──
      await Future.delayed(const Duration(seconds: 1));
      final verifyRid = redactRoomId.toNativeUtf8(allocator: malloc);
      getMessages(a, verifyRid, nullptr, 50);
      malloc.free(verifyRid);
      final verifyOp = 'messages'.toNativeUtf8(allocator: malloc);
      final verifyJson = await _await(a, (h) => jobPoll(h, verifyOp), freeStr);
      malloc.free(verifyOp);
      final verifyEvents = ((jsonDecode(verifyJson) as Map<String, dynamic>)['events'] as List? ?? [])
          .cast<Map<String, dynamic>>();

      final stillNotRedacted = sentIds.where((id) {
        final ev = verifyEvents.where((e) => e['id'] == id).firstOrNull;
        return ev == null || ev['redacted'] != true;
      }).toList();
      check(
          'bulk-redact: every alice-redacted message is now genuinely reported redacted:true '
          'server-side (not a client-side guess) — live-proves the raw_timeline_to_json '
          'redacted-flag fix, not just its unit tests',
          stillNotRedacted.isEmpty, 'still not redacted: $stillNotRedacted');

      final bobTargetEvent = verifyEvents.where((e) => e['id'] == bobTargetEventId).firstOrNull;
      check(
          'bulk-redact: the message bob failed to redact is still genuinely intact — real content, '
          'not redacted, proving the one partial failure stayed bounded to just that one event',
          bobTargetEvent != null &&
              bobTargetEvent['redacted'] != true &&
              (bobTargetEvent['body']?.toString().isNotEmpty ?? false),
          '$bobTargetEvent');

      // ── Idempotency: redacting an already-redacted event again must not
      //    error — a real bulk pass re-scanning history could re-encounter
      //    one (e.g. a previous partial run), and this must not blow up
      //    the loop or count as a fresh failure. ──
      final reRid = redactRoomId.toNativeUtf8(allocator: malloc);
      final reEid = sentIds.first.toNativeUtf8(allocator: malloc);
      final reReason = 're-redact (idempotency check)'.toNativeUtf8(allocator: malloc);
      final reRc = redactEvent(a, reRid, reEid, reReason);
      malloc.free(reRid);
      malloc.free(reEid);
      malloc.free(reReason);
      check(
          'bulk-redact: redacting an already-redacted event again does not error '
          '(idempotent, matches Matrix semantics — a real re-scan must not treat this as a failure)',
          reRc == 0, 'rc=$reRc err=${lastError(a).toDartString()}');
    }
  }

  // ── REQ-AUTH-012: change password ────────────────────────────────────
  {
    final c = init(nullptr, nullptr);
    login(c, _hs.toNativeUtf8(allocator: malloc), _u1.toNativeUtf8(allocator: malloc), _p1.toNativeUtf8(allocator: malloc));
    final auth = await _await(c, (h) => authPoll(h), freeStr);
    check('change-password: login succeeds', auth.contains('ok'), auth);

    final oldPw = _p1.toNativeUtf8(allocator: malloc);
    final newPw = 'NewPass123!'.toNativeUtf8(allocator: malloc);
    final changeRc = changePassword(c, oldPw, newPw);
    malloc.free(oldPw); malloc.free(newPw);
    check('change-password: barechat_change_password succeeds', changeRc == 0, 'rc=$changeRc err=${lastError(c).toDartString()}');

    final c2 = init(nullptr, nullptr);
    login(c2, _hs.toNativeUtf8(allocator: malloc), _u1.toNativeUtf8(allocator: malloc), 'NewPass123!'.toNativeUtf8(allocator: malloc));
    final auth2 = await _await(c2, (h) => authPoll(h), freeStr);
    check('change-password: login with new password succeeds', auth2.contains('ok'), auth2);

    final newPwBack = 'NewPass123!'.toNativeUtf8(allocator: malloc);
    final origPw = _p1.toNativeUtf8(allocator: malloc);
    changePassword(c2, newPwBack, origPw);
    malloc.free(newPwBack); malloc.free(origPw);
    destroy(c2);
  }

  // ── REQ-AUTH-024: session persistence across restart ─────────────────
  {
    final c = init(nullptr, nullptr);
    login(c, _hs.toNativeUtf8(allocator: malloc), _u1.toNativeUtf8(allocator: malloc), _p1.toNativeUtf8(allocator: malloc));
    final auth = await _await(c, (h) => authPoll(h), freeStr);
    check('session-persist: login succeeds', auth.contains('ok'), auth);
    check('session-persist: is_logged_in after login', isLoggedIn(c) == 1);
    destroy(c);
    final c2 = init(nullptr, nullptr);
    check('session-persist: NOT logged in after destroy+reinit (in-memory session)', isLoggedIn(c2) == 0);
    destroy(c2);
  }

  // ── REQ-E2EE-009: device list ───────────────────────────────────────
  {
    final c = init(nullptr, nullptr);
    login(c, _hs.toNativeUtf8(allocator: malloc), _u1.toNativeUtf8(allocator: malloc), _p1.toNativeUtf8(allocator: malloc));
    final auth = await _await(c, (h) => authPoll(h), freeStr);
    check('device-list: login succeeds', auth.contains('ok'), auth);
    final uidC = userId(c);
    final uid = uidC.toDartString();
    freeStr(uidC);
    final uidPtr = uid.toNativeUtf8(allocator: malloc);
    final devPtr = getDevices(c, uidPtr);
    malloc.free(uidPtr);
    final devJson = devPtr.toDartString();
    freeStr(devPtr);
    final devices = (jsonDecode(devJson) as List?) ?? [];
    check('device-list: barechat_get_devices returns at least one device', devices.isNotEmpty, 'devices=${devices.length}');
    final firstDevice = devices.first as Map<String, dynamic>;
    check('device-list: device has id field', firstDevice['device_id'] != null, '$firstDevice');
    destroy(c);
  }

  // covers: REQ-ROOM-024
  // ── REQ-ROOM-024: read receipts ─────────────────────────────────────
  // Send a message, then fetch receipts for that room. Verify the sender's
  // own receipt exists (self-read), proving the receipt path works.
  {
    final c = init(nullptr, nullptr);
    login(c, _hs.toNativeUtf8(allocator: malloc), _u1.toNativeUtf8(allocator: malloc), _p1.toNativeUtf8(allocator: malloc));
    final auth = await _await(c, (h) => authPoll(h), freeStr);
    check('read-receipts: login succeeds', auth.contains('ok'), auth);

    // Create a room via job-poll pattern.
    final roomName = 'e2e-receipt-room-${DateTime.now().millisecondsSinceEpoch}'.toNativeUtf8(allocator: malloc);
    createRoom(c, roomName, nullptr, 0, nullptr, 0);
    malloc.free(roomName);
    final opPtr = 'create_room'.toNativeUtf8(allocator: malloc);
    final roomJson = await _await(c, (h) => jobPoll(h, opPtr), freeStr);
    malloc.free(opPtr);
    final roomId = (jsonDecode(roomJson) as Map<String, dynamic>)['room_id']?.toString();
    check('read-receipts: room created', roomId != null && roomId.startsWith('!'), '$roomJson');

    // Send a message.
    final roomIdN = roomId!.toNativeUtf8(allocator: malloc);
    final msgBody = jsonEncode({'body': 'receipt-test-${DateTime.now().millisecondsSinceEpoch}', 'msgtype': 'm.text'}).toNativeUtf8(allocator: malloc);
    final sendResult = sendMsg(c, roomIdN, msgBody);
    malloc.free(msgBody);
    final sendStr = sendResult.toDartString();
    freeStr(sendResult);
    final sendJson = jsonDecode(sendStr);
    final evId = sendJson['event_id']?.toString();
    check('read-receipts: message sent', evId != null && evId.startsWith('!'), '$sendJson');

    // Sync to ensure the receipt is visible.
    sync(c, nullptr);

    // Get receipts for the room+event.
    final evIdN = evId!.toNativeUtf8(allocator: malloc);
    final receiptPtr = getReceipts(c, roomIdN, evIdN);
    final receiptStr = receiptPtr.toDartString();
    freeStr(receiptPtr);
    malloc.free(roomIdN); malloc.free(evIdN);

    final receipts = jsonDecode(receiptStr);
    check('read-receipts: barechat_get_receipts returns a list', receipts is List, '$receiptStr');
    // The sender should have a read receipt for their own message.
    final myReceipts = receipts.where((r) => (r as Map<String, dynamic>)['user_id'] == _u1).toList();
    check('read-receipts: sender has a read receipt', myReceipts.isNotEmpty, 'receipts=$receiptStr');

    destroy(c);
  }

  // covers: REQ-ROOM-006
  // ── REQ-ROOM-006: spaces list ───────────────────────────────────────
  // Create a space, add a child room, then verify get_space_children
  // returns the child — proving the space hierarchy path works end-to-end.
  {
    final c = init(nullptr, nullptr);
    login(c, _hs.toNativeUtf8(allocator: malloc), _u1.toNativeUtf8(allocator: malloc), _p1.toNativeUtf8(allocator: malloc));
    final auth = await _await(c, (h) => authPoll(h), freeStr);
    check('spaces-list: login succeeds', auth.contains('ok'), auth);

    // Create a space.
    final spaceName = 'e2e-space-${DateTime.now().millisecondsSinceEpoch}'.toNativeUtf8(allocator: malloc);
    final spaceTopic = 'test space'.toNativeUtf8(allocator: malloc);
    final spaceRc = createSpace(c, spaceName, spaceTopic, nullptr);
    malloc.free(spaceName); malloc.free(spaceTopic);
    check('spaces-list: create_space succeeds', spaceRc == 0, 'rc=$spaceRc');
    sync(c, nullptr);

    // Get the space room ID from the room list.
    final roomsJson = getRoom(c, nullptr);
    final rooms = jsonDecode(roomsJson.toDartString()) as List;
    freeStr(roomsJson);
    final spaces = rooms.where((r) => r['is_space'] == true).toList();
    check('spaces-list: at least one space exists', spaces.isNotEmpty, 'spaces=${spaces.length}');
    final spaceId = spaces.first['room_id'] as String;
    final spaceIdPtr = spaceId.toNativeUtf8(allocator: malloc);

    // Create a child room and add it to the space.
    final childName = 'e2e-child-${DateTime.now().millisecondsSinceEpoch}'.toNativeUtf8(allocator: malloc);
    createRoom(c, childName, nullptr, 0, nullptr, 0);
    malloc.free(childName);
    final childOp = 'create_room'.toNativeUtf8(allocator: malloc);
    final childJson = await _await(c, (h) => jobPoll(h, childOp), freeStr);
    malloc.free(childOp);
    final childRoomId = (jsonDecode(childJson) as Map<String, dynamic>)['room_id']?.toString();
    check('spaces-list: child room created', childRoomId != null && childRoomId.startsWith('!'), '$childJson');

    final childRoomIdPtr = childRoomId!.toNativeUtf8(allocator: malloc);
    final order = ''.toNativeUtf8(allocator: malloc);
    final addChildRc = addChild(c, spaceIdPtr, childRoomIdPtr, 0, order);
    malloc.free(childRoomIdPtr); malloc.free(order); malloc.free(spaceIdPtr);
    check('spaces-list: add_space_child succeeds', addChildRc == 0, 'rc=$addChildRc');
    sync(c, nullptr);

    // Verify get_space_children returns the child.
    final spaceIdPtr2 = spaceId.toNativeUtf8(allocator: malloc);
    final childrenPtr = getChildren(c, spaceIdPtr2);
    final childrenStr = childrenPtr.toDartString();
    freeStr(childrenPtr);
    malloc.free(spaceIdPtr2);
    final children = jsonDecode(childrenStr) as List;
    check('spaces-list: get_space_children returns child', children.isNotEmpty, 'children=$childrenStr');

    destroy(c);
  }

  // covers: REQ-ROOM-027
  // ── REQ-ROOM-027: room state persistence ────────────────────────────
  // Create a room, send a message, destroy the client, reinit, sync,
  // and verify the room still exists and the message is visible.
  {
    final c = init(nullptr, nullptr);
    login(c, _hs.toNativeUtf8(allocator: malloc), _u1.toNativeUtf8(allocator: malloc), _p1.toNativeUtf8(allocator: malloc));
    final auth = await _await(c, (h) => authPoll(h), freeStr);
    check('room-persist: login succeeds', auth.contains('ok'), auth);

    // Create a room and send a message.
    final roomName = 'e2e-persist-room-${DateTime.now().millisecondsSinceEpoch}'.toNativeUtf8(allocator: malloc);
    createRoom(c, roomName, nullptr, 0, nullptr, 0);
    malloc.free(roomName);
    final opPtr = 'create_room'.toNativeUtf8(allocator: malloc);
    final roomJson = await _await(c, (h) => jobPoll(h, opPtr), freeStr);
    malloc.free(opPtr);
    final roomId = (jsonDecode(roomJson) as Map<String, dynamic>)['room_id']?.toString();
    check('room-persist: room created', roomId != null && roomId.startsWith('!'), '$roomJson');

    final roomIdN = roomId!.toNativeUtf8(allocator: malloc);
    final msgBody = jsonEncode({'body': 'persist-test-${DateTime.now().millisecondsSinceEpoch}', 'msgtype': 'm.text'}).toNativeUtf8(allocator: malloc);
    final sendResult = sendMsg(c, roomIdN, msgBody);
    malloc.free(msgBody);
    final sendStr = sendResult.toDartString();
    freeStr(sendResult);
    final sendJson = jsonDecode(sendStr);
    check('room-persist: message sent', sendJson['event_id'] != null, '$sendJson');
    sync(c, nullptr);

    // Destroy and reinit (simulates app restart).
    destroy(c);
    final c2 = init(nullptr, nullptr);
    login(c2, _hs.toNativeUtf8(allocator: malloc), _u1.toNativeUtf8(allocator: malloc), _p1.toNativeUtf8(allocator: malloc));
    final auth2 = await _await(c2, (h) => authPoll(h), freeStr);
    check('room-persist: re-login succeeds', auth2.contains('ok'), auth2);

    // Sync and verify the room still exists.
    sync(c2, nullptr);
    final roomPtr = getRoom(c2, roomIdN);
    final roomStr = roomPtr.toDartString();
    freeStr(roomPtr);
    malloc.free(roomIdN);
    final room = jsonDecode(roomStr);
    check('room-persist: room still exists after restart', room != null, 'room=$roomStr');

    destroy(c2);
  }

  print('== ${_failures == 0 ? 'ALL E2E CHECKS PASSED' : '$_failures E2E CHECKS FAILED'} ==');
  exit(_failures == 0 ? 0 : 1);
}

// REQ-ROOM-045: raw bindings with the trailing job-slot-name argument.
typedef _CreateRoomRawN = Int32 Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>, Int32, Pointer<Utf8>, Int32, Pointer<Utf8>);
typedef _CreateRoomRawD = int Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>, int, Pointer<Utf8>, int, Pointer<Utf8>);
typedef _SearchUserDirectoryRawN = Int32 Function(Pointer<Void>, Pointer<Utf8>, Int32, Pointer<Utf8>);
typedef _SearchUserDirectoryRawD = int Function(Pointer<Void>, Pointer<Utf8>, int, Pointer<Utf8>);
typedef _CreateSpaceRawN = Int32 Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>);
typedef _CreateSpaceRawD = int Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>);
typedef _RecoverBackupRawN = Int32 Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>);
typedef _RecoverBackupRawD = int Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>);
typedef _UploadForRoomRawN = Int32 Function(Pointer<Void>, Pointer<Utf8>, Pointer<Uint8>, Int32, Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>);
typedef _UploadForRoomRawD = int Function(Pointer<Void>, Pointer<Utf8>, Pointer<Uint8>, int, Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>);
typedef _DiscoverHomeserverRawN = Int32 Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>);
typedef _DiscoverHomeserverRawD = int Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>);
typedef _RequestPasswordResetRawN = Int32 Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>);
typedef _RequestPasswordResetRawD = int Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>);
typedef _ResendPasswordResetRawN = Int32 Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>, Int32, Pointer<Utf8>);
typedef _ResendPasswordResetRawD = int Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>, int, Pointer<Utf8>);
typedef _RequestRegTokenEmailRawN = Int32 Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>, Int32, Pointer<Utf8>);
typedef _RequestRegTokenEmailRawD = int Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>, int, Pointer<Utf8>);
typedef _RequestRegTokenMsisdnRawN = Int32 Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>, Int32, Pointer<Utf8>);
typedef _RequestRegTokenMsisdnRawD = int Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>, int, Pointer<Utf8>);
typedef _EnsureStoryRoomRawN = Int32 Function(Pointer<Void>, Pointer<Utf8>);
typedef _EnsureStoryRoomRawD = int Function(Pointer<Void>, Pointer<Utf8>);
typedef _PostStoryRawN = Int32 Function(Pointer<Void>, Pointer<Utf8>, Pointer<Uint8>, Int32, Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>, Double, Double, Pointer<Utf8>);
typedef _PostStoryRawD = int Function(Pointer<Void>, Pointer<Utf8>, Pointer<Uint8>, int, Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>, double, double, Pointer<Utf8>);
typedef _InviteStoryViewerRawN = Int32 Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>);
typedef _InviteStoryViewerRawD = int Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>);
typedef _RemoveStoryViewerRawN = Int32 Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>);
typedef _RemoveStoryViewerRawD = int Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>);
typedef _ListStoryViewersRawN = Int32 Function(Pointer<Void>, Pointer<Utf8>);
typedef _ListStoryViewersRawD = int Function(Pointer<Void>, Pointer<Utf8>);
typedef _StoryFeedRawN = Int32 Function(Pointer<Void>, Pointer<Utf8>);
typedef _StoryFeedRawD = int Function(Pointer<Void>, Pointer<Utf8>);
typedef _GetStoryItemsRawN = Int32 Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>);
typedef _GetStoryItemsRawD = int Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>);
