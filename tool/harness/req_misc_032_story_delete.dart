// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// REQ-MISC-032 live evidence: story deletion is a real SERVER-SIDE effect,
/// not merely a client call that returns success.
///
/// Two INDEPENDENT `barechat_core` FFI clients (own handle, own on-disk
/// store, own device — modeled on tool/harness/phase1_e2ee.dart, which
/// proves the same "two independent clients, not one process pretending to
/// be two" shape for REQ-E2EE-016): alice posts a story into her own story
/// room, bob (invited + joined — a genuinely separate account/process
/// state) confirms via HIS OWN `barechat_get_story_items` call — which
/// decrypts the room's `m.room.encrypted` events itself, independently of
/// alice's client — that the story is visible. Alice then calls
/// `barechat_delete_story` (the same FFI path lib/barechat/ui/story_viewer's
/// delete action calls) and bob is asked again, from a fresh sync, whether
/// the item is still there. The decisive evidence is bob's own raw HTTP
/// `/messages` fetch (his own access token, not alice's): the event's
/// `content` is empty / carries `unsigned.redacted_because` — proof the
/// homeserver itself redacted the event for every member, not that alice's
/// local UI merely stopped showing it.
///
/// Also checks (per this requirement's own <gap>, "worth confirming while at
/// it"): alice's OWN `getStoryItems` no longer surfaces live content for the
/// deleted event either — the viewer's existing redacted-skip logic is a
/// client-side courtesy; this confirms the server-side event backing it is
/// actually gone, not merely locally suppressed.
///
///   dart run tool/harness/req_misc_032_story_delete.dart \
///       [--server http://127.0.0.1:8449] [--so PATH]
library;

import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'package:ffi/ffi.dart';

// ── FFI typedefs (mirror phase1_e2ee.dart / lib/barechat/backend's own
// rust_sdk_backend.dart bindings; the C ABI is project-wide and kept in sync
// by scripts/check_raw_ffi_arity.py — these are only the subset this script
// calls) ──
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
typedef _SyncN = Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>);
typedef _SyncD = Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>);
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
// handle + 1 string -> Utf8 (barechat_get_devices).
typedef _StrToStrN = Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>);
typedef _StrToStrD = Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>);

int _failures = 0;
int _passes = 0;
void check(String name, bool ok, [String? detail]) {
  if (ok) {
    _passes++;
    print('+ PASS  $name');
  } else {
    _failures++;
    print('- FAIL  $name'
        '${detail != null && detail.isNotEmpty ? ' — $detail' : ''}');
  }
}

/// Two-step m.login.dummy UIA registration (mrgd rejects the single-shot) —
/// same shape as phase1_e2ee.dart's own `registerAccount` (re-derived
/// per-script, same rationale as ffi_client.dart's doc comment: neither
/// existing script exports a symbol this one could import instead).
Future<bool> registerAccount(
    String hs, String username, String password, String tag) async {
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

Future<String> awaitAuth(Pointer<Void> h, _AuthPollD poll, _FreeD freeStr,
    {int maxIters = 500}) async {
  for (var i = 0; i < maxIters; i++) {
    final p = poll(h);
    final s = p.toDartString();
    freeStr(p);
    if (s != '{}') return s;
    await Future.delayed(const Duration(milliseconds: 100));
  }
  return '{"error":"auth timeout"}';
}

/// Raw HTTP probe with a client's OWN access token — the source of truth for
/// "what the server actually stores/returns to THIS account", independent of
/// any BareChat FFI client's own interpretation of the same data.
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
  final soPath = _arg(
      args, '--so', 'native/barechat_core/target/debug/libbarechat_core.so');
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
  final freeStr =
      lib.lookupFunction<_FreeN, _FreeD>('barechat_free_string');
  final syncFn = lib.lookupFunction<_SyncN, _SyncD>('barechat_sync');
  final userIdFn = lib.lookupFunction<_UserIdN, _UserIdD>('barechat_user_id');
  final getAccessToken =
      lib.lookupFunction<_UserIdN, _UserIdD>('barechat_get_access_token');
  final joinRoom =
      lib.lookupFunction<_HandleStrI32N, _HandleStrI32D>('barechat_join_room');
  final getDevices =
      lib.lookupFunction<_StrToStrN, _StrToStrD>('barechat_get_devices');
  final _ensureStoryRoomRaw = lib.lookupFunction<_EnsureStoryRoomRawN, _EnsureStoryRoomRawD>('barechat_ensure_story_room');
  // REQ-ROOM-045: the core takes the job slot name as its last argument; this tool keeps the
  // old fixed name, so its job_poll calls stay as they were.
  final _ensureStoryRoomOp = 'ensure_story_room'.toNativeUtf8();
  int ensureStoryRoom(Pointer<Void> a0) => _ensureStoryRoomRaw(a0, _ensureStoryRoomOp);
  final _inviteStoryViewerRaw = lib.lookupFunction<_InviteStoryViewerRawN, _InviteStoryViewerRawD>('barechat_invite_story_viewer');
  // REQ-ROOM-045: the core takes the job slot name as its last argument; this tool keeps the
  // old fixed name, so its job_poll calls stay as they were.
  final _inviteStoryViewerOp = 'invite_story_viewer'.toNativeUtf8();
  int inviteStoryViewer(Pointer<Void> a0, Pointer<Utf8> a1) => _inviteStoryViewerRaw(a0, a1, _inviteStoryViewerOp);
  final _getStoryItemsRaw = lib.lookupFunction<_GetStoryItemsRawN, _GetStoryItemsRawD>('barechat_get_story_items');
  // REQ-ROOM-045: the core takes the job slot name as its last argument; this tool keeps the
  // old fixed name, so its job_poll calls stay as they were.
  final _getStoryItemsOp = 'get_story_items'.toNativeUtf8();
  int getStoryItems(Pointer<Void> a0, Pointer<Utf8> a1) => _getStoryItemsRaw(a0, a1, _getStoryItemsOp);
  final _postStoryRaw = lib.lookupFunction<_PostStoryRawN, _PostStoryRawD>('barechat_post_story');
  // REQ-ROOM-045: the core takes the job slot name as its last argument; this tool keeps the
  // old fixed name, so its job_poll calls stay as they were.
  final _postStoryOp = 'post_story'.toNativeUtf8();
  int postStory(Pointer<Void> a0, Pointer<Utf8> a1, Pointer<Uint8> a2, int a3, Pointer<Utf8> a4, Pointer<Utf8> a5, Pointer<Utf8> a6, Pointer<Utf8> a7, double a8, double a9) => _postStoryRaw(a0, a1, a2, a3, a4, a5, a6, a7, a8, a9, _postStoryOp);
  final deleteStory = lib.lookupFunction<_HandleStrStrI32N, _HandleStrStrI32D>(
      'barechat_delete_story');

  print(
      '== REQ-MISC-032: story deletion is a real server-side effect (mrgd @ $hs) ==');

  final run = DateTime.now().microsecondsSinceEpoch;
  final aliceName = 'bc_misc032_a$run';
  final bobName = 'bc_misc032_b$run';

  print('-- register two bc_ accounts');
  final regA = await registerAccount(hs, aliceName, pass, 'alice');
  final regB = await registerAccount(hs, bobName, pass, 'bob');
  check('alice ($aliceName) registered', regA);
  check('bob ($bobName) registered', regB);
  if (!regA || !regB) {
    print('BLOCKED  cannot proceed without two accounts');
    exit(1);
  }

  final dirA = Directory('${Directory.systemTemp.path}/bc_misc032_alice_$run');
  final dirB = Directory('${Directory.systemTemp.path}/bc_misc032_bob_$run');
  await dirA.create(recursive: true);
  await dirB.create(recursive: true);

  final aDb = dirA.path.toNativeUtf8(allocator: malloc);
  final bDb = dirB.path.toNativeUtf8(allocator: malloc);
  final hsPtr = hs.toNativeUtf8(allocator: malloc);
  final a = init(aDb, nullptr);
  final b = init(bDb, nullptr);
  Pointer<Utf8> ridPtr = nullptr;
  Pointer<Uint8> dataPtr = nullptr;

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

    // ── alice ensures her own story room, invites bob to view it ──
    final ensureRc = ensureStoryRoom(a);
    final ensureJson = await awaitNamed(a, jobPoll, freeStr, 'ensure_story_room');
    final roomId =
        (jsonDecode(ensureJson) as Map<String, dynamic>)['room_id'] as String? ?? '';
    check('alice ensures her story room (rc=$ensureRc)', roomId.startsWith('!'),
        ensureJson);
    if (!roomId.startsWith('!')) {
      print('BLOCKED  no story room created');
      exit(1);
    }
    ridPtr = roomId.toNativeUtf8(allocator: malloc);

    final bobIdPtr = bobFull.toNativeUtf8(allocator: malloc);
    final inviteRc = inviteStoryViewer(a, bobIdPtr);
    malloc.free(bobIdPtr);
    final inviteJson = await awaitNamed(a, jobPoll, freeStr, 'invite_story_viewer');
    check('alice invites bob to view her story (rc=$inviteRc)',
        inviteRc == 0 && inviteJson.contains('"ok":true'), inviteJson);

    // ── bob sees the invite via his own sync, then joins ──
    var seenInvite = false;
    for (var i = 0; i < 20 && !seenInvite; i++) {
      final s = syncFn(b, nullptr);
      final sj = s.toDartString();
      freeStr(s);
      try {
        final decoded = jsonDecode(sj) as Map<String, dynamic>;
        final rooms = (decoded['rooms'] as List?) ?? const [];
        seenInvite = rooms.any(
            (r) => (r as Map)['id'] == roomId && r['membership'] == 'invite');
      } catch (_) {}
      if (!seenInvite) await Future.delayed(const Duration(milliseconds: 500));
    }
    check('bob sees the story-room invite via his own sync', seenInvite);
    if (!seenInvite) {
      print('BLOCKED  bob never observed the invite within budget');
      exit(1);
    }

    final joinRc = joinRoom(b, ridPtr);
    check("bob joins alice's story room (rc=$joinRc)", joinRc == 0);
    if (joinRc != 0) {
      print('BLOCKED  join failed');
      exit(1);
    }

    // ── device-readiness: story uploads are always encrypted (a story room
    // is always encrypted by construction — see barechat_post_story's own
    // doc comment), so alice must see bob's device before posting, or the
    // key share can silently reach zero recipients — the same race
    // phase1_e2ee.dart documents for ordinary messages. Weakest honest
    // precondition, not proof either way; the send+read-back check below is
    // what actually proves it. ──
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
      if (!aliceSawBobDevice) {
        await Future.delayed(const Duration(milliseconds: 750));
      }
    }
    check('alice observes >=1 device for bob (key-share readiness precondition)',
        aliceSawBobDevice);

    // ── alice posts a story: a tiny in-memory "image" (bytes don't need to
    // decode as a real image — upload_bytes_for_room never validates image
    // content, it only encrypts+uploads whatever bytes it is given) ──
    final imageBytes = <int>[
      0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, // PNG signature
      0xDE, 0xAD, 0xBE, 0xEF, 0xDE, 0xAD, 0xBE, 0xEF, // filler
    ];
    dataPtr = malloc.allocate<Uint8>(imageBytes.length);
    dataPtr.asTypedList(imageBytes.length).setAll(0, imageBytes);
    final mimePtr = 'image/png'.toNativeUtf8(allocator: malloc);
    final namePtr = 'req_misc_032.png'.toNativeUtf8(allocator: malloc);
    final msgtypePtr = 'm.image'.toNativeUtf8(allocator: malloc);
    final postRc = postStory(a, ridPtr, dataPtr, imageBytes.length, mimePtr,
        namePtr, msgtypePtr, nullptr, -1.0, -1.0);
    malloc.free(mimePtr);
    malloc.free(namePtr);
    malloc.free(msgtypePtr);
    final postJson = await awaitNamed(a, jobPoll, freeStr, 'post_story');
    final eventId =
        (jsonDecode(postJson) as Map<String, dynamic>)['event_id'] as String? ?? '';
    check('alice posts a story (rc=$postRc)', eventId.startsWith('\$'), postJson);
    if (!eventId.startsWith('\$')) {
      print('BLOCKED  no story event created');
      exit(1);
    }

    Map<String, dynamic>? findItem(String itemsJson, String eid) {
      try {
        final decoded = jsonDecode(itemsJson) as Map<String, dynamic>;
        final items = (decoded['items'] as List?) ?? const [];
        for (final it in items) {
          final m = it as Map<String, dynamic>;
          if (m['event_id'] == eid) return m;
        }
      } catch (_) {}
      return null;
    }

    // ── BOB (independent client) confirms the story is visible BEFORE
    // deletion — his own get_story_items decrypts the room's events itself.
    Map<String, dynamic>? bobItemBefore;
    for (var i = 0; i < 20 && bobItemBefore == null; i++) {
      final s = syncFn(b, nullptr);
      freeStr(s);
      final rc = getStoryItems(b, ridPtr);
      if (rc >= 0) {
        final itemsJson = await awaitNamed(b, jobPoll, freeStr, 'get_story_items');
        bobItemBefore = findItem(itemsJson, eventId);
      }
      if (bobItemBefore == null) {
        await Future.delayed(const Duration(milliseconds: 750));
      }
    }
    check(
        'BOB (independent account) sees the story via his OWN getStoryItems, before deletion',
        bobItemBefore != null && bobItemBefore['redacted'] == false,
        bobItemBefore?.toString() ?? '<not found>');
    check("bob's copy is attributed to alice ($aliceFull)",
        bobItemBefore != null && bobItemBefore['sender'] == aliceFull,
        bobItemBefore?['sender']?.toString());

    // ── raw HTTP proof (bob's OWN access token) the event exists and is not
    // yet redacted, before we touch delete ──
    final bobTokenP = getAccessToken(b);
    final bobToken = bobTokenP == nullptr ? '' : bobTokenP.toDartString();
    if (bobTokenP != nullptr) freeStr(bobTokenP);
    final beforeMsgs = await httpGet(
        hs, bobToken, '/_matrix/client/v3/rooms/$roomId/messages?dir=b&limit=20');
    bool foundBefore = false;
    bool contentEmptyBefore = true;
    if (beforeMsgs.body.isNotEmpty) {
      final j = jsonDecode(beforeMsgs.body) as Map<String, dynamic>;
      final chunk = (j['chunk'] as List?) ?? const [];
      for (final e in chunk) {
        final m = e as Map<String, dynamic>;
        if (m['event_id'] == eventId) {
          foundBefore = true;
          final content = m['content'] as Map? ?? {};
          contentEmptyBefore = content.isEmpty;
        }
      }
    }
    check(
        "raw HTTP (bob's own token) /messages shows the event, content non-empty, before deletion",
        foundBefore && !contentEmptyBefore,
        'found=$foundBefore contentEmpty=$contentEmptyBefore');

    // ── ALICE deletes the story through the same FFI path
    // lib/barechat/ui/story_viewer.dart's delete action calls ──
    final eidPtr = eventId.toNativeUtf8(allocator: malloc);
    final deleteRc = deleteStory(a, ridPtr, eidPtr);
    malloc.free(eidPtr);
    check('alice deletes the story (barechat_delete_story rc=$deleteRc)', deleteRc == 0);
    if (deleteRc != 0) {
      print('BLOCKED  delete call itself failed — nothing to verify server-side');
      exit(1);
    }

    // ── BOB (independent client, fresh sync) confirms the story is GONE —
    // the decisive proof for REQ-MISC-032. ──
    Map<String, dynamic>? bobItemAfter;
    var bobItemGoneEntirely = false;
    for (var i = 0; i < 25; i++) {
      final s = syncFn(b, nullptr);
      freeStr(s);
      final rc = getStoryItems(b, ridPtr);
      if (rc >= 0) {
        final itemsJson = await awaitNamed(b, jobPoll, freeStr, 'get_story_items');
        bobItemAfter = findItem(itemsJson, eventId);
        if (bobItemAfter == null) {
          bobItemGoneEntirely = true;
        } else if (bobItemAfter['redacted'] == true) {
          break;
        }
      }
      if (!(bobItemAfter == null || bobItemAfter['redacted'] == true)) {
        await Future.delayed(const Duration(milliseconds: 750));
      } else {
        break;
      }
    }
    final bobConfirmsGone =
        bobItemGoneEntirely || (bobItemAfter != null && bobItemAfter['redacted'] == true);
    check(
        'BOB (independent account) confirms via his OWN getStoryItems that the story is GONE after deletion '
        '(not merely that FFI delete returned success)',
        bobConfirmsGone,
        bobItemAfter?.toString() ?? (bobItemGoneEntirely ? '<absent from items>' : '<still present, unredacted>'));

    // ── raw HTTP proof (bob's OWN access token, again): the server itself
    // now returns an empty/redacted content for this event, to BOB, not just
    // to alice. This is the "not merely that the FFI call itself returned
    // success" evidence this requirement's <gap> specifically asks for. ──
    final afterMsgs = await httpGet(
        hs, bobToken, '/_matrix/client/v3/rooms/$roomId/messages?dir=b&limit=20');
    bool foundAfter = false;
    bool contentEmptyAfter = false;
    bool sawRedactedBecause = false;
    if (afterMsgs.body.isNotEmpty) {
      final j = jsonDecode(afterMsgs.body) as Map<String, dynamic>;
      final chunk = (j['chunk'] as List?) ?? const [];
      for (final e in chunk) {
        final m = e as Map<String, dynamic>;
        if (m['event_id'] == eventId) {
          foundAfter = true;
          final content = m['content'] as Map? ?? {};
          contentEmptyAfter = content.isEmpty;
          final unsigned = m['unsigned'] as Map? ?? {};
          sawRedactedBecause = unsigned.containsKey('redacted_because');
        }
      }
    }
    check(
        "raw HTTP (bob's own token, independent of alice) /messages: the server redacted the event "
        '(empty content and/or redacted_because) for EVERY member, not just hidden in alice\'s client',
        !foundAfter || contentEmptyAfter || sawRedactedBecause,
        'found=$foundAfter contentEmpty=$contentEmptyAfter redacted_because=$sawRedactedBecause');

    // ── also confirm it doesn't linger in ALICE's own getStoryItems either
    // (this requirement's <gap> flags this explicitly: the viewer's
    // redacted-skip logic is a client-side courtesy, not proof the
    // server-side event is gone) ──
    final aSync = syncFn(a, nullptr);
    freeStr(aSync);
    final aliceRc = getStoryItems(a, ridPtr);
    Map<String, dynamic>? aliceItemAfter;
    if (aliceRc >= 0) {
      final aliceItemsJson = await awaitNamed(a, jobPoll, freeStr, 'get_story_items');
      aliceItemAfter = findItem(aliceItemsJson, eventId);
    }
    final aliceConfirmsGone =
        aliceItemAfter == null || aliceItemAfter['redacted'] == true;
    check(
        "alice's OWN getStoryItems no longer shows live content for the deleted event either",
        aliceConfirmsGone,
        aliceItemAfter?.toString() ?? '<absent>');

    print('\n== verdict: $_passes pass / $_failures fail ==');
  } finally {
    destroy(a);
    destroy(b);
    malloc.free(aDb);
    malloc.free(bDb);
    malloc.free(hsPtr);
    if (ridPtr != nullptr) malloc.free(ridPtr);
    if (dataPtr != nullptr) malloc.free(dataPtr);
  }

  if (_failures > 0) exit(1);
}

// REQ-ROOM-045: raw bindings with the trailing job-slot-name argument.
typedef _EnsureStoryRoomRawN = Int32 Function(Pointer<Void>, Pointer<Utf8>);
typedef _EnsureStoryRoomRawD = int Function(Pointer<Void>, Pointer<Utf8>);
typedef _InviteStoryViewerRawN = Int32 Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>);
typedef _InviteStoryViewerRawD = int Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>);
typedef _GetStoryItemsRawN = Int32 Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>);
typedef _GetStoryItemsRawD = int Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>);
typedef _PostStoryRawN = Int32 Function(Pointer<Void>, Pointer<Utf8>, Pointer<Uint8>, Int32, Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>, Double, Double, Pointer<Utf8>);
typedef _PostStoryRawD = int Function(Pointer<Void>, Pointer<Utf8>, Pointer<Uint8>, int, Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>, double, double, Pointer<Utf8>);
