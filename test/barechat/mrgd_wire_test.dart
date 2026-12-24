// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
// START_AI_HEADER
// MODULE: barechat/test/barechat/mrgd_wire_test.dart
// PURPOSE: The client↔server wire proof — BareChat's REAL backend
//          (RustSdkBackend over matrix-rust-sdk FFI, the shipped
//          libbarechat_core.so) driven headlessly against a local mrgd
//          (matrix-hs) homeserver. Two accounts, two backend instances, one
//          room: register (UIA dummy) → invite → join → message both ways →
//          verified via sync on each side. No mocks: every byte crosses the
//          real CS-API.
// RUN:     start mrgd on 127.0.0.1:18490, then
//          flutter test test/barechat/mrgd_wire_test.dart
// END_AI_HEADER

import 'dart:convert';
import 'dart:io';

import 'package:barechat/barechat/domain/store_key.dart';
import 'package:barechat/barechat/backend/rust_sdk_backend.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

// BC_WIRE_HS points at another server; the default is a logging proxy -> 18490.
final homeserver =
    Platform.environment['BC_WIRE_HS'] ?? 'http://127.0.0.1:18491';

// mrgd_wire:register_helper:start
//   purpose: Register through the real path. The Rust side auto-completes an
//            m.login.dummy UIA flow (register_with_uia_loop), so a server
//            with open dummy registration needs exactly ONE call; anything
//            harder (token/email) would surface as RegisterUiaRequiredException
//            and is out of scope for the wire proof.
Future<void> registerOn(RustSdkBackend be, String user) async {
  await be.register(homeserver, user, 'pw-123456');
}

// mrgd_wire:keys_published:start
//   purpose: whether the server holds a device key of [userId]. A sign-in
//            returns before the device's keys are uploaded (the first sync
//            round sends them), and a send into an encrypted room is refused
//            while no other member has a key there. Asked over plain HTTP by an
//            account of its own, so neither client under test learns anything.
//   sideEffects: registers that account.
Future<bool> _keysPublished(String userId, String probe) async {
  // the test binding answers every HttpClient request itself
  HttpOverrides.global = null;
  final client = HttpClient();
  try {
    Future<Map<String, dynamic>> post(
      String path,
      Map<String, Object?> body, [
      String? token,
    ]) async {
      final request = await client.postUrl(Uri.parse('$homeserver$path'));
      request.headers.contentType = ContentType.json;
      if (token != null) {
        request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      }
      request.write(jsonEncode(body));
      final response = await request.close();
      return jsonDecode(await utf8.decodeStream(response))
          as Map<String, dynamic>;
    }

    final wanted = {'username': probe, 'password': 'pw-123456'};
    var account = await post('/_matrix/client/v3/register', wanted);
    // the dummy stage of the interactive auth, under the session just opened
    if (account['access_token'] == null) {
      account = await post('/_matrix/client/v3/register', {
        ...wanted,
        'auth': {'type': 'm.login.dummy', 'session': account['session']},
      });
    }
    final token = account['access_token'] as String;
    for (var i = 0; i < 600; i++) {
      final answer = await post('/_matrix/client/v3/keys/query', {
        'device_keys': {userId: <String>[]},
      }, token);
      final devices = (answer['device_keys'] as Map?)?[userId] as Map?;
      if (devices != null && devices.isNotEmpty) return true;
      await Future.delayed(const Duration(milliseconds: 100));
    }
    return false;
  } finally {
    client.close();
  }
}
// mrgd_wire:keys_published:end

/// Whether a homeserver is actually listening where [homeserver] points.
///
/// A short timeout on purpose: the answer is "is the process up", and a slow
/// answer is the same as no for the purposes of deciding whether to run.
Future<bool> _mrgdIsListening() async {
  final uri = Uri.parse(homeserver);
  try {
    final socket = await Socket.connect(
      uri.host,
      uri.port,
      timeout: const Duration(milliseconds: 500),
    );
    socket.destroy();
    return true;
  } on SocketException {
    return false;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // createRoom reads the encryptNewRoomsByDefault pref straight from
  // SharedPreferences (see rust_sdk_backend.dart) — headless tests need the
  // mock channel, same as every other backend-touching test in this repo.
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
  });

  test(
    'BareChat real backend ↔ mrgd: register, invite, join, message both ways',
    () async {
      // This is a live wire test: it needs mrgd actually listening (see the RUN
      // note in the header). Without the guard it does not merely fail itself —
      // it fails `flutter test` for the whole repository on any machine where
      // the homeserver is not up, which is every CI runner and every fresh
      // clone. Skipping with a reason that names the fix is the convention this
      // repo already uses for a missing precondition (see account_manager_test's
      // `skip: soAvailable ? ...`); the difference is that a listening port can
      // only be probed asynchronously, so the check lives here rather than in
      // the `skip:` argument.
      if (!await _mrgdIsListening()) {
        if (Platform.environment['BC_WIRE_REQUIRED'] == '1') {
          fail('no homeserver on $homeserver, and this run requires one');
        }
        markTestSkipped(
          'SKIP: no homeserver on $homeserver — start the test server on '
          '127.0.0.1:18490 first, then re-run this file to exercise the real wire',
        );
        return;
      }
      final hs = HttpServer.bind('127.0.0.1', 0);
      await hs.then((s) => s.close()); // network is allowed in this test

      final dirA = await Directory.systemTemp.createTemp('bc_mrgd_a');
      final dirB = await Directory.systemTemp.createTemp('bc_mrgd_b');

      final alice = RustSdkBackend();
      final bob = RustSdkBackend();
      expect(
        alice.isAvailable,
        isTrue,
        reason: 'libbarechat_core.so must load',
      );
      await alice.init(
        dbPath: dirA.path,
        storeKey: const StoreKey.unencrypted(),
      );
      await bob.init(dbPath: dirB.path, storeKey: const StoreKey.unencrypted());
      addTearDown(() async {
        alice.dispose();
        bob.dispose();
        await RustSdkBackend.storeClosed(dirA.path);
        await RustSdkBackend.storeClosed(dirB.path);
        await dirA.delete(recursive: true);
        await dirB.delete(recursive: true);
      });

      // ── 1. Two accounts, real registration (unique per run — the server
      // persists across runs, as it should) ──────────────────────────────────
      final run = DateTime.now().microsecondsSinceEpoch;
      final aliceName = 'bcwire_a$run';
      final bobName = 'bcwire_b$run';
      await registerOn(alice, aliceName);
      await registerOn(bob, bobName);
      expect(alice.userId, '@$aliceName:localhost');
      expect(bob.userId, '@$bobName:localhost');

      // ── 2. Alice creates a room with Bob invited ──────────────────────────
      final roomId = await alice.createRoom(
        name: 'barechat-mrgd-wire',
        inviteUserIds: ['@$bobName:localhost'],
      );
      expect(roomId, isNotNull);
      // The room is usable once a sync has brought it into the store.
      await alice.syncStart();
      await bob.syncStart();
      for (var i = 0; i < 300 && await alice.getRoom(roomId!) == null; i++) {
        await Future.delayed(const Duration(milliseconds: 100));
      }

      // The room is encrypted: Bob can be written to once his key is there.
      expect(
        await _keysPublished('@$bobName:localhost', 'bcwire_p$run'),
        isTrue,
        reason: 'bob published no device key',
      );

      // ── 3. Alice sends a message ──────────────────────────────────────────
      final ev1 = await alice.sendMessage(
        roomId!,
        jsonEncode({
          'msgtype': 'm.text',
          'body': 'hello from barechat over mrgd',
        }),
      );
      expect(ev1, isNotNull);

      // ── 4. Bob joins and reads the history ────────────────────────────────
      // (The SDK's background sync loop races a bare sync() for the since-token,
      // so a bare sync's joined-rooms map can miss the room even after the wire
      // delivered everything — address the room directly, which is what the UI
      // does too.)
      await bob.joinRoom(roomId);

      var joined = false;
      String? bobSees;
      for (var i = 0; i < 250 && !joined; i++) {
        await Future.delayed(const Duration(milliseconds: 20));
        final room = await bob.getRoom(roomId);
        if (room != null && room.membership.name == 'join') {
          final msgs = await bob.getMessages(roomId, limit: 10);
          final bodies = msgs.events.map((e) => e.body).toList();
          if (bodies.contains('hello from barechat over mrgd')) {
            joined = true;
            bobSees = 'hello from barechat over mrgd';
          }
        }
      }
      expect(joined, isTrue, reason: 'bob must converge on the room');

      // ── 5. Bob replies; Alice reads it ────────────────────────────────────
      // (Same as step 4: address the room directly rather than racing the SDK's
      // background sync loop for the since-token.)
      await bob.sendMessage(
        roomId,
        jsonEncode({
          'msgtype': 'm.text',
          'body': 'mrgd hears barechat loud and clear',
        }),
      );
      var aliceSaw = false;
      for (var i = 0; i < 250 && !aliceSaw; i++) {
        await Future.delayed(const Duration(milliseconds: 20));
        final msgs = await alice.getMessages(roomId, limit: 10);
        if (msgs.events.any(
          (e) => e.body == 'mrgd hears barechat loud and clear',
        )) {
          aliceSaw = true;
        }
      }
      expect(aliceSaw, isTrue, reason: 'alice must read bob\'s reply');
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
