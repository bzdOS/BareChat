// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:barechat/barechat/domain/store_key.dart';
import 'package:barechat/barechat/backend/rust_sdk_backend.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Leaving an account: the server is told while there is still a session to
/// tell it with, the device is cleaned whatever it answers, and the caller
/// learns when the server did not confirm.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late HttpServer server;
  late Directory dir;
  final ended = <String?>[];
  var logoutStatus = 200;
  Completer<void>? hold;
  var asked = Completer<void>();

  setUp(() async {
    HttpOverrides.global = null;
    SharedPreferences.setMockInitialValues({});
    ended.clear();
    logoutStatus = 200;
    hold = null;
    asked = Completer<void>();
    dir = Directory.systemTemp.createTempSync('sign_out');
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      Future<void> json(int code, Object body) async {
        req.response
          ..statusCode = code
          ..headers.contentType = ContentType.json
          ..write(jsonEncode(body));
        await req.response.close();
      }

      final path = req.uri.path;
      if (path == '/_matrix/client/versions') {
        await json(200, {
          'versions': ['v1.1', 'v1.5', 'v1.9'],
        });
      } else if (path == '/_matrix/client/v3/login' && req.method == 'GET') {
        await json(200, {
          'flows': [
            {'type': 'm.login.password'},
          ],
        });
      } else if (path == '/_matrix/client/v3/login') {
        await json(200, {
          'user_id': '@out:localhost',
          'access_token': 'tok-out',
          'device_id': 'OUTDEV',
        });
      } else if (path == '/_matrix/client/v3/logout') {
        if (!asked.isCompleted) asked.complete();
        await hold?.future;
        if (logoutStatus == 200) {
          ended.add(req.headers.value(HttpHeaders.authorizationHeader));
        }
        await json(
          logoutStatus,
          logoutStatus == 200
              ? <String, Object>{}
              : {'errcode': 'M_UNKNOWN', 'error': 'no'},
        );
      } else {
        await json(404, {'errcode': 'M_UNRECOGNIZED', 'error': 'no'});
      }
    });
  });

  tearDown(() async {
    await server.close(force: true);
    dir.deleteSync(recursive: true);
  });

  String hs() => 'http://127.0.0.1:${server.port}';
  String db() => '${dir.path}/barechat.db';
  bool sessionKept() => File('${db()}/session.json').existsSync();

  Future<BareChatBackend> signedIn() async {
    final backend = BareChatBackend();
    await backend.init(dbPath: db());
    await backend.login(hs(), 'out', 'pw');
    expect(sessionKept(), isTrue);
    return backend;
  }

  test('the server ends the session before the store is erased', () async {
    final backend = await signedIn();
    expect(await backend.signOut(), isTrue);
    expect(ended, ['Bearer tok-out']);
    expect(sessionKept(), isFalse);
    expect(backend.isLoggedIn, isFalse);
  });

  test(
    'a server that does not confirm: signed out here, and said so',
    () async {
      final backend = await signedIn();
      logoutStatus = 403;
      expect(await backend.signOut(), isFalse);
      expect(sessionKept(), isFalse);
      expect(backend.isLoggedIn, isFalse);
    },
  );

  test(
    'closed while the server is being asked: the session is forgotten',
    () async {
      final backend = RustSdkBackend();
      await backend.init(dbPath: db(), storeKey: const StoreKey.unencrypted());
      await backend.login(hs(), 'out', 'pw');
      expect(sessionKept(), isTrue);
      hold = Completer<void>();
      final out = backend.logout();
      await asked.future;
      backend.dispose();
      hold!.complete();
      await out;
      expect(sessionKept(), isFalse);
      expect(ended, ['Bearer tok-out']);
      await RustSdkBackend.storeClosed(db());
    },
  );
}
