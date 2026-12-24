// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:barechat/barechat/domain/store_key.dart';
import 'package:barechat/barechat/backend/rust_sdk_backend.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// `enableEncryption` is a synchronous FFI call that makes a PUT of
/// `m.room.encryption` inside the core and waits for the homeserver. On the UI
/// isolate a slow server froze the whole app until the HTTP timeout.
///
/// Like profile_fetch_off_ui_isolate_test.dart this does not look at how long
/// the call took. The fake homeserver holds the PUT until a timer on the
/// CALLING isolate has fired several times; that can only happen if the call
/// left the calling isolate. With the call inline the gate stays shut until
/// the cap, and the tick count is 0.
const _tick = Duration(milliseconds: 50);
const _ticksBeforeAnswer = 3;
const _gateCap = Duration(seconds: 8);
const _roomId = '!enc:localhost';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late HttpServer server;
  late Directory dir;
  late RustSdkBackend backend;
  var gate = Completer<void>();
  var putSeen = 0;
  var putStatus = 200;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    putSeen = 0;
    putStatus = 200;
    gate = Completer<void>();
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      final path = req.uri.path;
      Future<void> json(int code, Object body) async {
        req.response
          ..statusCode = code
          ..headers.contentType = ContentType.json
          ..write(body is String ? body : jsonEncode(body));
        await req.response.close();
      }

      if (path == '/_matrix/client/versions') {
        await json(200, '{"versions":["v1.1","v1.5","v1.9"]}');
      } else if (path.startsWith('/_matrix/client/v3/login')) {
        if (req.method == 'GET') {
          await json(200, '{"flows":[{"type":"m.login.password"}]}');
        } else {
          await json(200, {
            'user_id': '@slow:localhost',
            'access_token': 'tok-123',
            'device_id': 'SLOWDEV',
            'home_server': '127.0.0.1:${server.port}',
          });
        }
      } else if (path == '/_matrix/client/v3/sync') {
        Map<String, Object> ev(String type, String key, Map content) => {
          'type': type,
          'state_key': key,
          'sender': '@slow:localhost',
          'event_id': '\$${type.replaceAll('.', '')}$key',
          'origin_server_ts': 1000,
          'content': content,
        };
        await json(200, {
          'next_batch': 's1',
          'rooms': {
            'join': {
              _roomId: {
                'state': {
                  'events': [
                    ev('m.room.create', '', {'room_version': '10'}),
                    ev('m.room.member', '@slow:localhost', {
                      'membership': 'join',
                    }),
                    ev('m.room.power_levels', '', {
                      'users': {'@slow:localhost': 100},
                    }),
                  ],
                },
              },
            },
          },
        });
      } else if (req.method == 'GET' &&
          path.contains('/state/m.room.encryption')) {
        // Not encrypted yet; an empty 200 would read as "already encrypted".
        await json(404, '{"errcode":"M_NOT_FOUND","error":"no state"}');
      } else if (req.method == 'PUT' &&
          path.contains('/state/m.room.encryption')) {
        putSeen++;
        await gate.future.timeout(_gateCap, onTimeout: () {});
        if (putStatus == 200) {
          await json(200, '{"event_id":"\$enc"}');
        } else {
          await json(putStatus, '{"errcode":"M_FORBIDDEN","error":"nope"}');
        }
      } else if (path == '/.well-known/matrix/client') {
        await json(404, '{}');
      } else {
        await json(200, '{}');
      }
    });

    dir = Directory.systemTemp.createTempSync('bc_encoff_');
    backend = RustSdkBackend();
    expect(
      backend.isAvailable,
      isTrue,
      reason: 'the native core must load for this guard to mean anything',
    );
    await backend.init(
      dbPath: dir.path,
      storeKey: const StoreKey.unencrypted(),
    );
    Object? loginError;
    unawaited(
      backend
          .login('http://127.0.0.1:${server.port}', 'slow', 'pw-123456')
          .then<void>((_) {}, onError: (Object e) => loginError = e),
    );
    // Setup, not the property under test: wait until login is done and the
    // room from the first sync is known to the core.
    var ready = false;
    var syncStarted = false;
    for (var i = 0; i < 3000 && !ready; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
      try {
        if (backend.isLoggedIn) {
          // The background sync loop, not the blocking one-shot `sync()`:
          // that one would hold this isolate, which also serves the fake
          // homeserver, and deadlock against it.
          if (!syncStarted) {
            syncStarted = true;
            await backend.syncStart();
          }
          final rooms = await backend.getRooms();
          ready = rooms.any((r) => r.id == _roomId);
        }
      } catch (_) {}
    }
    expect(
      ready,
      isTrue,
      reason: 'login and first sync on the fake server ($loginError)',
    );
  });

  tearDown(() async {
    backend.dispose();
    await server.close(force: true);
    // The core closes the store on its own thread: a delete that starts
    // earlier walks a directory whose files are still going away.
    await RustSdkBackend.storeClosed(dir.path);
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  Future<({int ticks, Object? error})> counting() async {
    var ticks = 0;
    final timer = Timer.periodic(_tick, (_) {
      ticks++;
      if (ticks >= _ticksBeforeAnswer && !gate.isCompleted) gate.complete();
    });
    Object? error;
    try {
      await backend.enableEncryption(_roomId);
    } catch (e) {
      error = e;
    } finally {
      timer.cancel();
    }
    return (ticks: ticks, error: error);
  }

  test(
    'enableEncryption does not block the calling isolate',
    () async {
      final r = await counting();
      expect(
        putSeen,
        greaterThan(0),
        reason: 'the PUT must reach the server (error: ${r.error})',
      );
      expect(
        r.ticks,
        greaterThan(0),
        reason: 'the UI isolate was frozen for the whole request',
      );
      expect(r.error, isNull);
    },
    timeout: const Timeout(Duration(minutes: 7)),
  );

  test(
    'a refused enableEncryption still throws "EnableEncryption failed"',
    () async {
      putStatus = 403;
      final r = await counting();
      expect(putSeen, greaterThan(0));
      expect(r.ticks, greaterThan(0));
      expect(r.error, isNotNull);
      expect(r.error.toString(), contains('EnableEncryption failed'));
    },
    timeout: const Timeout(Duration(minutes: 7)),
  );
}
