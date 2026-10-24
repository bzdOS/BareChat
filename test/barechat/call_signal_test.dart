// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// REQ-CALL-002/003: tests for how a real Matrix call-signaling event
// (m.call.invite/answer/candidates/hangup) makes it from a sync poll's raw
// per-room `new_events` JSON (added to native/barechat_core/src/lib.rs's
// sync payload this session) into a BCCallSignal SyncUseCase publishes on
// its onCallSignal stream — the only path anything in the app has for
// ever noticing an incoming call.
import 'dart:async';

import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/domain/sync_usecase.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeBackend implements MatrixBackend {
  final List<BCSyncResult?> pollResults;
  int _pollIndex = 0;
  _FakeBackend(this.pollResults);

  @override
  Future<void> syncStart({String? since}) async {}

  @override
  Future<BCSyncResult?> syncPoll() async {
    if (_pollIndex >= pollResults.length) return null;
    return pollResults[_pollIndex++];
  }

  @override
  String? get userId => '@me:localhost';

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

BCEvent _callEvent(
  String eventType,
  Map<String, dynamic> content, {
  String senderId = '@bob:localhost',
  int ts = 0,
}) {
  return BCEvent(
    'evt_${content['call_id']}_$eventType',
    senderId: senderId,
    eventType: eventType,
    originServerTs: ts,
    content: content,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('BCRoom.fromJson parses new_events into real BCEvent objects', () {
    final room = BCRoom.fromJson({
      'id': '!room:localhost',
      'new_events': [
        {
          'id': r'$1',
          'sender_id': '@bob:localhost',
          'event_type': 'm.call.invite',
          'origin_server_ts': 1000,
          'content': {'call_id': 'call_1', 'version': '1'},
        },
        {
          'id': r'$2',
          'sender_id': '@bob:localhost',
          'event_type': 'm.room.message',
          'content': {'body': 'hi', 'msgtype': 'm.text'},
        },
      ],
    });

    expect(room.newEvents, hasLength(2));
    expect(room.newEvents[0].eventType, 'm.call.invite');
    expect(room.newEvents[0].content?['call_id'], 'call_1');
    expect(room.newEvents[1].eventType, 'm.room.message');
  });

  test(
    'BCRoom.fromJson defaults new_events to empty when absent (backward compatible)',
    () {
      final room = BCRoom.fromJson({'id': '!room:localhost'});
      expect(room.newEvents, isEmpty);
    },
  );

  // covers: REQ-SMALL-001
  test(
    'onCallSignal fires for an m.call.invite found in a room\'s newEvents',
    () async {
      final room = BCRoom(
        '!room:localhost',
        newEvents: [
          _callEvent('m.call.invite', {
            'call_id': 'call_1',
            'video': true,
            'offer': {'type': 'offer', 'sdp': 'v=0'},
          }, ts: 5000),
        ],
      );
      final backend = _FakeBackend([
        BCSyncResult('batch1', rooms: [room]),
      ]);
      final useCase = SyncUseCase(backend);
      useCase.initNotifications();

      final signal = useCase.onCallSignal.first;
      useCase.start();
      final result = await signal.timeout(const Duration(seconds: 3));

      expect(result.roomId, '!room:localhost');
      expect(result.callId, 'call_1');
      expect(result.type, 'invite');
      expect(result.senderId, '@bob:localhost');
      expect(result.originServerTs, 5000);
      expect(result.content['video'], isTrue);

      useCase.stop();
    },
  );

  test('onCallSignal fires once per call event when several arrive in one poll '
      '(e.g. a burst of m.call.candidates) — this is exactly why new_events '
      'carries a list, not just the room\'s single latestEvent', () async {
    final room = BCRoom(
      '!room:localhost',
      newEvents: [
        _callEvent('m.call.candidates', {
          'call_id': 'call_1',
          'candidates': [
            {'candidate': 'a', 'sdpMid': '0', 'sdpMLineIndex': 0},
          ],
        }),
        _callEvent('m.call.candidates', {
          'call_id': 'call_1',
          'candidates': [
            {'candidate': 'b', 'sdpMid': '0', 'sdpMLineIndex': 0},
          ],
        }),
        _callEvent('m.call.candidates', {
          'call_id': 'call_1',
          'candidates': [
            {'candidate': 'c', 'sdpMid': '0', 'sdpMLineIndex': 0},
          ],
        }),
      ],
    );
    final backend = _FakeBackend([
      BCSyncResult('batch1', rooms: [room]),
    ]);
    final useCase = SyncUseCase(backend);
    useCase.initNotifications();

    final signals = <BCCallSignal>[];
    final sub = useCase.onCallSignal.listen(signals.add);
    useCase.start();
    await useCase.onSync.first.timeout(const Duration(seconds: 3));
    // Let the microtask queue drain so all three synchronous stream adds
    // (emitted from the same _poll() call) are delivered.
    await Future<void>.delayed(Duration.zero);

    expect(signals, hasLength(3));
    expect(
      signals.map((s) => (s.content['candidates'] as List).single['candidate']),
      ['a', 'b', 'c'],
    );

    await sub.cancel();
    useCase.stop();
  });

  test(
    'a plain chat message in newEvents does not produce a call signal',
    () async {
      final room = BCRoom(
        '!room:localhost',
        newEvents: [
          _callEvent('m.room.message', {'body': 'hello'}),
        ],
      );
      final backend = _FakeBackend([
        BCSyncResult('batch1', rooms: [room]),
      ]);
      final useCase = SyncUseCase(backend);
      useCase.initNotifications();

      final signals = <BCCallSignal>[];
      final sub = useCase.onCallSignal.listen(signals.add);
      useCase.start();
      await useCase.onSync.first.timeout(const Duration(seconds: 3));
      await Future<void>.delayed(Duration.zero);

      expect(signals, isEmpty);

      await sub.cancel();
      useCase.stop();
    },
  );

  test(
    'a call event with no call_id is ignored (malformed/unparseable)',
    () async {
      final room = BCRoom(
        '!room:localhost',
        newEvents: [
          _callEvent('m.call.invite', {'version': '1'}),
        ],
      );
      final backend = _FakeBackend([
        BCSyncResult('batch1', rooms: [room]),
      ]);
      final useCase = SyncUseCase(backend);
      useCase.initNotifications();

      final signals = <BCCallSignal>[];
      final sub = useCase.onCallSignal.listen(signals.add);
      useCase.start();
      await useCase.onSync.first.timeout(const Duration(seconds: 3));
      await Future<void>.delayed(Duration.zero);

      expect(signals, isEmpty);

      await sub.cancel();
      useCase.stop();
    },
  );
}
