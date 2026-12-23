// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_AI_HEADER
// module: test/barechat/hub_real_core_test
// purpose: The hub page's calls on the real core library: a new hub in an empty
//   directory, a task added and closed, the view in the shape the board draws.
// intent: the library is the one the app's own loader finds, so a missing or
//   stale core fails here; only `BARECHAT_ALLOW_NO_CORE=1` skips, by name.
// END_AI_HEADER
import 'dart:convert';
import 'dart:io';

import 'package:barechat/barechat/agent/hub/hub_core.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

List<String> _titles(Map<String, dynamic> view, String column) => [
  for (final widget in (view['widgets'] as List).whereType<Map>())
    if (widget['type'] == 'TaskCard')
      if ((widget['data'] as Map?)?['columns'] case final Map columns)
        if (columns[column] case final List cards)
          for (final card in cards.whereType<Map>()) '${card['title']}',
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  test(
    'a new hub takes a task, closes it and says why it cannot join',
    () async {
      SharedPreferences.setMockInitialValues({});
      final dir = Directory.systemTemp.createTempSync('hub-real-core');
      addTearDown(() => dir.deleteSync(recursive: true));
      final core = HubCore(directory: () async => '${dir.path}/hub');

      final room = (await core.rooms()).single;
      expect(room.id, '!hub-home:hubd');
      expect(room.slug, 'home');

      final added =
          await core.call('task_add', {
                'title': 'write the report',
                'project': room.slug,
              })
              as Map;
      var view = await core.view(room.id);
      expect(_titles(view, 'open'), ['write the report']);
      expect(_titles(view, 'closed'), isEmpty);

      await core.call('task_set', {'id': added['id'], 'status': 'closed'});
      view = await core.view(room.id);
      expect(_titles(view, 'open'), isEmpty);
      expect(_titles(view, 'closed'), ['write the report']);

      expect((await core.status()).state, 'offline');
      await expectLater(
        core.join('{"key":"not-a-real-key"}'),
        throwsA(
          isA<HubError>().having((e) => e.message, 'message', isNotEmpty),
        ),
      );
      expect((await core.status()).joined, isFalse);

      // The full reset: the core lets go, the files are gone, and the next use
      // starts an empty hub.
      expect(await core.unsentIfOpen(), isFalse);
      await core.forgetLocal();
      expect(Directory('${dir.path}/hub').existsSync(), isFalse);
      expect(File('${dir.path}/hub.node').existsSync(), isFalse);
      view = await core.view((await core.rooms()).single.id);
      expect(_titles(view, 'closed'), isEmpty);
    },
    skip: _skip,
  );

  // The core writes the device key before it reaches for the repository, so a
  // port nobody listens on is enough to see how the key lies on disk.
  test('the device key on disk cannot be read without the storage key', () async {
    SharedPreferences.setMockInitialValues({});
    final dir = Directory.systemTemp.createTempSync('hub-real-key');
    addTearDown(() => dir.deleteSync(recursive: true));
    final made = await Process.run('ssh-keygen', [
      '-q', '-t', 'ed25519', '-N', '', '-C', '', '-f', '${dir.path}/pair', //
    ]);
    expect(made.exitCode, 0, reason: '${made.stderr}');
    final private = File('${dir.path}/pair').readAsStringSync();
    final record = jsonEncode({
      'url': 'ssh://git@127.0.0.1:1/hub.git',
      'host_key': File('${dir.path}/pair.pub').readAsStringSync().trim(),
      'node': 'bc-abcd1234',
      'key': private,
    });
    File('${dir.path}/pair').deleteSync();

    Future<String> hubDir() async => '${dir.path}/hub';
    final core = HubCore(directory: hubDir);
    await core.rooms();
    await expectLater(core.join(record), throwsA(isA<HubError>()));

    final kept = File('${dir.path}/hub/.git/mrgd-remote/key').readAsBytesSync();
    expect(latin1.decode(kept), startsWith('mrgd-sealed-key-1\n'));
    final body = private.split('\n')[1];
    for (final file in Directory('${dir.path}/hub').listSync(recursive: true).whereType<File>()) {
      expect(latin1.decode(file.readAsBytesSync()), isNot(contains(body)), reason: file.path);
    }
  }, skip: _skip);
}

final Object _skip = Platform.environment['BARECHAT_ALLOW_NO_CORE'] == '1'
    ? 'BARECHAT_ALLOW_NO_CORE=1: the hub core was not exercised'
    : false;
