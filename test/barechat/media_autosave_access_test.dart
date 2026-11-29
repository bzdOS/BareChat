// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
import 'dart:async';
import 'dart:io';

import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/features/media_autosave.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Sink implements AutoSaveSink, AutoSaveAccess {
  bool access = true;
  bool grant = true;
  int requests = 0;
  int saves = 0;
  @override
  Future<bool> hasAccess() async => access;
  @override
  Future<bool> requestAccess() async {
    requests++;
    return grant;
  }

  @override
  Future<bool> save(String path, String name, AutoSaveKind kind) async {
    saves++;
    return true;
  }
}

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.dir);
  final String dir;
  @override
  Future<String?> getTemporaryPath() async => dir;
}

class _Closing extends http.BaseClient {
  _Closing(this._inner);
  final http.Client _inner;
  bool closed = false;
  @override
  Future<http.StreamedResponse> send(http.BaseRequest r) => _inner.send(r);
  @override
  void close() {
    closed = true;
    _inner.close();
  }
}

BCEvent _ev(String id) => BCEvent(
  id,
  senderId: '@bob:x',
  body: 'v.mp4',
  messageType: 'm.video',
  eventType: 'm.room.message',
  originServerTs: 2000,
  content: {'msgtype': 'm.video', 'body': 'v.mp4', 'url': 'mxc://x/$id'},
);

void main() {
  late Directory tmp;
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    tmp = Directory.systemTemp.createTempSync('autosave_acc');
    PathProviderPlatform.instance = _Paths(tmp.path);
  });

  MediaAutoSave make(_Sink sink, void Function() onFetch) => MediaAutoSave(
    prefs: SharedPreferences.getInstance,
    fetcher: (r, ev, n) async {
      onFetch();
      final f = File('${tmp.path}/$n')..writeAsStringSync('b');
      return f.path;
    },
    sink: sink,
    ownUserId: () => '@me:x',
    nowMs: () => 1000,
  );

  test('switch on asks for access; refusal keeps it off', () async {
    final sink = _Sink()..grant = false;
    final a = make(sink, () {});
    expect(await a.enableWithAccess('!r'), isFalse);
    expect(sink.requests, 1);
    expect(await a.isEnabled('!r'), isFalse);
    sink.grant = true;
    expect(await a.enableWithAccess('!r'), isTrue);
    expect(await a.isEnabled('!r'), isTrue);
  });

  test('sync path never requests; no access skips and retries later', () async {
    final sink = _Sink();
    var fetches = 0;
    final a = make(sink, () => fetches++);
    await a.enableWithAccess('!r');
    sink.requests = 0;
    sink.access = false;
    expect(await a.handle('!r', [_ev(r'$e1')]), 0);
    expect(fetches, 0);
    expect(sink.saves, 0);
    expect(sink.requests, 0);
    sink.access = true;
    expect(await a.handle('!r', [_ev(r'$e1')]), 1);
    expect(sink.requests, 0);
  });

  test('platform sink: gallery request only via requestAccess', () async {
    var has = false, reqs = 0;
    final s = PlatformAutoSaveSink(
      gallery: true,
      galHasAccess: () async => has,
      galRequestAccess: () async {
        reqs++;
        return true;
      },
    );
    expect(await s.hasAccess(), isFalse);
    expect(await s.save('/nope', 'a.jpg', AutoSaveKind.image), isFalse);
    expect(reqs, 0);
    expect(await s.requestAccess(), isTrue);
    expect(reqs, 1);
    has = true;
    expect(await s.requestAccess(), isTrue);
    expect(reqs, 1);
  });

  test('plain body is streamed to the file and the client is closed', () async {
    final server = await HttpServer.bind('127.0.0.1', 0);
    addTearDown(() => server.close(force: true));
    final release = Completer<void>();
    server.listen((req) async {
      req.response.bufferOutput = false;
      req.response.add(List.filled(1000, 7));
      await req.response.flush();
      await release.future;
      req.response.add(List.filled(1000, 8));
      await req.response.close();
    });
    final client = _Closing(http.Client());
    final fetch = buildAutoSaveFetcher(
      resolveMxc: (m) => 'http://127.0.0.1:${server.port}/m',
      accessToken: () => 't',
      decrypt: (a, b) async => null,
      clientFactory: () => client,
    );
    final fut = fetch('!r', _ev(r'$e1'), 'v.mp4');
    final dir = Directory('${tmp.path}/barechat_autosave');
    var partial = 0;
    for (var i = 0; i < 100 && partial == 0; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
      if (dir.existsSync()) {
        for (final f in dir.listSync().whereType<File>()) {
          partial += f.lengthSync();
        }
      }
    }
    expect(partial, greaterThan(0), reason: 'file grows before body ends');
    release.complete();
    final path = await fut;
    expect(File(path!).lengthSync(), 2000);
    expect(client.closed, isTrue);
  });

  test('non-200 returns null and closes the client', () async {
    final server = await HttpServer.bind('127.0.0.1', 0);
    addTearDown(() => server.close(force: true));
    server.listen((req) async {
      req.response.statusCode = 404;
      await req.response.close();
    });
    final client = _Closing(http.Client());
    final fetch = buildAutoSaveFetcher(
      resolveMxc: (m) => 'http://127.0.0.1:${server.port}/m',
      accessToken: () => null,
      decrypt: (a, b) async => null,
      clientFactory: () => client,
    );
    expect(await fetch('!r', _ev(r'$e2'), 'v.mp4'), isNull);
    expect(client.closed, isTrue);
  });
}
