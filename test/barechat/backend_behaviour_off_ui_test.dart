// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// purpose: Behaviour of the backend calls that run off the UI isolate, against
// the real native core opened on an in-memory store with nobody logged in (no
// network is involved). A closure handed to Isolate.run from inside another
// closure that uses `this` carries the whole backend with its DynamicLibrary,
// which cannot cross an isolate boundary: the call then fails at once with
// "Illegal argument in isolate message" before it reaches the core. A call that
// reaches the core comes back with the core's own answer (a value, or its own
// refusal text), so each call below must end that way. The calls cover every
// family of off-UI helper (string-only, int status, room-string, profile field,
// space child, search, verification, deactivation, the plain reads that go
// through PerfTrace.background).
//
// Needs the native core library; without it the whole file is skipped.
import 'package:barechat/barechat/domain/store_key.dart';
import 'package:barechat/barechat/backend/rust_sdk_backend.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// What a call came back with: its value, or the exception text.
Future<String> _outcome(Future<Object?> Function() call) async {
  try {
    return 'ok ${await call()}';
  } catch (e) {
    return 'threw $e';
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late RustSdkBackend backend;
  var haveCore = true;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    backend = RustSdkBackend();
    haveCore = backend.isAvailable;
    if (haveCore)
      await backend.init(
        dbPath: ':memory:',
        storeKey: const StoreKey.unencrypted(),
      );
  });

  /// Calls that must reach the core and come back with its answer.
  final calls = <String, Future<Object?> Function()>{
    // PerfTrace.background reads (the ones that failed in the field).
    'getRooms': () => backend.getRooms(),
    'getRoom': () => backend.getRoom('!r:s'),
    'getMembers': () => backend.getMembers('!r:s'),
    'getIgnoredUsers': () => backend.getIgnoredUsers(),
    // string-argument helper.
    'getDevices': () => backend.getDevices('@a:s'),
    'backupState': () => backend.backupState(),
    'crossSigningStatus': () => backend.crossSigningStatus(),
    'getReadUpTo': () => backend.getReadUpTo('!r:s'),
    'getPresence': () => backend.getPresence('@a:s'),
    'getRoomNotificationMode': () => backend.getRoomNotificationMode('!r:s'),
    'getPendingSends': () => backend.getPendingSends('!r:s'),
    'getSpaceChildren': () => backend.getSpaceChildren('!s:s'),
    'searchMessages': () => backend.searchMessages('x'),
    'verificationStatus': () => backend.verificationStatus(),
    'getProfileField': () => backend.getProfileField('displayname'),
    'getEvent': () => backend.getEvent('!r:s', r'$e'),
    'getReceipts': () => backend.getReceipts('!r:s', r'$e'),
    'getRoomImagePack': () => backend.getRoomImagePack('!r:s'),
    'getUserImagePack': () => backend.getUserImagePack(),
    'markRead': () => backend.markRead('!r:s', r'$e'),
    'setTyping': () => backend.setTyping('!r:s', true),
    // int-status helper, room-string helper and the i32 wrappers.
    'deleteDevice': () => backend.deleteDevice('X'),
    'renameDevice': () => backend.renameDevice('X', 'n'),
    'enableBackup': () => backend.enableBackup(),
    'ignoreUser': () => backend.ignoreUser('@a:s'),
    'unignoreUser': () => backend.unignoreUser('@a:s'),
    'setRoomName': () => backend.setRoomName('!r:s', 'n'),
    'setRoomTopic': () => backend.setRoomTopic('!r:s', 't'),
    'pinEvent': () => backend.pinEvent('!r:s', r'$e'),
    'inviteUser': () => backend.inviteUser('!r:s', '@a:s'),
    'setProfileField': () => backend.setProfileField('k', 'v'),
    'deleteProfileField': () => backend.deleteProfileField('k'),
    'addSpaceChild': () => backend.addSpaceChild('!s:s', '!c:s'),
    'removeSpaceChild': () => backend.removeSpaceChild('!s:s', '!c:s'),
    'markStorySeen': () => backend.markStorySeen('!r:s', r'$e'),
    'joinRoom': () => backend.joinRoom('!r:s'),
    'setRoomFavourite': () => backend.setRoomFavourite('!r:s', true),
    'setPowerLevel': () => backend.setPowerLevel('!r:s', '@a:s', 50),
    'verificationCancel': () => backend.verificationCancel(),
    'sendTypedEvent': () => backend.sendTypedEvent(
      '!r:s',
      'm.sticker',
      '{"body":"s","url":"mxc://s/x"}',
    ),
    'refreshAccessToken': () => backend.refreshAccessToken(),
    'clearMessageCache': () => backend.clearMessageCache('!r:s'),
    'discardRoomKey': () => backend.discardRoomKey('!r:s'),
    'setIsDirect': () => backend.setIsDirect('!r:s', 1),
    'setRoomArchived': () => backend.setRoomArchived('!r:s', true),
    'sendPollResponse': () => backend.sendPollResponse('!r:s', r'$e', ['a']),
    'sendCallEvent': () => backend.sendCallEvent('!r:s', 'm.call.hangup', '{}'),
    'sendBeaconUpdate': () =>
        backend.sendBeaconUpdate('!r:s', r'$e', 'geo:0,0'),
    'startLocationBeacon': () => backend.startLocationBeacon('!r:s', 'd', 1000),
    'stopLocationBeacon': () => backend.stopLocationBeacon('!r:s'),
    'deactivateAccount': () => backend.deactivateAccount('pw'),
  };

  calls.forEach((name, call) {
    test('$name reaches the core from its background isolate', () async {
      if (!haveCore) {
        markTestSkipped('native core not available');
        return;
      }
      final out = await _outcome(call);
      expect(
        out,
        isNot(contains('Illegal argument')),
        reason: '$name could not even be sent to the isolate',
      );
      expect(out, isNot(contains('isolate message')), reason: out);
      expect(out, isNot(contains('UnsupportedError')), reason: out);
      expect(out, isNot(contains('unsupported shape')), reason: out);
    });
  });

  test(
    'the core answers (not logged in) are the ones the caller sees',
    () async {
      if (!haveCore) return;
      // A refusal the core makes itself comes back as the typed error carrying
      // the core's text, read on the background isolate.
      await expectLater(
        backend.getDevices('@a:s'),
        throwsA(
          isA<CoreError>().having((e) => e.message, 'message', 'not logged in'),
        ),
      );
      expect(await backend.backupState(), contains('not logged in'));
      expect(await backend.getRooms(), isEmpty);
      // A non-zero status becomes a plain exception with the call's own wording,
      // never a bare isolate failure.
      await expectLater(
        backend.deleteDevice('X'),
        throwsA(
          predicate((e) => e.toString().startsWith('Exception: Delete device')),
        ),
      );
      await expectLater(
        backend.setRoomName('!r:s', 'n'),
        throwsA(
          predicate((e) => e.toString().startsWith('Exception: Set room name')),
        ),
      );
    },
  );
}
