// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Red master 05.12: media_autosave_gallery failed with "MediaAutoSave: <event>
// not saved: DecryptMedia failed: no such job". The core keys a decrypt job by
// its job id and drops the slot at the first poll that reads the result; the
// open chat's bubble decrypts the same attachment under job id = event id. The
// auto-save used the bare event id too, so one of the two lost its job.
import 'dart:async';
import 'dart:io';

import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/features/media_autosave.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('auto-save fetch does not share a core job slot with the bubble decrypt', () async {
    final tmp = await Directory.systemTemp.createTemp('autosave_job');
    addTearDown(() => tmp.delete(recursive: true));
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => tmp.path,
    );
    final plain = File('${tmp.path}/plain.bin')..writeAsStringSync('bytes');

    // Core semantics: one slot per job id; a second start under a live id
    // replaces (aborts) the first, whose poll then ends in "no such job".
    final live = <String, Completer<String?>>{};
    Future<String?> core(String jobId, String fileJson) {
      final old = live[jobId];
      if (old != null) {
        old.completeError(Exception('DecryptMedia failed: no such job'));
      }
      final c = Completer<String?>();
      live[jobId] = c;
      Future<void>.delayed(const Duration(milliseconds: 20), () {
        if (!c.isCompleted) c.complete(plain.path);
      });
      return c.future;
    }

    final fetch = buildAutoSaveFetcher(
      download: (req) async {
        final dest = req['dest'] as String;
        File(dest).writeAsStringSync('downloaded');
        return {'path': dest, 'content_type': null, 'size': 10};
      },
      decrypt: core,
    );
    final ev = BCEvent(
      r'$ev1',
      senderId: '@bob:x',
      body: 'pic.jpg',
      messageType: 'm.image',
      eventType: 'm.room.message',
      originServerTs: 2000,
      content: {
        'msgtype': 'm.image',
        'body': 'pic.jpg',
        'file': {'url': 'mxc://x/ev1'},
      },
    );
    // The chat bubble starts its decrypt of the same attachment (job id = event id).
    final bubble = core(ev.id, '{}');
    final path = await fetch('!r:x', ev, 'pic.jpg');
    expect(await bubble, plain.path);
    expect(path, isNotNull);
    expect(File(path!).readAsStringSync(), 'bytes');
  });
}
