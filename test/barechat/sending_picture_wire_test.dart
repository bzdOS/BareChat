// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// A picture and a video sent while the network is gone, on the real core and a
// real server: the bubble has the picture from the send on, the core's queue
// gives the same bytes after the account is opened again, and the send arrives.
//
// Run like account_switch_wire_test.dart (BC_WIRE_HS).

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:barechat/barechat/app/account_manager.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/features/outgoing_preview.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:barechat/barechat/ui/widgets/bubble/pending_media.dart';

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

/// Forwards to the server until told the network is down; on its own isolate so
/// a core call that holds the test's isolate cannot stall the traffic. A socket
/// whose peer went away while it was written to says so on [Socket.done]: left
/// alone, that error ends the isolate, and the port then takes connections that
/// nobody answers.
Future<void> _link(List<Object> args) async {
  final [ready as SendPort, host as String, port as int] = args;
  final server = await ServerSocket.bind('127.0.0.1', 0);
  final open = <Socket>{};
  var down = false;
  server.listen((near) async {
    near.done.ignore();
    if (down) return near.destroy();
    final Socket far;
    try {
      far = await Socket.connect(host, port);
    } on SocketException {
      return near.destroy();
    }
    far.done.ignore();
    void end() {
      near.destroy();
      far.destroy();
      open.removeAll([near, far]);
    }

    if (down) return end();
    open.addAll([near, far]);
    near.listen(far.add, onDone: end, onError: (_) => end());
    far.listen(near.add, onDone: end, onError: (_) => end());
  });
  final control = ReceivePort();
  ready.send([server.port, control.sendPort]);
  await for (final message in control) {
    final [isDown as bool, done as SendPort] = message as List;
    down = isDown;
    if (down) {
      for (final s in [...open]) {
        s.destroy();
      }
      open.clear();
    }
    done.send(null);
  }
}

/// A 1x1 PNG.
final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8DwHwAFBQIAX8jx0gAAAABJRU5ErkJggg==',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final hs = Platform.environment['BC_WIRE_HS'];
  final required = Platform.environment['BC_WIRE_REQUIRED'] == '1';
  test(
    'a picture being sent is there before, during and after a reopening',
    () async {
      expect(hs, isNotNull, reason: 'BC_WIRE_REQUIRED without BC_WIRE_HS');
      HttpOverrides.global = null;
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      final ready = ReceivePort();
      final real = Uri.parse(hs!);
      final died = ReceivePort()
        ..listen((e) => fail('the link to the server ended: $e'));
      addTearDown(died.close);
      final proxy = await Isolate.spawn(_link, [
        ready.sendPort,
        real.host,
        real.port,
      ], onError: died.sendPort);
      addTearDown(proxy.kill);
      final [int port, SendPort link] = await ready.first as List;
      Future<void> network({required bool up}) async {
        final done = ReceivePort();
        link.send([!up, done.sendPort]);
        await done.first;
      }

      final via = 'http://127.0.0.1:$port';
      final run = DateTime.now().microsecondsSinceEpoch;
      final names = ['bcsp_a$run', 'bcsp_b$run'];
      final ids = ['@${names[0]}:localhost', '@${names[1]}:localhost'];
      final root = await Directory.systemTemp.createTemp('bcsp');
      PathProviderPlatform.instance = _Docs(root.path);
      AccountManager.resetDocsDirCacheForTest();
      AccountManager.resetForTest();
      for (final n in names) {
        await _register(hs, n);
      }
      final backend = BareChatBackend();
      final manager = AccountManager();
      Future<bool> until(FutureOr<bool> Function() done, [int n = 600]) async {
        for (var i = 0; i < n; i++) {
          if (await done()) return true;
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
        return false;
      }

      final rooms = <String>[];
      for (var i = 0; i < 2; i++) {
        await backend.init(dbPath: '${root.path}/$i.db');
        await backend.login(via, names[i], _password);
        await backend.startSync();
        if (i == 0) {
          for (final encrypt in [false, true]) {
            rooms.add(
              (await backend.createRoom(
                name: 'room $encrypt',
                encrypt: encrypt,
              ))!,
            );
          }
        }
        await manager.addAccount(userId: ids[i], homeserver: via);
      }
      Future<void> open(int i) async {
        await manager.switchTo(
          manager.accounts.indexWhere((a) => a.userId == ids[i]),
        );
      }

      Future<Uint8List> fileOf(String url, String roomId) async {
        final path = await backend.decryptMedia(
          'pending-${url.hashCode}',
          jsonEncode({'url': url, 'room_id': roomId}),
        );
        return File(path!).readAsBytes();
      }

      for (final roomId in rooms) {
        await open(0);
        expect(
          await until(() => backend.rooms.any((r) => r.id == roomId)),
          isTrue,
        );
        await network(up: false);
        final chat = ChatController(roomId, BareChatBackend.screen());
        final poster = Uint8List.fromList([..._png, 0]);
        final sends = [
          chat.sendMedia(_png, 'image/png', 'photo.png', 'm.image'),
          chat.sendMedia(
            Uint8List(4000),
            'video/mp4',
            'clip.mp4',
            'm.video',
            thumbnailBytes: poster,
            thumbnailMimeType: 'image/png',
          ),
        ];
        // Before anything left the device.
        expect(await until(() => chat.events.length >= 2, 50), isTrue);
        for (final e in chat.events.take(2)) {
          expect(isPendingMedia(e), isTrue, reason: e.body);
          expect(OutgoingPreview.of(e), isNotNull, reason: e.body);
        }
        await Future.wait(sends);
        chat.dispose();
        OutgoingPreview.clear();

        await open(1);
        await open(0);
        final again = ChatController(roomId, BareChatBackend.screen());
        await again.loadMessages();
        List<BCEvent> waiting() => again.events
            .where((e) => e.content?['x_local_media'] != null)
            .toList();
        expect(
          await until(() => waiting().length == 2),
          isTrue,
          reason: '${await backend.getPendingSends(roomId)}',
        );
        for (final e in waiting()) {
          expect(isPendingMedia(e), isTrue);
          final image = e.messageType == 'm.image';
          expect(
            await fileOf(e.content!['x_local_media'] as String, roomId),
            image ? _png : Uint8List(4000),
          );
          expect(e.content!['info']['size'], image ? _png.length : 4000);
          if (!image) {
            expect(
              await fileOf(e.content!['x_local_thumbnail'] as String, roomId),
              poster,
            );
          }
        }

        await network(up: true);
        expect(
          await until(
            () async => (await backend.getPendingSends(roomId)).isEmpty,
            1200,
          ),
          isTrue,
        );
        again.dispose();
      }
    },
    skip: hs == null && !required ? 'BC_WIRE_HS not set' : false,
    timeout: const Timeout(Duration(minutes: 8)),
  );
}
