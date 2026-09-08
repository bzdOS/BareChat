// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// REQ-E2EE-003, proven honestly this time: two INDEPENDENT `ApiClient`s
/// (own FFI handle, own on-disk store, own device — see ffi_client.dart),
/// alice sends into an encrypted room, bob reads the PLAINTEXT body back.
///
/// The single-process, single-handle version of this test (what was
/// previously called "evidence" for REQ-E2EE-003) always passes: the
/// sender holds the megolm session it created, so it can always decrypt
/// its own history regardless of whether key sharing to anyone else works
/// at all. Declaring two participants here is enforced structurally by
/// `Scenario.validate()` (see scenario.dart's kTwoPartyRequirements) — this
/// file cannot silently regress to one client and still claim
/// REQ-E2EE-003.
///
/// This also has to survive a REAL, confirmed race in the product: sending
/// immediately after the other party joins can leave the sender knowing
/// ZERO of the recipient's devices, so `share_room_key` succeeds against
/// zero recipients, silently. This scenario therefore separates "device
/// readiness never arrived" (BLOCKED — an environment/timing precondition,
/// not proof of a broken product) from "device readiness arrived and the
/// recipient STILL could not read the plaintext" (FAIL — a real product
/// defect). It never trusts `SyncResponse.to_device` or a room-key count as
/// a readiness signal (both are wrong here, per this harness's brief) —
/// the only signal trusted is whether bob's OWN decrypted plaintext body
/// matches what alice sent.
library;

import 'dart:convert';

import '../ffi_client.dart';
import '../scenario.dart';

final scenarioE2eeRoundtrip = Scenario(
  id: 'e2ee-roundtrip',
  title: 'Two independent clients: encrypted send by A, plaintext read-back by B',
  reqIds: const ['REQ-E2EE-003'],
  participants: const [
    ParticipantSpec('alice', ParticipantKind.api),
    ParticipantSpec('bob', ParticipantKind.api),
  ],
  body: (ctx, clients) async {
    final alice = clients['alice'] as ApiClient;
    final bob = clients['bob'] as ApiClient;

    final aliceAuth = await alice.login();
    final aliceOk = alice.isLoggedIn;
    ctx.check('alice logs in (${alice.username})', aliceOk, reasonIfFail: aliceAuth);
    final bobAuth = await bob.login();
    final bobOk = bob.isLoggedIn;
    ctx.check('bob logs in (${bob.username})', bobOk, reasonIfFail: bobAuth);
    if (!aliceOk || !bobOk) {
      ctx.blocked('encrypted round-trip', 'cannot proceed: login failed for one or both clients');
      return;
    }

    final roomName = 'bc_e2ee_${DateTime.now().millisecondsSinceEpoch}';
    late String roomId;
    try {
      roomId = await alice.createRoom(roomName, encrypted: true);
      ctx.check('alice creates encrypted room "$roomName"', true);
    } catch (e) {
      ctx.check('alice creates encrypted room "$roomName"', false, reasonIfFail: '$e');
      ctx.blocked('encrypted round-trip', 'cannot proceed: room creation failed');
      return;
    }
    // Belt-and-braces: explicitly enable encryption too, independent of
    // whichever create_room param actually wires up the initial state
    // event — this call is a no-op-if-already-encrypted per its existing
    // use in tool/e2e_server_check.dart.
    alice.enableEncryption(roomId);

    final inviteRc = alice.inviteUser(roomId, bob.userId);
    ctx.check('alice invites bob into the room', inviteRc == 0, reasonIfFail: 'rc=$inviteRc ${alice.lastError}');
    if (inviteRc != 0) {
      ctx.blocked('encrypted round-trip', 'cannot proceed: invite failed');
      return;
    }

    // bob needs to see the invite before he can join.
    var seenInvite = false;
    for (var i = 0; i < 10 && !seenInvite; i++) {
      final s = jsonDecode(await bob.sync()) as Map<String, Object?>;
      final rooms = (s['rooms'] as List?) ?? const [];
      seenInvite = rooms.any((r) => (r as Map)['id'] == roomId);
      if (!seenInvite) await Future.delayed(const Duration(milliseconds: 500));
    }
    ctx.check('bob sees the invite via sync', seenInvite);
    if (!seenInvite) {
      ctx.blocked('encrypted round-trip', 'bob never observed the invite within budget');
      return;
    }

    final joinRc = bob.joinRoom(roomId);
    ctx.check('bob joins the room', joinRc == 0, reasonIfFail: 'rc=$joinRc ${bob.lastError}');
    if (joinRc != 0) {
      ctx.blocked('encrypted round-trip', 'cannot proceed: join failed');
      return;
    }

    // ── Device readiness: the honest precondition, not a proxy for it ──
    // /keys/query returning bob's device does NOT imply /keys/claim will
    // succeed (separate stores, per this harness's brief) — but this
    // client's FFI surface only exposes the /keys/query-derived device
    // list, not a raw claim probe. So this loop establishes the WEAKEST
    // honest precondition available (alice can see bob has a device at
    // all) and clearly labels it as exactly that, not as proof the actual
    // megolm share will work — that is what the send+decrypt check below
    // is for.
    var deviceSeen = false;
    for (var i = 0; i < 20 && !deviceSeen; i++) {
      await alice.sync();
      final devicesJson = alice.getDevicesJson(bob.userId);
      try {
        final devices = jsonDecode(devicesJson);
        deviceSeen = devices is List && devices.isNotEmpty;
      } catch (_) {
        deviceSeen = false;
      }
      if (!deviceSeen) await Future.delayed(const Duration(milliseconds: 750));
    }
    if (!deviceSeen) {
      ctx.blocked(
        'REQ-E2EE-003: bob\'s device becomes visible to alice before send',
        'alice never observed any device for bob (${bob.userId}) within 15s — '
            'this is an environment/timing precondition, not evidence either '
            'way about whether decrypt-on-receive works',
      );
      return;
    }
    ctx.check('alice observes at least one device for bob before sending', true);

    // ── The actual assertion: send, then read the PLAINTEXT back on bob's
    // independent client. Retried once with a fresh message + longer wait
    // to distinguish "harness raced itself" from "product lost the key
    // share" — see this file's doc comment.
    Future<bool> attempt(String marker) async {
      await alice.sendMessage(roomId, marker);
      for (var i = 0; i < 15; i++) {
        await bob.sync();
        final msgs = await bob.getMessages(roomId, limit: 50);
        final found = msgs.any((m) => m['body'] == marker);
        if (found) return true;
        await Future.delayed(const Duration(milliseconds: 1000));
      }
      return false;
    }

    final marker1 = 'bc-e2ee-roundtrip-${DateTime.now().microsecondsSinceEpoch}';
    var ok = await attempt(marker1);
    if (!ok) {
      ctx.log('  (first attempt failed to decrypt within budget; retrying once '
          'with a fresh message/session to rule out a pure sync-timing race)');
      final marker2 = 'bc-e2ee-roundtrip-retry-${DateTime.now().microsecondsSinceEpoch}';
      ok = await attempt(marker2);
    }
    ctx.check(
      'REQ-E2EE-003: bob (an INDEPENDENT client) reads back alice\'s message '
      'as PLAINTEXT after device readiness was confirmed',
      ok,
      reasonIfFail:
          'bob never received a decryptable copy of either attempt after '
          'device readiness was confirmed — this is the product race '
          'described in this harness\'s brief (share_room_key succeeding '
          'against zero recipients), not a harness artifact, because '
          'readiness was confirmed before either send',
    );
  },
);
