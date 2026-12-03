// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// REQ-CALL-001/002/003, REQ-E2EE-006: unit tests for CallUseCase's real
// (non-WebRTC-platform-channel) logic — ICE server configuration and
// Matrix call-signal handling (incoming-invite detection/staleness/dedup,
// decline, hangup). Actually creating an RTCPeerConnection/MediaStream
// requires a real platform channel this test sandbox doesn't have, so
// startCall()/answerCall() themselves are exercised instead by
// tool/e2e_server_check.dart against two real Matrix accounts (SDP offer/
// answer/candidate *events* over the wire — still not real audio/video
// I/O, see that file's own comments).
import 'dart:convert';

import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/domain/call_usecase.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/generated/settings.g.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeCallBackend implements MatrixBackend {
  final List<Map<String, dynamic>> sentEvents = [];

  @override
  Future<String?> sendCallEvent(
    String roomId,
    String eventType,
    String contentJson,
  ) async {
    sentEvents.add({
      'roomId': roomId,
      'eventType': eventType,
      'content': jsonDecode(contentJson),
    });
    return 'event_id_${sentEvents.length}';
  }

  @override
  String? get userId => '@me:localhost';

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

BCCallSignal _invite({
  String roomId = '!room:localhost',
  String callId = 'call_1',
  String sender = '@bob:localhost',
  bool video = false,
  int? originServerTs,
  int lifetime = 30000,
}) => BCCallSignal(
  roomId: roomId,
  callId: callId,
  type: 'invite',
  senderId: sender,
  originServerTs: originServerTs ?? DateTime.now().millisecondsSinceEpoch,
  content: {
    'call_id': callId,
    'video': video,
    'lifetime': lifetime,
    'offer': {'type': 'offer', 'sdp': 'v=0 fake-sdp-for-test'},
  },
);

BCCallSignal _hangup({
  String roomId = '!room:localhost',
  required String callId,
  String sender = '@bob:localhost',
  String reason = 'user_hangup',
}) => BCCallSignal(
  roomId: roomId,
  callId: callId,
  type: 'hangup',
  senderId: sender,
  originServerTs: DateTime.now().millisecondsSinceEpoch,
  content: {'call_id': callId, 'reason': reason},
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    CallUseCase.resetForTesting();
    CallUseCase.audioDevicesProbe = null;
  });

  // covers: REQ-CALL-003
  group('iceServersConfig (REQ-CALL-003)', () {
    test('always includes a public STUN server, no TURN by default', () async {
      final state = AppState();
      await state.setString(SettingKeys.turnServerUrl, '');
      await state.setString(SettingKeys.turnServerUsername, '');
      await state.setString(SettingKeys.turnServerCredential, '');

      final call = CallUseCase(_FakeCallBackend());
      final servers = (call.iceServersConfig['iceServers'] as List)
          .cast<Map<String, dynamic>>();

      expect(servers, hasLength(1));
      expect(servers.single['urls'], startsWith('stun:'));
    });

    test('adds the user-configured TURN server with credentials', () async {
      final state = AppState();
      await state.setString(SettingKeys.turnServerUrl, 'turn:turn.example.org:3478');
      await state.setString(SettingKeys.turnServerUsername, 'alice');
      await state.setString(SettingKeys.turnServerCredential, 'secret');

      final call = CallUseCase(_FakeCallBackend());
      final servers = (call.iceServersConfig['iceServers'] as List)
          .cast<Map<String, dynamic>>();

      expect(servers, hasLength(2));
      final turn = servers.firstWhere(
        (s) => s['urls'] == 'turn:turn.example.org:3478',
      );
      expect(turn['username'], 'alice');
      expect(turn['credential'], 'secret');
    });

    test('omits username/credential fields when not configured', () async {
      final state = AppState();
      await state.setString(SettingKeys.turnServerUrl, 'turn:open.example.org:3478');
      await state.setString(SettingKeys.turnServerUsername, '');
      await state.setString(SettingKeys.turnServerCredential, '');

      final call = CallUseCase(_FakeCallBackend());
      final servers = (call.iceServersConfig['iceServers'] as List)
          .cast<Map<String, dynamic>>();
      final turn = servers.firstWhere(
        (s) => s['urls'] == 'turn:open.example.org:3478',
      );

      expect(turn.containsKey('username'), isFalse);
      expect(turn.containsKey('credential'), isFalse);
    });
  });

  // covers: REQ-CALL-002
  group('incoming call detection (REQ-CALL-002)', () {
    test(
      'a fresh invite fires onIncomingCall and sets lifecycle to ringing',
      () {
        final call = CallUseCase(_FakeCallBackend());
        IncomingCall? received;
        call.onIncomingCall = (c) => received = c;

        call.handleSignalForTesting(_invite(callId: 'call_1', video: true));

        expect(received, isNotNull);
        expect(received!.roomId, '!room:localhost');
        expect(received!.callId, 'call_1');
        expect(received!.callerId, '@bob:localhost');
        expect(received!.video, isTrue);
        expect(call.lifecycle.value, CallLifecycle.ringing);
      },
    );

    test('a stale invite older than its own lifetime is ignored', () {
      final call = CallUseCase(_FakeCallBackend());
      IncomingCall? received;
      call.onIncomingCall = (c) => received = c;

      call.handleSignalForTesting(
        _invite(
          originServerTs: DateTime.now().millisecondsSinceEpoch - 60000,
          lifetime: 30000,
        ),
      );

      expect(received, isNull);
      expect(call.lifecycle.value, isNot(CallLifecycle.ringing));
    });

    test('an invite echoed back from this same user is ignored', () {
      final call = CallUseCase(
        _FakeCallBackend(),
      ); // fake userId is '@me:localhost'
      IncomingCall? received;
      call.onIncomingCall = (c) => received = c;

      call.handleSignalForTesting(_invite(sender: '@me:localhost'));

      expect(received, isNull);
    });

    test(
      'a second invite while one is already ringing is dropped (no call waiting)',
      () {
        final call = CallUseCase(_FakeCallBackend());
        final received = <IncomingCall>[];
        call.onIncomingCall = received.add;

        call.handleSignalForTesting(_invite(callId: 'call_1'));
        call.handleSignalForTesting(
          _invite(callId: 'call_2', roomId: '!other:localhost'),
        );

        expect(received, hasLength(1));
        expect(received.single.callId, 'call_1');
      },
    );

    test('a hangup for the currently-ringing invite clears ringing state '
        'and fires onCallEnded', () {
      final call = CallUseCase(_FakeCallBackend());
      var ended = false;
      call.onCallEnded = () => ended = true;

      call.handleSignalForTesting(_invite(callId: 'call_5'));
      expect(call.lifecycle.value, CallLifecycle.ringing);

      call.handleSignalForTesting(_hangup(callId: 'call_5'));

      expect(call.lifecycle.value, CallLifecycle.idle);
      expect(ended, isTrue);
    });

    test('a hangup for an unrelated call id is a no-op', () {
      final call = CallUseCase(_FakeCallBackend());
      var ended = false;
      call.onCallEnded = () => ended = true;

      call.handleSignalForTesting(_invite(callId: 'call_7'));
      call.handleSignalForTesting(_hangup(callId: 'call_unrelated'));

      expect(
        call.lifecycle.value,
        CallLifecycle.ringing,
        reason: 'unrelated hangup must not cancel a real pending invite',
      );
      expect(ended, isFalse);
    });
  });

  // covers: REQ-CALL-002
  group('declineCall (REQ-CALL-002)', () {
    test(
      'sends a real m.call.hangup with reason "reject" for the right call/room',
      () async {
        final backend = _FakeCallBackend();
        final call = CallUseCase(backend);
        call.handleSignalForTesting(
          _invite(callId: 'call_9', roomId: '!decline-room:localhost'),
        );

        await call.declineCall('!decline-room:localhost', 'call_9');

        expect(backend.sentEvents, hasLength(1));
        final sent = backend.sentEvents.single;
        expect(sent['roomId'], '!decline-room:localhost');
        expect(sent['eventType'], 'm.call.hangup');
        expect(sent['content']['call_id'], 'call_9');
        expect(sent['content']['reason'], 'reject');
      },
    );

    test(
      'a declined invite cannot later be answered as a stale pending invite',
      () async {
        final call = CallUseCase(_FakeCallBackend());
        call.handleSignalForTesting(_invite(callId: 'call_11'));
        await call.declineCall('!room:localhost', 'call_11');

        // Re-sending the SAME invite (e.g. a duplicate on the wire) must be
        // treated as fresh again, not resurrect stale state — this just
        // documents current behavior: decline clears the pending-invite
        // entry so a later answerCall() for it can't accidentally succeed
        // with no offer SDP.
        final received = <IncomingCall>[];
        call.onIncomingCall = received.add;
        call.handleSignalForTesting(_invite(callId: 'call_11'));
        expect(received, hasLength(1));
      },
    );
  });

  group("audio-device guard (REQ-CALL-NO-AUDIO)", () {
    test('startCall throws StateError when there is no audio input device', () async {
      SharedPreferences.setMockInitialValues({});
      CallUseCase.resetForTesting();
      CallUseCase.audioDevicesProbe = () async => const [];
      final call = CallUseCase(_FakeCallBackend());
      await expectLater(
        call.startCall('!room:localhost'),
        throwsA(isA<StateError>().having(
          (e) => e.message,
          'message',
          'no audio input device available',
        )),
      );
      expect(call.lifecycle.value, CallLifecycle.idle);
    });

    test('answerCall throws StateError when there is no audio input device', () async {
      SharedPreferences.setMockInitialValues({});
      CallUseCase.resetForTesting();
      CallUseCase.audioDevicesProbe = () async => const [];
      final call = CallUseCase(_FakeCallBackend());
      await expectLater(
        call.answerCall('!room:localhost', 'call_42'),
        throwsA(isA<StateError>()),
      );
      expect(call.lifecycle.value, CallLifecycle.idle);
    });
  });
}
