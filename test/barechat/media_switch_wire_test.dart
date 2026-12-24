// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// A file being sent when the account is switched, on the real core and a real
// server, read back from the server: it arrives from the account that sent it,
// or it stays unsent in its chat and arrives once when retried.
//
// Run like account_switch_wire_test.dart (BC_WIRE_HS).

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:barechat/barechat/app/account_manager.dart';
import 'package:barechat/barechat/app/outgoing_files.dart';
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final hs = Platform.environment['BC_WIRE_HS'];
  final required = Platform.environment['BC_WIRE_REQUIRED'] == '1';
  test(
    'a file being sent outlives a switch of account',
    () async {
      expect(hs, isNotNull, reason: 'BC_WIRE_REQUIRED without BC_WIRE_HS');
      HttpOverrides.global = null;
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      final run = DateTime.now().microsecondsSinceEpoch;
      final names = ['bcmd_a$run', 'bcmd_b$run'];
      final ids = ['@${names[0]}:localhost', '@${names[1]}:localhost'];
      final root = await Directory.systemTemp.createTemp('bcmd');
      PathProviderPlatform.instance = _Docs(root.path);
      AccountManager.resetDocsDirCacheForTest();
      AccountManager.resetForTest();
      final dbs = ['${root.path}/a.db', '${root.path}/b.db'];
      for (final n in names) {
        await _register(hs!, n);
      }
      final backend = BareChatBackend();
      final manager = AccountManager();
      Future<bool> until(FutureOr<bool> Function() done, [int n = 300]) async {
        for (var i = 0; i < n; i++) {
          if (await done()) return true;
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
        return false;
      }

      late String roomId;
      for (var i = 0; i < 2; i++) {
        await backend.init(dbPath: dbs[i]);
        await backend.login(hs!, names[i], _password);
        await backend.startSync();
        if (i == 0) {
          roomId = (await backend.createRoom(
            name: 'two',
            encrypt: false,
            inviteUserIds: [ids[1]],
          ))!;
        } else {
          await backend.joinRoom(roomId);
        }
        await manager.addAccount(userId: ids[i], homeserver: hs!);
      }
      final token =
          (await _call(
                'POST',
                Uri.parse('$hs/_matrix/client/v3/login'),
                body: {
                  'type': 'm.login.password',
                  'identifier': {'type': 'm.id.user', 'user': names[1]},
                  'password': _password,
                },
              ))['access_token']
              as String;
      Future<List<Map<String, dynamic>>> events() async =>
          ((await _call(
                    'GET',
                    Uri.parse(
                      '$hs/_matrix/client/v3/rooms/${Uri.encodeComponent(roomId)}/messages?dir=b&limit=200',
                    ),
                    token: token,
                  ))['chunk']
                  as List)
              .cast<Map<String, dynamic>>();
      Future<void> open(int i) async {
        await manager.switchTo(
          manager.accounts.indexWhere((a) => a.userId == ids[i]),
        );
        expect(
          await until(() => backend.rooms.any((r) => r.id == roomId)),
          isTrue,
        );
      }

      final once =
          (Platform.environment['BC_WIRE_HS_VERSION'] ?? '0.1.0').compareTo(
            '0.1.1',
          ) >=
          0;
      Future<List<String>> senders(String name) async => [
        for (final e in await events())
          if ((e['content'] as Map)['body'] == name) e['sender'] as String,
      ];
      Future<void> arrivedFromA(
        String name, {
        bool strictlyOnce = false,
      }) async {
        final there = await until(
          () async => (await senders(name)).isNotEmpty,
          600,
        );
        expect(there, isTrue, reason: '$name never arrived');
        await Future<void>.delayed(const Duration(seconds: 2));
        final got = await senders(name);
        expect(got.toSet(), {ids[0]}, reason: name);
        if (once || strictlyOnce) expect(got, hasLength(1), reason: name);
      }

      final sizes = [
        for (final s
            in (Platform.environment['BC_MEDIA_MB'] ?? '4,4,4,20').split(','))
          int.parse(s),
      ];
      for (var i = 0; i < sizes.length; i++) {
        await open(0);
        final name = 'file$i.bin';
        final sending = BareChatBackend.screen()
            .sendMedia(
              roomId,
              Uint8List(sizes[i] * 1024 * 1024),
              'application/octet-stream',
              name,
            )
            .then((_) => 'returned', onError: (Object e) => '${e.runtimeType}');
        await open(1);
        final kept = manager.takeKeptFiles();
        await sending.timeout(
          const Duration(seconds: 90),
          onTimeout: () => 'no answer',
        );
        await open(0);
        if (kept == 0) await arrivedFromA(name);
      }

      // Out of time before the queue has the file: it stays, unsent, in its chat.
      Future<void> keptAndRetried(
        String name,
        Future<int> Function() keep,
      ) async {
        expect(await keep(), 1, reason: '$name not kept');
        await open(1);
        await Future<void>.delayed(const Duration(seconds: 3));
        expect(
          await senders(name),
          isEmpty,
          reason: '$name went without being asked',
        );
        await open(0);
        final listed = [
          for (final p in await backend.getPendingSends(roomId))
            if ('$p'.contains(name)) p,
        ];
        expect(listed, hasLength(1), reason: '$name is not in its chat');
        expect(listed.single['can_retry'], isTrue, reason: '${listed.single}');
        expect(
          await backend.retryPendingSend(
            roomId,
            '${listed.single['transaction_id']}',
          ),
          'retried',
        );
        await arrivedFromA(name);
        expect(
          await until(
            () async => (await backend.getPendingSends(
              roomId,
            )).every((p) => !'$p'.contains(name)),
          ),
          isTrue,
          reason: '$name still listed after it arrived',
        );
      }

      await open(0);
      await keptAndRetried('slow.bin', () async {
        final sending = backend
            .sendMedia(
              roomId,
              Uint8List(48 * 1024 * 1024),
              'application/octet-stream',
              'slow.bin',
            )
            .then<Object?>((_) => 'returned', onError: (Object e) => e);
        final kept = await backend.keepUnsentMedia(limit: Duration.zero);
        await sending;
        return kept;
      });

      // Still waiting for the file before it: the core was never given it.
      await open(0);
      await keptAndRetried('waiting.bin', () {
        OutgoingFiles.expect(
          OutgoingFile(
            roomId,
            'waiting.bin',
            'application/octet-stream',
            () async => Uint8List(1024),
          ),
        );
        return backend.keepUnsentMedia(limit: Duration.zero);
      });

      manager.disposeBackgroundSessionsForTest();
      BareChatBackend.resetBackend();
      for (final db in dbs) {
        await RustSdkBackend.storeClosed(db);
      }
      await root.delete(recursive: true);
    },
    timeout: const Timeout(Duration(minutes: 9)),
    skip: hs == null && !required ? 'set BC_WIRE_HS to run' : false,
  );
}
