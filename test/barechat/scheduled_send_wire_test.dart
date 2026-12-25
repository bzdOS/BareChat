// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// What the client owes a scheduled message, on the real core: the app closed
// while the core still holds it leaves one message in the room, not two. A
// proxy in the test keeps the send from the server until the app is open
// again. A send the server took and whose answer was lost is the server's to
// drop by the transaction id, and is not judged here.
//
// Run like account_switch_wire_test.dart: BC_WIRE_HS, BC_WIRE_TOKEN_FILE.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:barechat/barechat/app/account_records.dart';
import 'package:barechat/barechat/app/device_records.dart';
import 'package:barechat/barechat/backend/rust_sdk_backend.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/scheduled_send_usecase.dart';

const _password = 'pw-123456';

/// Passes everything to the server; sends it can be told to hang up on.
class _Proxy {
  _Proxy(this.server, this.target) {
    server.listen(_pass);
  }

  final HttpServer server;
  final Uri target;
  final _client = HttpClient()..autoUncompress = false;
  bool refuseSends = false;
  /// Sync answers wait while set: what is new on the server has not arrived.
  bool holdSync = false;
  int loseAnswers = 0;
  int lost = 0;

  String get url => 'http://127.0.0.1:${server.port}';

  Future<void> _pass(HttpRequest request) async {
    final send =
        request.method == 'PUT' && request.uri.path.contains('/send/m.room.');
    try {
      // The server names itself here; the client must keep talking to us.
      if (request.uri.path.startsWith('/.well-known/')) {
        request.response.statusCode = 404;
        await request.response.close();
        return;
      }
      if (send && refuseSends) {
        (await request.response.detachSocket(writeHeaders: false)).destroy();
        return;
      }
      final out = await _client.openUrl(
        request.method,
        target.replace(
          path: request.uri.path,
          query: request.uri.hasQuery ? request.uri.query : null,
        ),
      );
      request.headers.forEach((name, values) {
        if (name != 'host') out.headers.set(name, values.join(', '));
      });
      await out.addStream(request);
      final reply = await out.close();
      while (holdSync && request.uri.path.endsWith('/sync')) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      if (send && loseAnswers > 0) {
        loseAnswers--;
        await reply.drain<void>();
        lost++;
        (await request.response.detachSocket(writeHeaders: false)).destroy();
        return;
      }
      request.response.statusCode = reply.statusCode;
      if (request.uri.path.endsWith('/login') && request.method == 'POST') {
        final body =
            jsonDecode(await reply.transform(utf8.decoder).join())
                as Map<String, dynamic>;
        request.response.headers.contentType = ContentType.json;
        request.response.write(jsonEncode(body..remove('well_known')));
        await request.response.close();
        return;
      }
      reply.headers.forEach((name, values) {
        if (name != 'transfer-encoding') {
          request.response.headers.set(name, values.join(', '));
        }
      });
      await request.response.addStream(reply);
      await request.response.close();
    } catch (_) {
      // The app closed its end: a long poll dropped by a restart.
    }
  }

  Future<void> close() async {
    _client.close(force: true);
    await server.close(force: true);
  }
}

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
    return jsonDecode(await response.transform(utf8.decoder).join())
        as Map<String, dynamic>;
  } finally {
    client.close(force: true);
  }
}

Future<void> _register(String hs, String name) async {
  final uri = Uri.parse('$hs/_matrix/client/v3/register');
  final account = {'username': name, 'password': _password};
  final first = await _call('POST', uri, body: account);
  if (first['user_id'] != null) return;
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

Future<void> _until(Future<bool> Function() check, String what) async {
  for (var i = 0; i < 600; i++) {
    if (await check()) return;
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
  fail(what);
}

/// One account on [hs] behind the proxy, its chat, and a queue to drive.
class _Stand {
  _Stand(this.hs, this.proxy, this.dir, this.name);

  final String hs;
  final _Proxy proxy;
  final Directory dir;
  final String name;
  final backend = BareChatBackend();
  late String roomId;
  late String _token;

  static Future<_Stand> open(String hs) async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    HttpOverrides.global = null;
    final name = 'bcsched${DateTime.now().microsecondsSinceEpoch}';
    await _register(hs, name);
    final stand = _Stand(
      hs,
      _Proxy(await HttpServer.bind('127.0.0.1', 0), Uri.parse(hs)),
      await Directory.systemTemp.createTemp(name),
      name,
    );
    addTearDown(stand.close);
    await stand._signIn();
    return stand;
  }

  Future<void> _signIn() async {
    await backend.init(dbPath: dir.path);
    await backend.login(proxy.url, name, _password);
    await backend.startSync();
    roomId = (await backend.createRoom(name: 'once'))!;
    await _hasRoom('the room did not reach the account');
    final session = await _call(
      'POST',
      Uri.parse('$hs/_matrix/client/v3/login'),
      body: {
        'type': 'm.login.password',
        'identifier': {'type': 'm.id.user', 'user': name},
        'password': _password,
      },
    );
    _token = session['access_token'] as String;
  }

  Future<void> close() async {
    BareChatBackend.resetBackend();
    await RustSdkBackend.storeClosed(dir.path);
    await proxy.close();
    await dir.delete(recursive: true);
  }

  /// In the core's own store: the list shows a created room before sync does.
  Future<void> _hasRoom(String what) =>
      _until(() async => await backend.getRoom(roomId) != null, what);

  /// Closing and opening the app, as far as the store and the core go.
  Future<void> restart() async {
    await backend.init(dbPath: dir.path);
    await backend.startSync();
    await _hasRoom('the room is not back after a restart');
  }

  Future<int> inRoom() async {
    final page = await _call(
      'GET',
      Uri.parse(
        '$hs/_matrix/client/v3/rooms/${Uri.encodeComponent(roomId)}'
        '/messages?dir=b&limit=50',
      ),
      token: _token,
    );
    return (page['chunk'] as List)
        .where(
          (e) =>
              e['type'] == 'm.room.message' || e['type'] == 'm.room.encrypted',
        )
        .length;
  }

  /// Exactly [count], and still so after anything late has had its chance.
  Future<void> holds(int count, String what) async {
    await _until(() async => await inRoom() >= count, '$what: not sent');
    await Future<void>.delayed(const Duration(seconds: 5));
    expect(await inRoom(), count, reason: what);
  }

  /// A due entry under [id], run through a fresh queue until it is crossed
  /// off. The same [id] again is what a restart before the crossing off leaves.
  Future<void> due(String id) async {
    await AccountRecords.at('/docs/barechat.db').apply([
      RecordOp.put(
        'scheduled',
        id,
        jsonEncode({
          'id': id,
          'roomId': roomId,
          'text': id,
          'sendAtMs': 1,
          'account': backend.userId,
        }),
      ),
    ]);
    final queue = ScheduledSendUseCase(backend);
    await queue.init();
    await _until(
      () async => queue.pending.isEmpty,
      '$id stayed queued',
    );
    queue.dispose();
  }
}

/// Why a case that leans on the server dropping a repeated transaction id is
/// not judged on this one, or false. mrgd does it from 0.1.1; the version is
/// the server's own, handed over by whoever started it.
Object _serverKeepsRepeats(String? version) {
  if (version == null) return 'BC_WIRE_HS_VERSION is not set';
  final n = version.split('.').map((p) => int.tryParse(p) ?? 0).toList();
  while (n.length < 3) {
    n.add(0);
  }
  final old = n[0] == 0 && (n[1] == 0 || (n[1] == 1 && n[2] < 1));
  return old ? 'mrgd $version keeps repeats; dropped from mrgd 0.1.1' : false;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final hs = Platform.environment['BC_WIRE_HS'];
  final required = Platform.environment['BC_WIRE_REQUIRED'] == '1';
  final noServer = hs == null && !required;

  test(
    'a scheduled message the core holds is not queued twice',
    () async {
      expect(hs, isNotNull, reason: 'BC_WIRE_REQUIRED without BC_WIRE_HS');
      final stand = await _Stand.open(hs!);
      stand.proxy.refuseSends = true;
      await stand.due('held');
      await stand.restart();
      await stand.due('held');
      stand.proxy.refuseSends = false;
      await stand.restart();
      await stand.holds(1, 'the core held it across a restart');
    },
    skip: noServer ? 'BC_WIRE_HS is not set' : false,
    timeout: const Timeout(Duration(minutes: 5)),
  );

  test(
    'a message scheduled into a room sync has not brought yet waits for it',
    () async {
      final stand = await _Stand.open(hs!);
      stand.proxy.holdSync = true;
      stand.roomId = (await stand.backend.createRoom(name: 'new'))!;
      final sent = stand.due('early');
      await Future<void>.delayed(const Duration(seconds: 5));
      expect(
        (await AccountRecords.at(
          '/docs/barechat.db',
        ).list('scheduled')).values.join(),
        isNot(contains('failure')),
        reason: 'not having the room yet is not being refused',
      );
      stand.proxy.holdSync = false;
      await sent;
      await stand.holds(1, 'scheduled into a new room');
    },
    skip: noServer ? 'BC_WIRE_HS is not set' : false,
    timeout: const Timeout(Duration(minutes: 5)),
  );

  test(
    'a scheduled message is in the room once when the answer or the record is '
    'lost',
    () async {
      final stand = await _Stand.open(hs!);
      stand.proxy.loseAnswers = 1;
      await stand.due('lost-answer');
      await stand.holds(1, 'the answer to the send was lost');
      expect(stand.proxy.lost, 1);

      await stand.due('closed-early');
      await stand.holds(2, 'first send');
      await stand.restart();
      await stand.due('closed-early');
      await stand.holds(2, 'sent again after a restart');
    },
    skip: noServer
        ? 'BC_WIRE_HS is not set'
        : _serverKeepsRepeats(Platform.environment['BC_WIRE_HS_VERSION']),
    timeout: const Timeout(Duration(minutes: 5)),
  );
}
