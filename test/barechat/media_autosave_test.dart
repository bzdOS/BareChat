// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
import 'dart:io';

import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/features/media_autosave.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Sink implements AutoSaveSink {
  final List<String> saved = [];
  bool ok = true;
  @override
  Future<bool> save(String path, String name, AutoSaveKind kind) async {
    if (ok) saved.add('$name:${File(path).readAsStringSync()}');
    return ok;
  }
}

BCEvent _ev(
  String id, {
  String sender = '@bob:x',
  String type = 'm.image',
  int ts = 2000,
  bool redacted = false,
  String body = 'pic.jpg',
}) => BCEvent(
  id,
  senderId: sender,
  body: body,
  messageType: type,
  eventType: 'm.room.message',
  originServerTs: ts,
  redacted: redacted,
  content: {'msgtype': type, 'body': body, 'url': 'mxc://x/$id'},
);

void main() {
  late Directory tmp;
  late _Sink sink;
  late int fetches;
  late MediaAutoSave auto;

  MediaAutoSave make() => MediaAutoSave(
    prefs: SharedPreferences.getInstance,
    fetcher: (room, ev, name) async {
      fetches++;
      final f = File('${tmp.path}/${ev.id.hashCode}_$name')
        ..writeAsStringSync('bytes-${ev.id}');
      return f.path;
    },
    sink: sink,
    ownUserId: () => '@me:x',
    nowMs: () => 1000,
  );

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    tmp = Directory.systemTemp.createTempSync('autosave');
    sink = _Sink();
    fetches = 0;
    auto = make();
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  // covers: REQ-MEDIA-067
  test('off by default: nothing is fetched or saved', () async {
    expect(await auto.isEnabled('!r'), isFalse);
    expect(await auto.handle('!r', [_ev(r'$a')]), 0);
    expect(fetches, 0);
  });

  test(
    'on: saves others photos and videos, not own, not text, not redacted',
    () async {
      await auto.setEnabled('!r', true);
      final n = await auto.handle('!r', [
        _ev(r'$a'),
        _ev(r'$v', type: 'm.video', body: 'clip.mp4'),
        _ev(r'$own', sender: '@me:x'),
        _ev(r'$t', type: 'm.text'),
        _ev(r'$red', redacted: true),
        _ev(r'$old', ts: 500),
      ]);
      expect(n, 2);
      expect(sink.saved, [r'pic.jpg:bytes-$a', r'clip.mp4:bytes-$v']);
      expect(await auto.isEnabled('!other'), isFalse);
    },
  );

  test('each event is saved once, also after a restart and a resync', () async {
    await auto.setEnabled('!r', true);
    await auto.handle('!r', [_ev(r'$a')]);
    await auto.handle('!r', [_ev(r'$a')]);
    final restarted = make();
    await restarted.handle('!r', [_ev(r'$a')]);
    expect(sink.saved.length, 1);
    expect(fetches, 1);
  });

  test('a failed save is retried on a later sync, never duplicated', () async {
    await auto.setEnabled('!r', true);
    sink.ok = false;
    expect(await auto.handle('!r', [_ev(r'$a')]), 0);
    sink.ok = true;
    expect(await auto.handle('!r', [_ev(r'$a')]), 1);
    expect(await auto.handle('!r', [_ev(r'$a')]), 0);
  });

  test('a later redaction does not touch the saved file', () async {
    await auto.setEnabled('!r', true);
    await auto.handle('!r', [_ev(r'$a')]);
    await auto.handle('!r', [_ev(r'$a', redacted: true)]);
    expect(sink.saved.length, 1);
  });

  test('turning it off stops saving', () async {
    await auto.setEnabled('!r', true);
    await auto.setEnabled('!r', false);
    expect(await auto.handle('!r', [_ev(r'$a')]), 0);
  });

  test('file naming', () {
    expect(
      MediaAutoSave.fileName(
        _ev(r'$a', body: 'a b/c.jpeg'),
        AutoSaveKind.image,
      ),
      'a b_c.jpeg',
    );
    expect(
      MediaAutoSave.fileName(
        _ev(r'$a', body: 'отчёт 2026.jpg'),
        AutoSaveKind.image,
      ),
      'отчёт 2026.jpg',
    );
    final noExt = BCEvent(
      r'$abcdefghijklmnop',
      body: 'photo',
      messageType: 'm.image',
      eventType: 'm.room.message',
      content: {
        'info': {'mimetype': 'image/png'},
      },
    );
    // a body that is no file name is a caption
    expect(MediaAutoSave.fileName(noExt, AutoSaveKind.image), 'image.png');
  });

  test('a file saved unasked ends as a file of its kind does', () {
    String? named(String name, String? type, [AutoSaveKind? kind]) =>
        MediaAutoSave.fileName(
          BCEvent(
            r'$abcdefghijklmnop',
            body: 'see this',
            messageType: kind == AutoSaveKind.video ? 'm.video' : 'm.image',
            eventType: 'm.room.message',
            content: {
              'filename': name,
              'info': {'mimetype': ?type},
            },
          ),
          kind ?? AutoSaveKind.image,
        );
    for (final sent in ['a.exe', 'a.desktop', 'a.lnk', 'a.AppImage', 'a']) {
      expect(named(sent, 'image/png'), 'a.png', reason: sent);
      expect(named(sent, 'application/x-msdownload'), isNull, reason: sent);
      expect(named(sent, null), isNull, reason: sent);
    }
    expect(named('a.mp4', 'image/png'), 'a.png');
    expect(named('a.png', 'video/mp4', AutoSaveKind.video), 'a.mp4');
    expect(named('a.exe', 'image/png', AutoSaveKind.video), isNull);
    expect(named('фото 2026.01.02', 'image/jpeg'), 'фото 2026.01.02.jpg');
    expect(named('A.JPG', null), 'A.JPG');
  });

  test(
    'desktop sink copies into a BareChat subfolder, never overwriting',
    () async {
      final sink = PlatformAutoSaveSink(downloadsDir: () async => tmp);
      final src = File('${tmp.path}/src.bin')..writeAsStringSync('x');
      expect(await sink.save(src.path, 'p.jpg', AutoSaveKind.image), isTrue);
      expect(await sink.save(src.path, 'p.jpg', AutoSaveKind.image), isTrue);
      expect(File('${tmp.path}/BareChat/p.jpg').existsSync(), isTrue);
      expect(File('${tmp.path}/BareChat/p_1.jpg').existsSync(), isTrue);
    },
  );
}
