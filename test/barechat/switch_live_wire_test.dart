// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// What outlives a switch of account, on the real core and a real server, read
// back from the server: a live location share and a call end as the account
// that started them, and a reply from a notification leaves from the account
// it was shown to, with the app open and with it closed; a store is opened
// with its key behind the app too, and a reply that cannot go is kept.
//
// Run like account_switch_wire_test.dart (BC_WIRE_HS).

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator_platform_interface/geolocator_platform_interface.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:barechat/barechat/app/account_drafts.dart';
import 'package:barechat/barechat/app/account_manager.dart';
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/app/push_usecase.dart';
import 'package:barechat/barechat/app/unsent_reply.dart';
import 'package:barechat/barechat/backend/rust_sdk_backend.dart';
import 'package:barechat/barechat/barechat_backend.dart';

const _password = 'pw-123456';

Future<Map<String, dynamic>> _call(
  String method,
  Uri uri, {
  Object? body,
  String? token,
}) async {
  final client = HttpClient();
  try {
    final request = await client.openUrl(method, uri);
    if (token != null) request.headers.add('authorization', 'Bearer $token');
    if (body != null) {
      request.headers.contentType = ContentType.json;
      request.write(jsonEncode(body));
    }
    final response = await request.close();
    final text = await response.transform(utf8.decoder).join();
    return jsonDecode(text) as Map<String, dynamic>;
  } finally {
    client.close(force: true);
  }
}

Future<void> _register(String hs, String name) async {
  final uri = Uri.parse('$hs/_matrix/client/v3/register');
  final account = {'username': name, 'password': _password};
  final first = await _call('POST', uri, body: account);
  if (first['user_id'] != null) return;
  // A server that closes registration reads a one-time token from a file the
  // one registering writes.
  final tokenFile = Platform.environment['BC_WIRE_TOKEN_FILE'];
  final token = '${DateTime.now().microsecondsSinceEpoch}x$name';
  if (tokenFile != null) File(tokenFile).writeAsStringSync(token);
  final done = await _call(
    'POST',
    uri,
    body: {
      ...account,
      'auth': {
        'session': first['session'],
        if (tokenFile == null) 'type': 'm.login.dummy',
        if (tokenFile != null) ...{
          'type': 'm.login.registration_token',
          'token': token,
        },
      },
    },
  );
  expect(done['user_id'], isNotNull, reason: 'registration of $name');
}

class _Docs extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Docs(this.path);
  final String path;
  @override
  Future<String?> getApplicationDocumentsPath() async => path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
  @override
  Future<String?> getTemporaryPath() async => path;
}

class _Here extends GeolocatorPlatform {
  @override
  Future<bool> isLocationServiceEnabled() async => true;
  @override
  Future<LocationPermission> checkPermission() async =>
      LocationPermission.whileInUse;
  @override
  Future<Position> getCurrentPosition({
    LocationSettings? locationSettings,
  }) async => Position(
    latitude: 1,
    longitude: 2,
    timestamp: DateTime.now(),
    accuracy: 1,
    altitude: 0,
    altitudeAccuracy: 0,
    heading: 0,
    headingAccuracy: 0,
    speed: 0,
    speedAccuracy: 0,
  );
}

/// Titles of the notifications put up.
final _shown = <String>[];

/// As much of the media plugin as placing a call asks for.
void _media() {
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  var n = 0;
  messenger.setMockMethodCallHandler(
    const MethodChannel('FlutterWebRTC.Method'),
    (call) async => switch (call.method) {
      'createPeerConnection' => {'peerConnectionId': '${++n}'},
      'getUserMedia' => {
        'streamId': 's${++n}',
        'audioTracks': <Object>[],
        'videoTracks': <Object>[],
      },
      'createOffer' => {'sdp': 'v=0', 'type': 'offer'},
      'createVideoRenderer' => {'textureId': ++n},
      'getSources' => {
        'sources': [
          {'deviceId': 'mic', 'kind': 'audioinput', 'label': 'mic'},
        ],
      },
      _ => <String, Object>{},
    },
  );
  messenger.setMockMethodCallHandler(
    const MethodChannel('dexterous.com/flutter/local_notifications'),
    (call) async {
      if (call.method == 'show') {
        _shown.add((call.arguments as Map)['title'] as String);
      }
      return call.method == 'initialize' ? true : null;
    },
  );
}

NotificationResponse _reply(String payload, String text) =>
    NotificationResponse(
      notificationResponseType:
          NotificationResponseType.selectedNotificationAction,
      actionId: 'reply',
      payload: payload,
      input: text,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final hs = Platform.environment['BC_WIRE_HS'];
  final required = Platform.environment['BC_WIRE_REQUIRED'] == '1';

  test(
    'what outlives a switch stays with its own account',
    () async {
      expect(hs, isNotNull, reason: 'BC_WIRE_REQUIRED without BC_WIRE_HS');
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      HttpOverrides.global = null;
      _media();
      AndroidFlutterLocalNotificationsPlugin.registerWith();
      GeolocatorPlatform.instance = _Here();
      final run = DateTime.now().microsecondsSinceEpoch;
      final names = ['bclv_a$run', 'bclv_b$run'];
      final ids = ['@${names[0]}:localhost', '@${names[1]}:localhost'];
      final root = await Directory.systemTemp.createTemp('bclv');
      PathProviderPlatform.instance = _Docs(root.path);
      AccountManager.resetDocsDirCacheForTest();
      AccountManager.resetForTest();
      final dbs = ['${root.path}/a.db', '${root.path}/b.db'];
      for (final name in names) {
        await _register(hs!, name);
      }
      addTearDown(() async {
        AccountManager().disposeBackgroundSessionsForTest();
        BareChatBackend.resetBackend();
        for (final db in dbs) {
          await RustSdkBackend.storeClosed(db);
        }
        await root.delete(recursive: true);
      });
      final backend = BareChatBackend();
      final manager = AccountManager();

      Future<void> until(FutureOr<bool> Function() done, String what) async {
        for (var i = 0; i < 300; i++) {
          if (await done()) return;
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
        fail(what);
      }

      late String roomId;
      for (var i = 0; i < 2; i++) {
        await backend.init(dbPath: dbs[i]);
        await backend.login(hs!, names[i], _password);
        await backend.startSync();
        if (i == 0) {
          roomId = (await backend.createRoom(
            name: 'two accounts',
            inviteUserIds: [ids[1]],
            encrypt: false,
          ))!;
        } else {
          await backend.joinRoom(roomId);
        }
        await manager.addAccount(userId: ids[i], homeserver: hs);
      }
      final session = await _call(
        'POST',
        Uri.parse('$hs/_matrix/client/v3/login'),
        body: {
          'type': 'm.login.password',
          'identifier': {'type': 'm.id.user', 'user': names[1]},
          'password': _password,
        },
      );
      final token = session['access_token'] as String;
      final room = Uri.encodeComponent(roomId);
      Future<List<Map<String, dynamic>>> events() async {
        final page = await _call(
          'GET',
          Uri.parse(
            '$hs/_matrix/client/v3/rooms/$room/messages?dir=b&limit=100',
          ),
          token: token,
        );
        return (page['chunk'] as List).cast<Map<String, dynamic>>();
      }

      /// Who sent the text [body], as the server has it.
      Future<List<String>> senders(String body) async => [
        for (final e in await events())
          if ((e['content'] as Map)['body'] == body) e['sender'] as String,
      ];

      Future<void> open(int i) async {
        await manager.switchTo(
          manager.accounts.indexWhere((a) => a.userId == ids[i]),
        );
        await until(
          () => backend.rooms.any((r) => r.id == roomId),
          'the room did not reach ${names[i]}',
        );
      }

      // On an unencrypted store every key mistake below would pass unseen.
      final probe = RustSdkBackend();
      for (final db in dbs) {
        expect((await probe.storeState(db)).encrypted, isTrue);
      }
      probe.dispose();

      // A call and a live location share, both started as the first account.
      await open(0);
      await AppState().locationBeacon.start(
        roomId,
        duration: const Duration(minutes: 15),
      );
      await AppState().calls.startCall(roomId);
      await open(1);
      bool isType(Map<String, dynamic> e, String part) =>
          (e['type'] as String).contains(part);
      await until(
        () async => (await events()).any(
          (e) => isType(e, 'm.call.hangup') && e['sender'] == ids[0],
        ),
        'the call was not hung up by the account that placed it',
      );
      final client = HttpClient();
      addTearDown(client.close);
      final request = await client.getUrl(
        Uri.parse('$hs/_matrix/client/v3/rooms/$room/state'),
      );
      request.headers.add('authorization', 'Bearer $token');
      final state = await (await request.close())
          .transform(utf8.decoder)
          .join();
      final shares = [
        for (final e in jsonDecode(state) as List)
          if (isType(e as Map<String, dynamic>, 'beacon_info')) e,
      ];
      expect(shares.single['sender'], ids[0]);
      expect(
        (shares.single['content'] as Map)['live'],
        isFalse,
        reason: 'the live location share is still on',
      );

      // A reply to the first account's notification while the second is open.
      await until(
        () => manager.backgroundBackend(ids[0]) != null,
        'the first account is not syncing behind',
      );
      final push = PushUseCase(backend);
      push.handleNotificationResponse(
        _reply('$roomId||${ids[0]}', 'reply for a'),
      );
      push.handleNotificationResponse(
        _reply('$roomId||${ids[1]}', 'reply for b'),
      );
      push.handleNotificationResponse(
        _reply('$roomId||@gone:localhost', 'reply for nobody'),
      );
      await until(
        () async =>
            (await senders('reply for a')).isNotEmpty &&
            (await senders('reply for b')).isNotEmpty,
        'the replies did not arrive',
      );
      await Future<void>.delayed(const Duration(seconds: 3));
      expect(await senders('reply for a'), [ids[0]]);
      expect(await senders('reply for b'), [ids[1]]);
      expect(await senders('reply for nobody'), isEmpty);

      // The same with the app closed: the store is the notification's account.
      manager.disposeBackgroundSessionsForTest();
      BareChatBackend.resetBackend();
      for (final db in dbs) {
        await RustSdkBackend.storeClosed(db);
      }
      await handleBackgroundNotificationResponse(
        _reply('$roomId||${ids[0]}', 'closed, for a'),
      );
      await until(
        () async => (await senders('closed, for a')).isNotEmpty,
        'the reply with the app closed did not arrive',
      );
      expect(await senders('closed, for a'), [ids[0]]);

      // A pusher for an account that is not open goes through its own store.
      final pushed = await manager.setPusherForAccount(ids[1], {
        'pushkey': 'https://example.invalid/up-$run',
        'kind': 'http',
        'app_id': 'chat.barechat.test',
        'app_display_name': 'BareChat',
        'device_display_name': 'test',
        'lang': 'en',
      });
      expect(pushed, {'ok': true}, reason: 'the closed account was not opened');
      final pushers = await _call(
        'GET',
        Uri.parse('$hs/_matrix/client/v3/pushers'),
        token: token,
      );
      expect([
        for (final p in pushers['pushers'] as List) (p as Map)['pushkey'],
      ], contains('https://example.invalid/up-$run'));

      // Without the store key nothing goes out, the text is kept and said.
      _shown.clear();
      FlutterSecureStorage.setMockInitialValues({});
      await handleBackgroundNotificationResponse(
        _reply('$roomId||${ids[0]}', 'no key for this'),
      );
      expect(await senders('no key for this'), isEmpty);
      expect(_shown, ['Reply not sent']);
      await takeUnsentReplies();
      expect(AccountDrafts.of(ids[0], roomId), 'no key for this');
    },
    skip: hs == null && !required ? 'BC_WIRE_HS is not set' : false,
    timeout: const Timeout(Duration(minutes: 5)),
  );
}
