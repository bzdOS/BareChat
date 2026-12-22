// The hub page's calls on the real core library: a new hub in an empty
// directory, a task added and closed, the view in the shape the board draws.
import 'dart:ffi';
import 'dart:io';

import 'package:barechat/barechat/agent/hub/hub_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

bool get _coreHasHub {
  for (final profile in const ['debug', 'release']) {
    final path = 'native/barechat_core/target/$profile/libbarechat_core.so';
    if (File(path).existsSync()) {
      return DynamicLibrary.open(path).providesSymbol('barechat_hub_open');
    }
  }
  return false;
}

List<String> _titles(Map<String, dynamic> view, String column) => [
  for (final widget in (view['widgets'] as List).whereType<Map>())
    if (widget['type'] == 'TaskCard')
      if ((widget['data'] as Map?)?['columns'] case final Map columns)
        if (columns[column] case final List cards)
          for (final card in cards.whereType<Map>()) '${card['title']}',
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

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
    },
    skip: _coreHasHub ? false : 'no core library with the hub was built',
  );
}
