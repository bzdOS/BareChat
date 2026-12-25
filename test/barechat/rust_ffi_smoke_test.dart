// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:ffi';
import 'dart:io';
import 'package:ffi/ffi.dart';
import 'package:flutter_test/flutter_test.dart';

// barechat_init(db_path, store_key) — store_key is the base64 at-rest
// key for the store; nullptr/empty means "unencrypted", which is what
// these harnesses want. Kept in sync with the real C ABI by
// scripts/check_raw_ffi_arity.py.
typedef _InitN = Pointer<Void> Function(Pointer<Utf8>, Pointer<Utf8>);
typedef _InitD = Pointer<Void> Function(Pointer<Utf8>, Pointer<Utf8>);
typedef _DestroyN = Void Function(Pointer<Void>);
typedef _DestroyD = void Function(Pointer<Void>);
typedef _LoginN =
    Int32 Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>);
typedef _LoginD =
    int Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>);
typedef _AuthPollN = Pointer<Utf8> Function(Pointer<Void>);
typedef _AuthPollD = Pointer<Utf8> Function(Pointer<Void>);
typedef _LoggedInN = Int32 Function(Pointer<Void>);
typedef _LoggedInD = int Function(Pointer<Void>);
typedef _UserIdN = Pointer<Utf8> Function(Pointer<Void>);
typedef _UserIdD = Pointer<Utf8> Function(Pointer<Void>);
typedef _RoomsN = Pointer<Utf8> Function(Pointer<Void>);
typedef _RoomsD = Pointer<Utf8> Function(Pointer<Void>);
typedef _SyncN = Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>);
typedef _SyncD = Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>);
typedef _SendN =
    Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>);
typedef _SendD =
    Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>);
typedef _SetNameN = Int32 Function(Pointer<Void>, Pointer<Utf8>);
typedef _SetNameD = int Function(Pointer<Void>, Pointer<Utf8>);
typedef _FreeStrN = Void Function(Pointer<Utf8>);
typedef _FreeStrD = void Function(Pointer<Utf8>);
// barechat_set_typing / barechat_mark_read both take (handle, room_id, one
// extra c_char* param) at the C ABI — regression coverage for two past bugs:
// setTyping was called with an int where the ABI expects a string pointer
// (segfault on composer focus), and mark_read's Rust impl was generated via
// a two-string-param macro while only one param carried real data, an arity
// mismatch masked because Dart's binding only ever declared 3 params.
typedef _RoomStrN = Int32 Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>);
typedef _RoomStrD = int Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>);
typedef _PruneMediaCacheN = Int32 Function(Pointer<Void>, Int32, Int32);
typedef _PruneMediaCacheD = int Function(Pointer<Void>, int, int);
// REQ-ROOM-025: barechat_export_session (handle, passphrase) and
// barechat_import_session (db_path, export_json, passphrase — no handle,
// see its Rust doc comment for why: it has to run before any Client/store
// exists at the target path).
typedef _ExportSessionN =
    Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>);
typedef _ExportSessionD =
    Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>);
typedef _ImportSessionN =
    Pointer<Utf8> Function(
      Pointer<Utf8>,
      Pointer<Utf8>,
      Pointer<Utf8>,
      Pointer<Utf8>,
    );
typedef _ImportSessionD =
    Pointer<Utf8> Function(
      Pointer<Utf8>,
      Pointer<Utf8>,
      Pointer<Utf8>,
      Pointer<Utf8>,
    );

void main() {
  // The headless gate runs every test/ file under `flutter test`; a raw
  // main() with no test() cases exits 79 ("No tests were found") even when
  // every FFI assert passes. Register the synchronous C ABI smoke body as one
  // real test so the gate executes and judges it. The body still opens the
  // real core library and drives the real login/poll — no fake, no fallback.
  test('rust core C ABI smoke: login error, rooms, media cache, session',
      _ffiSmokeMain);
}

void _ffiSmokeMain() {
  // Skip gracefully if the Rust library isn't built (e.g. non-build machines).
  const soPath = 'native/barechat_core/target/debug/libbarechat_core.so';
  if (!File(soPath).existsSync()) {
    // Library not built here (run native/build.sh): nothing to check.
    return;
  }
  final lib = DynamicLibrary.open(soPath);

  final init = lib.lookupFunction<_InitN, _InitD>('barechat_init');
  final destroy = lib.lookupFunction<_DestroyN, _DestroyD>('barechat_destroy');
  final login = lib.lookupFunction<_LoginN, _LoginD>('barechat_login');
  final authPoll = lib.lookupFunction<_AuthPollN, _AuthPollD>(
    'barechat_auth_poll',
  );
  final loggedIn = lib.lookupFunction<_LoggedInN, _LoggedInD>(
    'barechat_is_logged_in',
  );
  final userId = lib.lookupFunction<_UserIdN, _UserIdD>('barechat_user_id');
  final rooms = lib.lookupFunction<_RoomsN, _RoomsD>('barechat_get_rooms');
  final sync_ = lib.lookupFunction<_SyncN, _SyncD>('barechat_sync');
  final sendMsg = lib.lookupFunction<_SendN, _SendD>('barechat_send_message');
  final setName = lib.lookupFunction<_SetNameN, _SetNameD>(
    'barechat_set_display_name',
  );
  final freeStr = lib.lookupFunction<_FreeStrN, _FreeStrD>(
    'barechat_free_string',
  );
  final setTyping = lib.lookupFunction<_RoomStrN, _RoomStrD>(
    'barechat_set_typing',
  );
  final markRead = lib.lookupFunction<_RoomStrN, _RoomStrD>(
    'barechat_mark_read',
  );
  final pruneMediaCache = lib
      .lookupFunction<_PruneMediaCacheN, _PruneMediaCacheD>(
        'barechat_prune_media_cache',
      );
  final exportSession = lib.lookupFunction<_ExportSessionN, _ExportSessionD>(
    'barechat_export_session',
  );
  final importSession = lib.lookupFunction<_ImportSessionN, _ImportSessionD>(
    'barechat_import_session',
  );

  // db_path is a real *const c_char param on the C ABI (see barechat_init in
  // lib.rs) — calling with 0 args left that register holding whatever
  // garbage a prior FFI call left behind, which Rust then read as a bogus
  // path and used to create a matrix-sdk sqlite store at a garbled relative
  // path under the repo root. Passing nullptr explicitly = no persistent store.
  final h = init(nullptr, nullptr);

  // 1. Initial state
  assert(loggedIn(h) == 0);

  // 2. userId when not logged in
  final uid = userId(h);
  assert(uid.toDartString().isEmpty);
  freeStr(uid);

  // 3. getRooms when not logged in
  final r = rooms(h);
  assert(r.toDartString() == '[]');
  freeStr(r);

  // 4. sync when not logged in
  final sy = sync_(h, nullptr);
  assert(sy.toDartString().contains('not logged in'));
  freeStr(sy);

  // 5. setDisplayName when not logged in (should fail)
  final n = 'TestName'.toNativeUtf8(allocator: malloc);
  final setNameResult = setName(h, n);
  assert(setNameResult == -1);
  malloc.free(n);

  // 6. sendMessage when not logged in → JSON error string
  final rid = '!nonexistent:localhost'.toNativeUtf8(allocator: malloc);
  final body = 'hello'.toNativeUtf8(allocator: malloc);
  final sendPtr = sendMsg(h, rid, body);
  final sendStr = sendPtr.toDartString();
  assert(
    sendStr.contains('not logged in'),
    'expected "not logged in", got: $sendStr',
  );
  freeStr(sendPtr);
  malloc.free(rid);
  malloc.free(body);

  // 6b. setTyping / markRead when not logged in, on a nonexistent room —
  // must return an error status, not crash. Regression coverage for the
  // int-vs-string ABI mismatch (setTyping) and the str2-vs-str arity
  // mismatch (markRead), both of which segfaulted before being fixed.
  final ridForRoom = '!nonexistent:localhost'.toNativeUtf8(allocator: malloc);
  final typingFlag = '1'.toNativeUtf8(allocator: malloc);
  final typingResult = setTyping(h, ridForRoom, typingFlag);
  assert(
    typingResult != 0,
    'expected non-zero (error) status, got $typingResult',
  );
  malloc.free(typingFlag);

  final eventIdForRead = '\$nonexistent'.toNativeUtf8(allocator: malloc);
  final markReadResult = markRead(h, ridForRoom, eventIdForRead);
  assert(
    markReadResult != 0,
    'expected non-zero (error) status, got $markReadResult',
  );
  malloc.free(eventIdForRead);
  malloc.free(ridForRoom);

  // 7. Login to a non-existent host — now async: spawns a background tokio
  // task and returns immediately; poll barechat_auth_poll until it fails.
  final hs = 'https://nonexistent.invalid'.toNativeUtf8(allocator: malloc);
  final u = 'test'.toNativeUtf8(allocator: malloc);
  final p = 'test'.toNativeUtf8(allocator: malloc);
  final loginResult = login(h, hs, u, p);
  assert(loginResult == 0, 'async login should return 0 immediately');
  // barechat_auth_poll is a state machine, not a one-shot result: it returns
  // {} before the request starts, then the repeated in-flight heartbeat
  // {"phase":"request"} while the login runs, and only at the end the
  // terminal {"error":...} on failure or {"ok":true} once a Client is
  // attached (see account.rs barechat_auth_poll and the prod
  // pollUntilSettled phase/error/ok contract). Poll through the heartbeats:
  // breaking on the first non-empty string used to stop at
  // {"phase":"request"} before the login error arrived.
  var authJson = '{}';
  for (var i = 0; i < 400; i++) {
    final ap = authPoll(h);
    authJson = ap.toDartString();
    freeStr(ap);
    final terminal = authJson.contains('"error"') ||
        authJson.contains('"ok":true') ||
        (authJson != '{}' && !authJson.contains('"phase"'));
    if (terminal) break;
    sleep(const Duration(milliseconds: 50));
  }
  assert(authJson.contains('error'), 'expected login error, got: $authJson');
  malloc.free(hs);
  malloc.free(u);
  malloc.free(p);

  // 8. Still not logged in
  assert(loggedIn(h) == 0);

  // 8b. REQ-MEDIA-031 (issue #2592): barechat_prune_media_cache must not
  // let the decrypted-media cache grow unbounded. `h` has no db_path, so
  // its media_cache_dir falls back to <system temp>/barechat_media_cache
  // (see media_cache_dir in lib.rs) — write real files straight into that
  // directory and confirm pruning by age and by total size both work.
  final cacheDir = Directory(
    '${Directory.systemTemp.path}/barechat_media_cache',
  );
  // This is a fixed, shared system-temp path (mirrors media_cache_dir's own
  // real fallback for a handle with no db_path) rather than a per-test
  // isolated directory, so reset it first — don't assume it starts empty
  // (a prior run/retry in the same environment may have left files here).
  if (cacheDir.existsSync()) cacheDir.deleteSync(recursive: true);
  cacheDir.createSync(recursive: true);
  // 2MB each — big enough that a 1MB cap below forces a real eviction
  // (max_total_mb is whole megabytes, so a sub-MB test file could never
  // exceed even the smallest possible positive cap).
  final twoMb = List.filled(2 * 1024 * 1024, 1);
  final oldFile = File('${cacheDir.path}/old_attachment')
    ..writeAsBytesSync(twoMb);
  oldFile.setLastModifiedSync(
    DateTime.now().subtract(const Duration(days: 30)),
  );
  final newFile = File('${cacheDir.path}/new_attachment')
    ..writeAsBytesSync(twoMb);

  // Age-based: a 30-day-old file must go under a 1-day cap; a fresh file
  // must survive (max_total_mb=0 means "no size limit", isolating this to
  // purely the age check). >=1 rather than ==1: this fixed shared path
  // could in principle pick up an extra stray file from true concurrent
  // execution elsewhere — the properties that actually matter (the target
  // files' survival/removal) are asserted directly below regardless.
  final removedByAge = pruneMediaCache(h, 24 * 3600, 0);
  assert(
    removedByAge >= 1,
    'expected at least 1 file removed by age, got $removedByAge',
  );
  assert(!oldFile.existsSync(), 'stale cache file should have been removed');
  assert(
    newFile.existsSync(),
    'fresh cache file should survive an age-based prune',
  );

  // Size-based: the remaining 2MB file must be evicted by a 1MB cap
  // (max_age_secs=0 means "no age limit", isolating this to purely the
  // size check).
  final removedBySize = pruneMediaCache(h, 0, 1);
  assert(
    removedBySize >= 1,
    'expected at least 1 file removed by a 1MB cap, got $removedBySize',
  );
  assert(!newFile.existsSync(), 'cache should be emptied by a 1MB size cap');

  // REQ-ROOM-025: session export/reimport raw C ABI smoke coverage. `h`
  // here has no db_path/session (initialized with a null db_path at the
  // top of this test) — export must report a clean JSON error, never
  // crash or return garbage, and free_string must be safe to call on its
  // result exactly like every other string-returning function above.
  final passphrasePtr = 'a passphrase'.toNativeUtf8(allocator: malloc);
  final exportPathPtr = '${Directory.systemTemp.path}/bc_ffi_smoke_export'
      .toNativeUtf8(allocator: malloc);
  final exportPtr = exportSession(h, passphrasePtr, exportPathPtr);
  malloc.free(passphrasePtr);
  malloc.free(exportPathPtr);
  final exportText = exportPtr.toDartString();
  freeStr(exportPtr);
  assert(
    exportText.contains('error'),
    'export without an active session must report an error, got: $exportText',
  );

  // Malformed/foreign input must fail closed with a clean JSON error, not
  // crash or silently write a bogus session.json — see
  // decrypt_session_export's Rust doc comment (this exercises that same
  // code path through the real C ABI, 3 string params, no handle).
  final importDbPathPtr =
      '${Directory.systemTemp.path}/bc_ffi_smoke_import_test'.toNativeUtf8(
        allocator: malloc,
      );
  final garbageJsonPtr = 'not even json'.toNativeUtf8(allocator: malloc);
  final anyPassphrasePtr = 'whatever'.toNativeUtf8(allocator: malloc);
  final importPtr = importSession(
    importDbPathPtr,
    garbageJsonPtr,
    anyPassphrasePtr,
    nullptr,
  );
  malloc.free(importDbPathPtr);
  malloc.free(garbageJsonPtr);
  malloc.free(anyPassphrasePtr);
  final importText = importPtr.toDartString();
  freeStr(importPtr);
  assert(
    importText.contains('error'),
    'import of garbage input must report an error, got: $importText',
  );

  // Clean the shared path back up rather than asserting it's exactly
  // empty — same "don't assume exclusive ownership of a shared system
  // path" reasoning as the reset above.
  cacheDir.deleteSync(recursive: true);

  // 9. Destroy
  destroy(h);
}
