// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// Phase 1 E2EE evidence for the mrgd homeserver (127.0.0.1:8449), run from
/// a dev machine. Two INDEPENDENT `barechat_core` FFI clients — own handle, own
/// on-disk store, own device/keys — register fresh `bc_` accounts, build an
/// encrypted room, and exchange messages BOTH directions, each side
/// decrypting the other's plaintext. Two server-side proofs: the room's
/// `m.room.encryption` state event and the raw `/messages` event both
/// confirm `m.megolm.v1.aes-sha2`, never plaintext on the wire.
///
/// REQ-E2EE-016's specific race is exercised: alice sends into the room
/// BEFORE bob has joined/synced (he is only invited), THEN bob joins, syncs,
/// and must decrypt that earlier message once the room key has landed.
///
/// Modeled on the proven FFI shape in tool/e2e_server_check.dart.
///
///   dart run tool/harness/phase1_e2ee.dart [--server http://127.0.0.1:8449] [--so PATH]
library;

import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'package:ffi/ffi.dart';

// ── FFI typedefs (mirror e2e_server_check.dart; ABI shape is project-wide) ─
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
typedef _SendN = Pointer<Utf8> Function(
    Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>);
typedef _SendD = Pointer<Utf8> Function(
    Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>);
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
typedef _NotifModeN = Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>);
typedef _NotifModeD = Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>);

int _failures = 0;
int _passes = 0;
void check(String name, bool ok, [String? detail]) {
  if (ok) {
    _passes++;
    print('+ PASS  $name');
  } else {
    _failures++;
    print('- FAIL  $name'
        '${detail != null && detail.isNotEmpty ? ' \u2014 $detail' : ''}');
  }
}

/// Two-step m.login.dummy UIA registration (mrgd rejects the single-shot).
Future<bool> registerAccount(String hs, String username, String password,
    String tag) async {
  final client = HttpClient();
  try {
    final url = '$hs/_matrix/client/v3/register';
    final req1 = await client.postUrl(Uri.parse(url));
    req1.headers.contentType = ContentType.json;
    req1.write(jsonEncode({
      'username': username,
      'password': password,
      'auth': <String, dynamic>{},
    }));
    final resp1 = await req1.close();
    final body1 = await resp1.transform(utf8.decoder).join();
    if (resp1.statusCode == 200) return true;
    final j = jsonDecode(body1) as Map<String, dynamic>;
    final session = j['session'] as String? ?? '';
    final flows = (j['flows'] as List?)?.cast<Map>() ?? const [];
    if (session.isEmpty ||
        !flows.any((f) =>
            (f['stages'] as List?)?.contains('m.login.dummy') ?? false)) {
      print('  register($tag) -> ${resp1.statusCode}: $body1');
      return false;
    }
    final req2 = await client.postUrl(Uri.parse(url));
    req2.headers.contentType = ContentType.json;
    req2.write(jsonEncode({
      'username': username,
      'password': password,
      'auth': {'type': 'm.login.dummy', 'session': session},
    }));
    final resp2 = await req2.close();
    final body2 = await resp2.transform(utf8.decoder).join();
    print('  register($tag) -> ${resp2.statusCode}');
    return resp2.statusCode == 200;
  } catch (e) {
    print('  register($tag) threw: $e');
    return false;
  } finally {
    client.close();
  }
}

Future<String> awaitNamed(
  Pointer<Void> h,
  _JobPollD poll,
  _FreeD freeStr,
  String op, {
  int maxIters = 500,
}) async {
  final opPtr = op.toNativeUtf8(allocator: malloc);
  try {
    for (var i = 0; i < maxIters; i++) {
      final p = poll(h, opPtr);
      final s = p.toDartString();
      freeStr(p);
      if (s != '{}') return s;
      await Future.delayed(const Duration(milliseconds: 100));
    }
    return '{"error":"timeout"}';
  } finally {
    malloc.free(opPtr);
  }
}

Future<String> awaitAuth(
  Pointer<Void> h,
  _AuthPollD poll,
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
  return '{"error":"auth timeout"}';
}

// Server-side probe via raw HTTP (with the client's access token) — the
// source of truth for "what the server actually stored", independent of
// whatever the FFI client's own decryption path thinks.
Future<({int code, String body})> httpGet(
    String hs, String token, String path) async {
  final client = HttpClient();
  try {
    final req = await client.getUrl(Uri.parse('$hs$path'));
    req.headers.add('Authorization', 'Bearer $token');
    final resp = await req.close();
    final body = await resp.transform(utf8.decoder).join();
    return (code: resp.statusCode, body: body);
  } finally {
    client.close();
  }
}

String _arg(List<String> args, String flag, String def) {
  for (var i = 0; i < args.length; i++) {
    if (args[i] == flag && i + 1 < args.length) return args[i + 1];
  }
  return def;
}

void main(List<String> args) async {
  final hs = _arg(args, '--server',
      Platform.environment['E2E_HS'] ?? 'http://127.0.0.1:8449');
  final soPath = _arg(args, '--so',
      'native/barechat_core/target/debug/libbarechat_core.so');
  final pass = 'pw-123456';

  if (!File(soPath).existsSync()) {
    print('FAIL  libbarechat_core.so not built at $soPath');
    exit(1);
  }
  final lib = DynamicLibrary.open(soPath);
  final init = lib.lookupFunction<_InitN, _InitD>('barechat_init');
  final destroy = lib.lookupFunction<_DestroyN, _DestroyD>('barechat_destroy');
  final login = lib.lookupFunction<_LoginN, _LoginD>('barechat_login');
  final authPoll =
      lib.lookupFunction<_AuthPollN, _AuthPollD>('barechat_auth_poll');
  final jobPoll =
      lib.lookupFunction<_JobPollN, _JobPollD>('barechat_job_poll');
  final _createRoomRaw = lib.lookupFunction<_CreateRoomRawN, _CreateRoomRawD>('barechat_create_room');
  // REQ-ROOM-045: the core takes the job slot name as its last argument; this tool keeps the
  // old fixed name, so its job_poll calls stay as they were.
  final _createRoomOp = 'create_room'.toNativeUtf8();
  int createRoom(Pointer<Void> a0, Pointer<Utf8> a1, Pointer<Utf8> a2, int a3, Pointer<Utf8> a4, int a5) => _createRoomRaw(a0, a1, a2, a3, a4, a5, _createRoomOp);
  final sendMsg = lib.lookupFunction<_SendN, _SendD>('barechat_send_message');
  final syncFn = lib.lookupFunction<_SyncN, _SyncD>('barechat_sync');
  final getMessages =
      lib.lookupFunction<_GetMessagesN, _GetMessagesD>('barechat_get_messages');
  final freeStr = lib.lookupFunction<_FreeN, _FreeD>('barechat_free_string');
  final getDevices =
      lib.lookupFunction<_NotifModeN, _NotifModeD>('barechat_get_devices');
  final getStateEvent =
      lib.lookupFunction<_SendN, _SendD>('barechat_get_state_event');
  final getAccessToken =
      lib.lookupFunction<_UserIdN, _UserIdD>('barechat_get_access_token');
  final joinRoom =
      lib.lookupFunction<_HandleStrI32N, _HandleStrI32D>('barechat_join_room');
  final inviteUser = lib
      .lookupFunction<_HandleStrStrI32N, _HandleStrStrI32D>('barechat_invite_user');
  final enableEncryption =
      lib.lookupFunction<_HandleStrI32N, _HandleStrI32D>('barechat_enable_encryption');
  final userIdFn =
      lib.lookupFunction<_UserIdN, _UserIdD>('barechat_user_id');

  print('== Phase 1 E2EE (mrgd homeserver @ $hs) ==');

  final run = DateTime.now().microsecondsSinceEpoch;
  final aliceName = 'bc_phase1_a$run';
  final bobName = 'bc_phase1_b$run';

  print('-- register two bc_ accounts');
  final regA = await registerAccount(hs, aliceName, pass, 'alice');
  final regB = await registerAccount(hs, bobName, pass, 'bob');
  check('alice ($aliceName) registered', regA);
  check('bob ($bobName) registered', regB);
  if (!regA || !regB) {
    print('BLOCKED  cannot proceed without two accounts');
    exit(1);
  }

  final dirA = Directory('${Directory.systemTemp.path}/bc_p1_alice');
  final dirB = Directory('${Directory.systemTemp.path}/bc_p1_bob');
  if (dirA.existsSync()) await dirA.delete(recursive: true);
  if (dirB.existsSync()) await dirB.delete(recursive: true);
  await dirA.create(recursive: true);
  await dirB.create(recursive: true);

  final aDb = dirA.path.toNativeUtf8(allocator: malloc);
  final bDb = dirB.path.toNativeUtf8(allocator: malloc);
  final hsPtr = hs.toNativeUtf8(allocator: malloc);
  final a = init(aDb, nullptr);
  final b = init(bDb, nullptr);
  Pointer<Utf8> ridPtr = nullptr;

  try {
    // ── login both ──
    final u1 = aliceName.toNativeUtf8(allocator: malloc);
    final p1 = pass.toNativeUtf8(allocator: malloc);
    final rcA = login(a, hsPtr, u1, p1);
    final authA = await awaitAuth(a, authPoll, freeStr);
    check('alice logs in (rc=$rcA)',
        rcA == 0 && authA != '{}' && !authA.contains('error'), authA);
    malloc.free(u1);
    malloc.free(p1);

    final u2 = bobName.toNativeUtf8(allocator: malloc);
    final p2 = pass.toNativeUtf8(allocator: malloc);
    final rcB = login(b, hsPtr, u2, p2);
    final authB = await awaitAuth(b, authPoll, freeStr);
    check('bob logs in (rc=$rcB)',
        rcB == 0 && authB != '{}' && !authB.contains('error'), authB);
    malloc.free(u2);
    malloc.free(p2);
    if (rcA != 0 || rcB != 0) {
      print('BLOCKED  login failed for one or both clients');
      exit(1);
    }

    final aIdP = userIdFn(a);
    final bIdP = userIdFn(b);
    final aliceFull = aIdP == nullptr ? '' : aIdP.toDartString();
    final bobFull = bIdP == nullptr ? '' : bIdP.toDartString();
    if (aIdP != nullptr) freeStr(aIdP);
    if (bIdP != nullptr) freeStr(bIdP);
    print('alice=$aliceFull bob=$bobFull');

    // ── alice creates an ENCRYPTED room ──
    final roomName = 'bc_phase1_e2ee_$run';
    final namePtr = roomName.toNativeUtf8(allocator: malloc);
    final rc = createRoom(a, namePtr, nullptr, 0, nullptr, 1);
    malloc.free(namePtr);
    final createJson = await awaitNamed(a, jobPoll, freeStr, 'create_room');
    final roomId = (jsonDecode(createJson) as Map<String, dynamic>)['room_id'] as String? ?? '';
    check('alice creates encrypted room $roomName (rc=$rc)',
        roomId.startsWith('!'), createJson);
    if (!roomId.startsWith('!')) {
      print('BLOCKED  no room created');
      exit(1);
    }
    ridPtr = roomId.toNativeUtf8(allocator: malloc);

    final encRc = enableEncryption(a, ridPtr);
    check('enableEncryption ok (rc=$encRc)', encRc == 0);

    // ── SERVER: room encryption state via FFI AND via raw curl ──
    final atP = getAccessToken(a);
    final at = atP == nullptr ? '' : atP.toDartString();
    if (atP != nullptr) freeStr(atP);

    final typePtr = 'm.room.encryption'.toNativeUtf8(allocator: malloc);
    final encStateP = getStateEvent(a, ridPtr, typePtr);
    final encState = encStateP == nullptr ? '' : encStateP.toDartString();
    if (encStateP != nullptr) freeStr(encStateP);
    malloc.free(typePtr);
    check('FFI getStateEvent(m.room.encryption) is non-empty',
        encState.isNotEmpty, '<empty>');

    final rawState = await httpGet(hs, at, '/_matrix/client/v3/rooms/$roomId/state/m.room.encryption');
    check('server /state/m.room.encryption HTTP ${rawState.code}',
        rawState.code == 200, 'code=${rawState.code}');
    check('REQ-E2EE-016: server state carries m.megolm.v1.aes-sha2',
        rawState.body.contains('m.megolm.v1.aes-sha2'), rawState.body);

    // ── alice invites bob ──
    final bobPtr = bobFull.toNativeUtf8(allocator: malloc);
    final invRc = inviteUser(a, ridPtr, bobPtr);
    malloc.free(bobPtr);
    check('alice invites bob (rc=$invRc)', invRc == 0);

    // ── RACE: alice sends into the room BEFORE bob has joined/synced ──
    // (REQ-E2EE-016 priority sub-case: member invited at creation, message
    //  sent before that member's client has had a chance to sync)
    final raceMarker = 'bc-phase1-race-$run';
    final raceContent = jsonEncode({'msgtype': 'm.text', 'body': raceMarker});
    final racePtr = raceContent.toNativeUtf8(allocator: malloc);
    final sendR = sendMsg(a, ridPtr, racePtr);
    final sendStr = sendR == nullptr ? '' : sendR.toDartString();
    if (sendR != nullptr) freeStr(sendR);
    malloc.free(racePtr);
    check('alice sends race message before bob joins (server accepted send)',
        !sendStr.contains('error'), sendStr);

    final joinRc = joinRoom(b, ridPtr);
    check('bob joins the room (rc=$joinRc)', joinRc == 0);

    // ── device-readiness: alice must observe bob's device before the key
    //    share can succeed (weakest honest precondition, not a proof) ──
    var aliceSawBobDevice = false;
    for (var i = 0; i < 25 && !aliceSawBobDevice; i++) {
      final s = syncFn(a, nullptr);
      freeStr(s);
      final uidP = bobFull.toNativeUtf8(allocator: malloc);
      final dp = getDevices(a, uidP);
      malloc.free(uidP);
      final ds = dp == nullptr ? '' : dp.toDartString();
      if (dp != nullptr) freeStr(dp);
      if (ds.isNotEmpty && ds != '{}') {
        try {
          final v = jsonDecode(ds);
          aliceSawBobDevice =
              (v is List && v.isNotEmpty) || (v is Map && v.isNotEmpty);
        } catch (_) {
          aliceSawBobDevice = ds.toLowerCase().contains('device');
        }
      }
      if (!aliceSawBobDevice) await Future.delayed(const Duration(milliseconds: 750));
    }
    check('alice observes >=1 device for bob (key-share readiness precondition)',
        aliceSawBobDevice, 'devices=$aliceSawBobDevice');

    // ── NOW: bob syncs + decrypts the race message sent before he joined ──
    // The only honest signal is bob's own decrypted plaintext body. ──
    var bobGotRace = false;
    String? bobRaceBody;
    for (var i = 0; i < 40 && !bobGotRace; i++) {
      final s = syncFn(b, nullptr);
      freeStr(s);
      final rc2 = getMessages(b, ridPtr, nullptr, 50);
      if (rc2 < 0) {
        await Future.delayed(const Duration(milliseconds: 500));
        continue;
      }
      final mj = await awaitNamed(b, jobPoll, freeStr, 'messages');
      final events =
          (jsonDecode(mj) as Map<String, dynamic>)['events'] as List? ?? [];
      for (final e in events) {
        final m = e as Map<String, dynamic>;
        final body = m['body']?.toString();
        if (body == raceMarker) {
          bobGotRace = true;
          bobRaceBody = body;
        }
      }
      if (!bobGotRace) await Future.delayed(const Duration(milliseconds: 750));
    }
    check('REQ-E2EE-016: bob decrypts the pre-join race msg as PLAINTEXT '
          'after joining+synced', bobGotRace, 'bobRaceBody=$bobRaceBody');

    // ── BOTH DIRECTIONS: bob replies, alice decrypts ──
    final replyMarker = 'bc-phase1-reply-$run';
    final replyContent = jsonEncode({'msgtype': 'm.text', 'body': replyMarker});
    final replyPtr = replyContent.toNativeUtf8(allocator: malloc);
    final replyR = sendMsg(b, ridPtr, replyPtr);
    final replyStr = replyR == nullptr ? '' : replyR.toDartString();
    if (replyR != nullptr) freeStr(replyR);
    malloc.free(replyPtr);
    check('bob sends reply (server accepted)', !replyStr.contains('error'), replyStr);

    final bSync = syncFn(a, nullptr);
    freeStr(bSync);
    getMessages(a, ridPtr, nullptr, 50);
    final bj = await awaitNamed(a, jobPoll, freeStr, 'messages');
    final aEvents =
        (jsonDecode(bj) as Map<String, dynamic>)['events'] as List? ?? [];
    final aBodies = aEvents
        .map((e) => (e as Map<String, dynamic>)['body']?.toString())
        .toList();
    check('REQ-E2EE: alice decrypts bob reply as PLAINTEXT',
        aBodies.contains(replyMarker), aBodies.toString());

    // ── SERVER-SIDE CIPHERTEXT PROOF (raw /messages) ──
    bool sawEncrypted = false;
    bool sawMegolm = false;
    bool sawPlaintextLeak = false;
    final msgs = await httpGet(
        hs, at, '/_matrix/client/v3/rooms/$roomId/messages?dir=b&limit=20');
    if (msgs.body.isNotEmpty) {
      final j = jsonDecode(msgs.body) as Map<String, dynamic>;
      final chunk = (j['chunk'] as List? ?? const []);
      for (final e in chunk) {
        final m = e as Map<String, dynamic>;
        final type = m['type']?.toString() ?? '';
        final content = m['content'] as Map? ?? {};
        if (type == 'm.room.encrypted') sawEncrypted = true;
        if (content['algorithm']?.toString() == 'm.megolm.v1.aes-sha2') {
          sawMegolm = true;
        }
        if (type == 'm.room.message' &&
            content['body']?.toString() == raceMarker) {
          sawPlaintextLeak = true;
        }
      }
    }
    check('server /messages HTTP ${msgs.code}', msgs.code == 200, 'code=${msgs.code}');
    check('REQ-E2EE-016: server stores m.room.encrypted events',
        sawEncrypted, 'encrypted=$sawEncrypted');
    check('REQ-E2EE-016: server copy is m.megolm.v1.aes-sha2 (no plaintext on wire)',
        sawMegolm && !sawPlaintextLeak, 'megolm=$sawMegolm leak=$sawPlaintextLeak');

    print('\n== verdict: $_passes pass / $_failures fail ==');
  } finally {
    destroy(a);
    destroy(b);
    malloc.free(aDb);
    malloc.free(bDb);
    malloc.free(hsPtr);
    if (ridPtr != nullptr) malloc.free(ridPtr);
  }

  if (_failures > 0) exit(1);
}

// REQ-ROOM-045: raw bindings with the trailing job-slot-name argument.
typedef _CreateRoomRawN = Int32 Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>, Int32, Pointer<Utf8>, Int32, Pointer<Utf8>);
typedef _CreateRoomRawD = int Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>, int, Pointer<Utf8>, int, Pointer<Utf8>);
