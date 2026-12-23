// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:convert';
import 'dart:io';

import 'package:barechat/barechat/app/desktop_prefs_store.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory dir;
  late File file;
  DesktopPrefsStore open() => DesktopPrefsStore(directory: () async => dir);

  setUp(() {
    dir = Directory.systemTemp.createTempSync('prefs_store');
    file = File('${dir.path}/shared_preferences.json');
  });
  tearDown(() => dir.deleteSync(recursive: true));

  test('reads the file of the stock store and keeps its keys', () async {
    file.writeAsStringSync('{"flutter.a":"one","flutter.l":["x"],"other":1}');
    final store = open();
    expect(await store.getAll(), {
      'flutter.a': 'one',
      'flutter.l': ['x'],
    });
    expect(await store.setValue('Bool', 'flutter.b', true), isTrue);
    expect(await store.remove('flutter.a'), isTrue);
    expect(json.decode(file.readAsStringSync()), {
      'flutter.l': ['x'],
      'other': 1,
      'flutter.b': true,
    });
    await store.clear();
    expect(await open().getAllWithPrefix(''), {'other': 1});
  });

  test('a burst of changes is written together, none is lost', () async {
    final store = open();
    await store.getAll();
    final done = [
      for (var i = 0; i < 50; i++)
        store.setValue('Int', 'flutter.k$i', i),
    ];
    expect(file.existsSync(), isFalse, reason: 'nothing on the caller');
    expect(await Future.wait(done), everyElement(isTrue));
    expect(store.writes, lessThanOrEqualTo(2));
    expect(await open().getAll(), hasLength(50));
    expect(File('${file.path}.tmp').existsSync(), isFalse);
  });
}
