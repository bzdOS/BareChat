// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
import 'dart:io';

import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/features/media_autosave.dart';
import 'package:flutter_test/flutter_test.dart';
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

  test('plain attachment is downloaded by the core into the autosave file', () async {
    final requests = <Map<String, dynamic>>[];
    final fetch = buildAutoSaveFetcher(
      download: (req) async {
        requests.add(req);
        final dest = req['dest'] as String;
        File(dest).writeAsBytesSync(List.filled(2000, 7));
        return {'path': dest, 'content_type': 'video/mp4', 'size': 2000};
      },
      decrypt: (a, b) async => null,
    );
    final path = await fetch('!r', _ev(r'$e1'), 'v.mp4');
    expect(requests.single['mxc'], r'mxc://x/$e1');
    expect(path, isNotNull);
    expect(File(path!).lengthSync(), 2000);
    expect(path, contains('barechat_autosave'));
  });

  test('a failed download returns null', () async {
    final fetch = buildAutoSaveFetcher(
      download: (req) async => {'error': 'HTTP 404'},
      decrypt: (a, b) async => null,
    );
    expect(await fetch('!r', _ev(r'$e2'), 'v.mp4'), isNull);
  });
}
