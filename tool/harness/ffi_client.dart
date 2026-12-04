// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// A small, independent `barechat_core` FFI client, one instance per
/// participant.
///
/// This is a deliberate re-derivation of a SUBSET of the bindings already
/// declared in `tool/e2e_server_check.dart` (init/login/room/send/sync/
/// encryption/devices), not a port of that file. Reasons this is a subset
/// and not a shared library:
///   - e2e_server_check.dart declares its FFI typedefs and calls them all
///     inline inside one `main()`; there is no exported symbol this file
///     could `import`.
///   - Turning it into a shared, importable binding layer both tools use is
///     real work (see this harness's report for what that migration would
///     take) and was out of scope for this pass.
/// The C ABI itself (function names/signatures) is identical and kept in
/// sync project-wide by scripts/check_raw_ffi_arity.py, so these typedefs
/// are not a second source of truth for the ABI shape — only for which
/// subset of it this harness calls.
///
/// The critical property for the two-party scenario: each [ApiClient] is
/// its own `barechat_init` handle over its own on-disk store directory, so
/// two [ApiClient]s are two genuinely independent processes' worth of
/// client state (own device, own olm/megolm sessions, own crypto store)
/// even though they run in the same OS process. Nothing here shares state
/// between clients except through the real homeserver, exactly like two
/// real devices would.
library;

import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'package:ffi/ffi.dart';

typedef _InitN = Pointer<Void> Function(Pointer<Utf8>, Pointer<Utf8>);
typedef _InitD = Pointer<Void> Function(Pointer<Utf8>, Pointer<Utf8>);
typedef _DestroyN = Void Function(Pointer<Void>);
typedef _DestroyD = void Function(Pointer<Void>);
typedef _LoginN = Int32 Function(
    Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>);
typedef _LoginD = int Function(
    Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>);
typedef _AuthPollN = Pointer<Utf8> Function(Pointer<Void>);
typedef _AuthPollD = Pointer<Utf8> Function(Pointer<Void>);
typedef _JobPollN = Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>);
typedef _JobPollD = Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>);
typedef _SendN = Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>);
typedef _SendD = Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>);
typedef _SyncN = Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>);
typedef _SyncD = Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>);
typedef _GetMessagesN = Int32 Function(
    Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>, Int32);
typedef _GetMessagesD = int Function(
    Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>, int);
typedef _FreeN = Void Function(Pointer<Utf8>);
typedef _FreeD = void Function(Pointer<Utf8>);
typedef _HandleStrI32N = Int32 Function(Pointer<Void>, Pointer<Utf8>);
typedef _HandleStrI32D = int Function(Pointer<Void>, Pointer<Utf8>);
typedef _HandleStrStrI32N = Int32 Function(
    Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>);
typedef _HandleStrStrI32D = int Function(
    Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>);
typedef _UserIdN = Pointer<Utf8> Function(Pointer<Void>);
typedef _UserIdD = Pointer<Utf8> Function(Pointer<Void>);
typedef _IsLoggedInN = Int32 Function(Pointer<Void>);
typedef _IsLoggedInD = int Function(Pointer<Void>);
// handle + 1 string -> Utf8 (barechat_get_devices, barechat_get_room, ...).
typedef _StrToStrN = Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>);
typedef _StrToStrD = Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>);

class _Bindings {
  final DynamicLibrary lib;
  late final init = lib.lookupFunction<_InitN, _InitD>('barechat_init');
  late final destroy =
      lib.lookupFunction<_DestroyN, _DestroyD>('barechat_destroy');
  late final login = lib.lookupFunction<_LoginN, _LoginD>('barechat_login');
  late final authPoll =
      lib.lookupFunction<_AuthPollN, _AuthPollD>('barechat_auth_poll');
  late final jobPoll =
      lib.lookupFunction<_JobPollN, _JobPollD>('barechat_job_poll');
  late final _createRoomRaw = lib.lookupFunction<_CreateRoomRawN, _CreateRoomRawD>('barechat_create_room');
  // REQ-ROOM-045: the core takes the job slot name as its last argument; this tool keeps the
  // old fixed name, so its job_poll calls stay as they were.
  final _createRoomOp = 'create_room'.toNativeUtf8();
  int createRoom(Pointer<Void> a0, Pointer<Utf8> a1, Pointer<Utf8> a2, int a3, Pointer<Utf8> a4, int a5) => _createRoomRaw(a0, a1, a2, a3, a4, a5, _createRoomOp);
  late final sendMessage =
      lib.lookupFunction<_SendN, _SendD>('barechat_send_message');
  late final sync = lib.lookupFunction<_SyncN, _SyncD>('barechat_sync');
  late final getMessages = lib
      .lookupFunction<_GetMessagesN, _GetMessagesD>('barechat_get_messages');
  late final freeStr = lib.lookupFunction<_FreeN, _FreeD>('barechat_free_string');
  late final isLoggedIn =
      lib.lookupFunction<_IsLoggedInN, _IsLoggedInD>('barechat_is_logged_in');
  late final userId = lib.lookupFunction<_UserIdN, _UserIdD>('barechat_user_id');
  late final lastError =
      lib.lookupFunction<_UserIdN, _UserIdD>('barechat_last_error');
  late final getDevices =
      lib.lookupFunction<_StrToStrN, _StrToStrD>('barechat_get_devices');
  late final enableEncryption = lib
      .lookupFunction<_HandleStrI32N, _HandleStrI32D>('barechat_enable_encryption');
  late final inviteUser = lib.lookupFunction<_HandleStrStrI32N,
      _HandleStrStrI32D>('barechat_invite_user');
  late final joinRoom =
      lib.lookupFunction<_HandleStrI32N, _HandleStrI32D>('barechat_join_room');

  _Bindings(this.lib);
}

_Bindings? _bindings;
_Bindings _bindingsFor(String soPath) {
  return _bindings ??= _Bindings(DynamicLibrary.open(soPath));
}

/// Registers a fresh `bc_`-prefixed test account directly via the
/// homeserver's User-Interactive Auth registration endpoint
/// (`m.login.dummy`), same approach as tool/e2e_server_check.dart's
/// `_registerFreshAccount` — `barechat_register` itself doesn't supply UIA
/// data, a real pre-existing gap noted there, out of scope here.
Future<bool> registerAccount(
    String homeserver, String username, String password) async {
  final client = HttpClient();
  try {
    final req = await client
        .postUrl(Uri.parse('$homeserver/_matrix/client/v3/register'));
    req.headers.contentType = ContentType.json;
    req.write(jsonEncode({
      'username': username,
      'password': password,
      'auth': {'type': 'm.login.dummy'},
    }));
    final resp = await req.close();
    final body = await resp.transform(utf8.decoder).join();
    if (resp.statusCode != 200) {
      stderr.writeln('  register($username) -> ${resp.statusCode}: $body');
    }
    return resp.statusCode == 200;
  } catch (e) {
    stderr.writeln('  register($username) threw: $e');
    return false;
  } finally {
    client.close();
  }
}

/// One independent client: its own FFI handle over its own on-disk store.
class ApiClient {
  final String id;
  final String homeserver;
  final String username;
  final String password;
  late final _Bindings _b;
  late Pointer<Void> _handle;
  final String _dbPath;

  ApiClient({
    required this.id,
    required this.homeserver,
    required this.username,
    required this.password,
    required String soPath,
    required String dbDir,
  }) : _dbPath = dbDir {
    _b = _bindingsFor(soPath);
    final dir = Directory(dbDir);
    if (!dir.existsSync()) dir.createSync(recursive: true);
    _handle = _b.init(dbDir.toNativeUtf8(), ''.toNativeUtf8());
  }

  String get dbPath => _dbPath;

  Future<String> _awaitJob(
    Pointer<Utf8> Function(Pointer<Void>) poll, {
    int maxIters = 300,
  }) async {
    for (var i = 0; i < maxIters; i++) {
      final p = poll(_handle);
      final s = p.toDartString();
      _b.freeStr(p);
      if (s != '{}') return s;
      await Future.delayed(const Duration(milliseconds: 100));
    }
    return '{"error":"timeout"}';
  }

  /// Polls a NAMED job (`barechat_job_poll(handle, op_name)`), the pattern
  /// `barechat_create_room`/`barechat_get_messages` use — distinct from
  /// `_awaitJob` above, which polls the unnamed auth job. Mirrors
  /// tool/e2e_server_check.dart's own usage exactly (op names 'create_room'
  /// / 'messages' are part of the C ABI, not chosen here).
  Future<String> _awaitNamedJob(String op, {int maxIters = 300}) async {
    final opPtr = op.toNativeUtf8();
    try {
      for (var i = 0; i < maxIters; i++) {
        final p = _b.jobPoll(_handle, opPtr);
        final s = p.toDartString();
        _b.freeStr(p);
        if (s != '{}') return s;
        await Future.delayed(const Duration(milliseconds: 100));
      }
      return '{"error":"timeout"}';
    } finally {
      malloc.free(opPtr);
    }
  }

  /// Login and wait for the async auth flow to settle. Returns the raw JSON
  /// result of barechat_auth_poll (caller decides what "success" means for
  /// its own purposes; this client does not swallow ambiguity).
  Future<String> login() async {
    final rc = _b.login(_handle, homeserver.toNativeUtf8(),
        username.toNativeUtf8(), password.toNativeUtf8());
    if (rc != 0) return '{"error":"login rc=$rc"}';
    return _awaitJob(_b.authPoll);
  }

  bool get isLoggedIn => _b.isLoggedIn(_handle) != 0;

  String get userId {
    final p = _b.userId(_handle);
    final s = p.toDartString();
    _b.freeStr(p);
    return s;
  }

  String get lastError {
    final p = _b.lastError(_handle);
    final s = p.toDartString();
    _b.freeStr(p);
    return s;
  }

  /// Creates a room, returns its room_id (or throws with lastError detail).
  /// `barechat_create_room` starts an async job named 'create_room', polled
  /// via `barechat_job_poll` — same pattern tool/e2e_server_check.dart uses.
  Future<String> createRoom(String name, {bool encrypted = false}) async {
    final rc = _b.createRoom(_handle, name.toNativeUtf8(), nullptr, 0,
        nullptr, encrypted ? 1 : 0);
    if (rc != 0) {
      throw StateError('createRoom("$name") rc=$rc lastError=$lastError');
    }
    final roomJson = await _awaitNamedJob('create_room');
    final decoded = jsonDecode(roomJson) as Map<String, Object?>;
    final roomId = decoded['room_id']?.toString();
    if (roomId == null || !roomId.startsWith('!')) {
      throw StateError('createRoom("$name") job result had no room_id: $roomJson');
    }
    return roomId;
  }

  Future<String> sync() async {
    final p = _b.sync(_handle, nullptr);
    final s = p.toDartString();
    _b.freeStr(p);
    return s;
  }

  int inviteUser(String roomId, String userId) => _b.inviteUser(
      _handle, roomId.toNativeUtf8(), userId.toNativeUtf8());

  int joinRoom(String roomId) => _b.joinRoom(_handle, roomId.toNativeUtf8());

  int enableEncryption(String roomId) =>
      _b.enableEncryption(_handle, roomId.toNativeUtf8());

  /// Raw JSON array of known devices for [userId] as this client currently
  /// sees them (i.e. whatever /keys/query returned as of the last sync it
  /// processed) — NOT proof a one-time key is claimable; see the E2EE
  /// scenario's own comments for why device visibility isn't readiness.
  String getDevicesJson(String userId) {
    final p = _b.getDevices(_handle, userId.toNativeUtf8());
    final s = p.toDartString();
    _b.freeStr(p);
    return s;
  }

  Future<String> sendMessage(String roomId, String bodyText) async {
    final content = jsonEncode({'msgtype': 'm.text', 'body': bodyText});
    final p = _b.sendMessage(
        _handle, roomId.toNativeUtf8(), content.toNativeUtf8());
    final s = p.toDartString();
    _b.freeStr(p);
    return s;
  }

  /// Fetches recent messages (job 'messages', same job-poll pattern as
  /// createRoom). Returns the decoded `events` list as-is — each event's
  /// `body` is the plaintext BareChat's own decrypt path produced, which is
  /// the ONLY honest signal for "did key sharing actually work": per this
  /// harness's brief, `SyncResponse.to_device` and room-key counts do not
  /// prove decryption succeeded, only that plaintext body recovery does.
  Future<List<Map<String, Object?>>> getMessages(String roomId,
      {int limit = 50}) async {
    final rc = _b.getMessages(_handle, roomId.toNativeUtf8(), nullptr, limit);
    if (rc < 0) {
      throw StateError('getMessages rc=$rc lastError=$lastError');
    }
    final msgsJson = await _awaitNamedJob('messages');
    final decoded = jsonDecode(msgsJson) as Map<String, Object?>;
    final events = (decoded['events'] as List?) ?? const [];
    return events.cast<Map<String, Object?>>();
  }

  void close() {
    _b.destroy(_handle);
  }
}

// REQ-ROOM-045: raw bindings with the trailing job-slot-name argument.
typedef _CreateRoomRawN = Int32 Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>, Int32, Pointer<Utf8>, Int32, Pointer<Utf8>);
typedef _CreateRoomRawD = int Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>, int, Pointer<Utf8>, int, Pointer<Utf8>);
