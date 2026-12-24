// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Two accounts of one person in one chat, on the real core and a real
// homeserver: what a screen of the first account sends after the second was
// opened must not reach the chat at all. The server's senders are compared,
// not the picture.
//
// Run against a homeserver of your own:
//   BC_WIRE_HS=http://127.0.0.1:PORT [BC_WIRE_TOKEN_FILE=...] \
//     flutter test test/barechat/account_switch_wire_test.dart
// Skipped when BC_WIRE_HS is not set, unless BC_WIRE_REQUIRED=1 (the headless
// gate, which raises the server itself): there it fails instead.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:barechat/barechat/backend/rust_sdk_backend.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';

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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final hs = Platform.environment['BC_WIRE_HS'];
  final required = Platform.environment['BC_WIRE_REQUIRED'] == '1';

  test(
    'what the first account\'s screen sends after the switch is not sent',
    () async {
      expect(hs, isNotNull, reason: 'BC_WIRE_REQUIRED without BC_WIRE_HS');
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      // The test binding answers every request with 400 unless told not to.
      HttpOverrides.global = null;
      final run = DateTime.now().microsecondsSinceEpoch;
      final names = ['bcsw_a$run', 'bcsw_b$run'];
      final dirs = <Directory>[];
      for (final name in names) {
        await _register(hs!, name);
        dirs.add(await Directory.systemTemp.createTemp(name));
      }
      addTearDown(() async {
        BareChatBackend.resetBackend();
        for (final dir in dirs) {
          await RustSdkBackend.storeClosed(dir.path);
          await dir.delete(recursive: true);
        }
      });
      final backend = BareChatBackend();
      // As a switch does: open the store, sync, and the chat is there.
      Future<void> open(int account) async {
        await backend.init(dbPath: dirs[account].path);
        if (backend.isLoggedIn) await backend.startSync();
      }

      Future<void> synced(String roomId) async {
        for (var i = 0; i < 300; i++) {
          if (backend.rooms.any((r) => r.id == roomId)) return;
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
        fail('the room did not reach this account');
      }

      await open(0);
      await backend.login(hs!, names[0], _password);
      final roomId = (await backend.createRoom(
        name: 'two accounts',
        inviteUserIds: ['@${names[1]}:localhost'],
      ))!;
      await open(1);
      await backend.login(hs, names[1], _password);
      await backend.startSync();
      await backend.joinRoom(roomId);

      await open(0);
      await synced(roomId);
      final screenOfA = BareChatBackend.screen();
      await screenOfA.sendTextMessage(roomId, 'from a, before');
      await open(1);
      await synced(roomId);
      await expectLater(
        screenOfA.sendTextMessage(roomId, 'typed under a, sent under b'),
        throwsA(isA<SessionClosedError>()),
      );
      await BareChatBackend.screen().sendTextMessage(roomId, 'from b');

      final login = await _call(
        'POST',
        Uri.parse('$hs/_matrix/client/v3/login'),
        body: {
          'type': 'm.login.password',
          'identifier': {'type': 'm.id.user', 'user': names[0]},
          'password': _password,
        },
      );
      var senders = <String>[];
      for (var i = 0; i < 100 && senders.length < 2; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
        final page = await _call(
          'GET',
          Uri.parse(
            '$hs/_matrix/client/v3/rooms/${Uri.encodeComponent(roomId)}'
            '/messages?dir=b&limit=50',
          ),
          token: login['access_token'] as String,
        );
        senders = [
          for (final e in (page['chunk'] as List).reversed)
            if (e['type'] == 'm.room.message' ||
                e['type'] == 'm.room.encrypted')
              e['sender'] as String,
        ];
      }
      // Settle: a late message from the wrong account would still arrive.
      await Future<void>.delayed(const Duration(seconds: 2));
      expect(senders, ['@${names[0]}:localhost', '@${names[1]}:localhost']);
    },
    skip: hs == null && !required ? 'BC_WIRE_HS is not set' : false,
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
