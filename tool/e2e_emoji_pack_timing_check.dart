// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// BareChat REQ-EMOJI-006 live timing check — "packs load within 2 seconds".
//
// Runs BareChat's real, unmodified FFI/Rust backend against a fresh,
// disposable Synapse instance (scripts/emojitiming/docker-compose.yml — a
// separate compose project/network/container from every other Synapse
// instance on this host, following the same isolation pattern as
// scripts/authtest/) to measure the ACTUAL wall-clock cost of the two
// distinct things REQ-EMOJI-006's "packs load within 2 seconds" verify
// clause could mean:
//
//   (a) "warm read" latency: how long barechat_get_room_image_pack itself
//       takes once the room has already been synced at least once this
//       session. Per that function's own doc comment (native/barechat_core/
//       src/lib.rs), this is a LOCAL matrix-sdk state-cache lookup
//       (`room.get_state_events`), not a live network round trip — this
//       number should be near-zero, and this run either confirms or
//       contradicts that architectural claim with real measurements.
//
//   (b) "sync-to-readable" latency: the realistic end-to-end time a user
//       actually experiences opening a room for the first time this
//       session — from starting a fresh client's very first `/sync`
//       (a real network round trip against the live homeserver, which is
//       what actually populates the local cache (a) reads from) to the
//       moment the room's custom-emoji pack is readable and fully parsed.
//
// Nothing here is a mock: every login/sync/state-event call goes over the
// wire to a genuinely running Synapse container.
//
//   docker compose -p barechat-emojitiming -f scripts/emojitiming/docker-compose.yml up -d
//   dart run tool/e2e_emoji_pack_timing_check.dart
//   docker compose -p barechat-emojitiming -f scripts/emojitiming/docker-compose.yml down -v
//
// Env vars (all optional):
//   E2E_EMOJI_HS          default http://localhost:8012
//   E2E_EMOJI_ITERATIONS  default 8 (number of fresh-client sync-to-readable
//                         samples; at least 5 recommended)
//   E2E_EMOJI_WARM_READS  default 5 (extra warm-read samples per iteration,
//                         taken on the same already-synced client)
//
// Exits 0 on success, 1 if any correctness check fails. Timing numbers are
// always printed regardless of exit code so a run can be inspected even if
// something else about it is unhealthy.
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:math';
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
typedef _SyncN = Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>);
typedef _SyncD = Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>);
typedef _FreeN = Void Function(Pointer<Utf8>);
typedef _FreeD = void Function(Pointer<Utf8>);
// handle + room_id + event_type + state_key + content_json -> event_id JSON.
typedef _SendStateEventN = Pointer<Utf8> Function(
    Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>);
typedef _SendStateEventD = Pointer<Utf8> Function(
    Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>);
// handle + room_id -> merged images JSON (barechat_get_room_image_pack).
typedef _GetRoomImagePackN = Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>);
typedef _GetRoomImagePackD = Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>);
typedef _UserIdN = Pointer<Utf8> Function(Pointer<Void>);
typedef _UserIdD = Pointer<Utf8> Function(Pointer<Void>);

final _hs = Platform.environment['E2E_EMOJI_HS'] ?? 'http://localhost:8012';
final _iterations = int.tryParse(Platform.environment['E2E_EMOJI_ITERATIONS'] ?? '') ?? 8;
final _warmReadsPerIteration = int.tryParse(Platform.environment['E2E_EMOJI_WARM_READS'] ?? '') ?? 5;

int _failures = 0;
void check(String name, bool ok, [String? detail]) {
  if (ok) {
    print('PASS  $name');
  } else {
    _failures++;
    print('FAIL  $name${detail != null ? ' — $detail' : ''}');
  }
}

Pointer<Utf8> _s(String v) => v.toNativeUtf8(allocator: malloc);

Future<String> _await(
  Pointer<Void> h,
  Pointer<Utf8> Function(Pointer<Void>) poll,
  _FreeD freeStr, {
  int maxIters = 300,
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

/// Registers a fresh test account directly over HTTP, exactly like
/// tool/e2e_server_check.dart's own `_registerFreshAccount`: this
/// homeserver requires User-Interactive Auth (`m.login.dummy`) for
/// registration, and barechat_register doesn't supply any auth data (a
/// real, separate, pre-existing gap in that function, out of scope here).
Future<bool> _registerFreshAccount(String username, String password) async {
  final resp = await http.post(
    Uri.parse('$_hs/_matrix/client/v3/register'),
    headers: {'Content-Type': 'application/json'},
    body: jsonEncode({
      'username': username,
      'password': password,
      'auth': {'type': 'm.login.dummy'},
    }),
  );
  return resp.statusCode == 200;
}

String _median(List<double> msValues) {
  final sorted = [...msValues]..sort();
  final n = sorted.length;
  if (n == 0) return 'n/a';
  final mid = n ~/ 2;
  final med = n.isOdd ? sorted[mid] : (sorted[mid - 1] + sorted[mid]) / 2;
  return med.toStringAsFixed(2);
}

void _printStats(String label, List<double> msValues) {
  if (msValues.isEmpty) {
    print('$label: no samples');
    return;
  }
  final minV = msValues.reduce(min);
  final maxV = msValues.reduce(max);
  print('$label: n=${msValues.length} min=${minV.toStringAsFixed(2)}ms '
      'median=${_median(msValues)}ms max=${maxV.toStringAsFixed(2)}ms '
      'samples=${msValues.map((v) => v.toStringAsFixed(1)).toList()}');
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
  final sync = lib.lookupFunction<_SyncN, _SyncD>('barechat_sync');
  final freeStr = lib.lookupFunction<_FreeN, _FreeD>('barechat_free_string');
  final sendStateEvent = lib.lookupFunction<_SendStateEventN, _SendStateEventD>('barechat_send_state_event');
  final getRoomImagePack = lib.lookupFunction<_GetRoomImagePackN, _GetRoomImagePackD>('barechat_get_room_image_pack');
  final userId = lib.lookupFunction<_UserIdN, _UserIdD>('barechat_user_id');

  print('== BareChat REQ-EMOJI-006 emoji-pack-timing check ==');
  print('homeserver: $_hs   iterations: $_iterations   warm reads/iteration: $_warmReadsPerIteration');
  print('');

  // ── Setup: one dedicated account + one room + one realistic pack ──
  final ts = DateTime.now().millisecondsSinceEpoch;
  final username = 'e2e_emoji_timing_$ts';
  const password = 'EmojiTiming123!';
  final registered = await _registerFreshAccount(username, password);
  check('setup: fresh timing account registers', registered);
  if (!registered) {
    print('Cannot continue without a registered account.');
    exit(1);
  }

  final setup = init(nullptr, nullptr);
  final rcLogin = login(setup, _s(_hs), _s(username), _s(password));
  check('setup: barechat_login starts', rcLogin == 0, 'rc=$rcLogin');
  final setupAuth = await _await(setup, authPoll, freeStr);
  check('setup: login succeeds', setupAuth.contains('ok'), setupAuth);

  final roomName = _s('Emoji Pack Timing Room');
  createRoom(setup, roomName, nullptr, 0, nullptr, 0);
  final createOp = _s('create_room');
  final roomJson = await _await(setup, (h) => jobPoll(h, createOp), freeStr);
  final roomId = (jsonDecode(roomJson) as Map<String, dynamic>)['room_id']?.toString();
  check('setup: room created', roomId != null && roomId.startsWith('!'), roomJson);
  if (roomId == null) {
    print('Cannot continue without a room.');
    exit(1);
  }

  // A representative pack: 15 shortcodes (more than "a dozen"), mixing
  // plain emoticon-usage images (the inline-:shortcode: rendering path)
  // with a couple of sticker-only entries (usage=["sticker"]) exactly like
  // a real MSC2545 pack would, so parseCustomEmojiPack's own usage-filter
  // has something real to filter in this fixture too, matching how the
  // custom_emoji_test.dart unit tests already exercise that filter.
  final shortcodes = <String>[
    'blob_wave', 'party_parrot', 'thumbs_up', 'thinking_blob', 'kappa',
    'pog', 'sadge', 'ez_clap', 'monka_s', 'catjam',
    'peepo_love', 'rare_pepe', 'blob_dance', 'sticker_only_a', 'sticker_only_b',
  ];
  final images = <String, dynamic>{};
  for (var i = 0; i < shortcodes.length; i++) {
    final code = shortcodes[i];
    final entry = <String, dynamic>{'url': 'mxc://localhost/emojitiming_$i'};
    if (code.startsWith('sticker_only')) {
      entry['usage'] = ['sticker'];
    }
    images[code] = entry;
  }
  final packContent = jsonEncode({
    'images': images,
    'pack': {'display_name': 'Emoji Timing Pack'},
  });
  final stateResultPtr = sendStateEvent(setup, _s(roomId), _s('im.ponies.room_emotes'), _s(''), _s(packContent));
  final stateResult = stateResultPtr.toDartString();
  freeStr(stateResultPtr);
  check('setup: im.ponies.room_emotes state event sent with ${shortcodes.length} shortcodes',
      !stateResult.contains('"error"'), stateResult);
  destroy(setup);

  print('');
  print('-- Measuring: ${_iterations} fresh-client "first sync of this room" runs --');
  print('');

  final syncToReadableMs = <double>[];
  final warmReadMs = <double>[];
  final syncOnlyMs = <double>[];
  var correctnessFailures = 0;

  for (var iter = 1; iter <= _iterations; iter++) {
    // A genuinely fresh, in-memory (db_path=nullptr) client handle every
    // iteration — no prior local sync-cache at all — so each iteration's
    // very first `/sync` is a real "this room has never been opened
    // before" initial sync, not a cheap incremental delta.
    final c = init(nullptr, nullptr);
    final rc = login(c, _s(_hs), _s(username), _s(password));
    if (rc != 0) {
      check('iteration $iter: login starts', false, 'rc=$rc');
      destroy(c);
      continue;
    }
    final auth = await _await(c, authPoll, freeStr);
    if (!auth.contains('ok')) {
      check('iteration $iter: login succeeds', false, auth);
      destroy(c);
      continue;
    }

    // The single continuous stopwatch spanning "start syncing this
    // newly-joined room" -> "the pack is readable and fully parsed" — the
    // realistic end-to-end latency a user opening the room for the first
    // time this session would actually experience.
    final e2eSw = Stopwatch()..start();

    final syncSw = Stopwatch()..start();
    final syncPtr = sync(c, nullptr);
    final syncStr = syncPtr.toDartString();
    freeStr(syncPtr);
    syncSw.stop();
    syncOnlyMs.add(syncSw.elapsedMicroseconds / 1000.0);

    final packPtr = getRoomImagePack(c, _s(roomId));
    final packStr = packPtr.toDartString();
    freeStr(packPtr);
    e2eSw.stop();
    syncToReadableMs.add(e2eSw.elapsedMicroseconds / 1000.0);

    final ok = !syncStr.contains('"error"');
    Map<String, dynamic>? pack;
    try {
      pack = jsonDecode(packStr) as Map<String, dynamic>;
    } catch (_) {
      pack = null;
    }
    final packOk = pack != null && pack.length == shortcodes.length && pack.containsKey('blob_wave');
    if (!ok || !packOk) {
      correctnessFailures++;
      check('iteration $iter: sync ok and pack fully readable after first sync', false,
          'syncOk=$ok packLen=${pack?.length} packStr=$packStr');
    } else {
      print('PASS  iteration $iter: sync+read ok '
          '(sync=${syncSw.elapsedMicroseconds / 1000.0}ms, '
          'e2e sync-to-readable=${e2eSw.elapsedMicroseconds / 1000.0}ms)');
    }

    // Warm reads: same already-synced client, repeated calls — this is the
    // "architecturally near-instant local cache read" half of the claim.
    for (var w = 0; w < _warmReadsPerIteration; w++) {
      final warmSw = Stopwatch()..start();
      final warmPtr = getRoomImagePack(c, _s(roomId));
      warmPtr.toDartString();
      freeStr(warmPtr);
      warmSw.stop();
      warmReadMs.add(warmSw.elapsedMicroseconds / 1000.0);
    }

    destroy(c);
  }

  check('every iteration produced a correctly-populated pack after its first sync',
      correctnessFailures == 0, '$correctnessFailures/${_iterations} iterations failed');

  print('');
  print('-- Results --');
  _printStats('sync-to-readable latency (first sync of a newly-opened room -> pack readable)', syncToReadableMs);
  _printStats('  (of which: the sync() call itself)', syncOnlyMs);
  _printStats('warm local-read latency (barechat_get_room_image_pack alone, already synced)', warmReadMs);

  if (syncToReadableMs.isNotEmpty) {
    final maxE2e = syncToReadableMs.reduce(max);
    check('sync-to-readable latency stayed under 2000ms on every iteration (max=${maxE2e.toStringAsFixed(2)}ms)',
        maxE2e < 2000.0);
  }
  if (warmReadMs.isNotEmpty) {
    final maxWarm = warmReadMs.reduce(max);
    check('warm local-read latency stayed under 50ms on every sample (max=${maxWarm.toStringAsFixed(2)}ms) '
        '— confirms this is a local cache read, not a network round trip',
        maxWarm < 50.0);
  }

  print('');
  print(_failures == 0 ? 'ALL CHECKS PASSED' : '$_failures CHECK(S) FAILED');
  exit(_failures == 0 ? 0 : 1);
}

// REQ-ROOM-045: raw bindings with the trailing job-slot-name argument.
typedef _CreateRoomRawN = Int32 Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>, Int32, Pointer<Utf8>, Int32, Pointer<Utf8>);
typedef _CreateRoomRawD = int Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>, int, Pointer<Utf8>, int, Pointer<Utf8>);
