// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// What a confirmation card of the agent shows, and where the key of the user's
// own provider may be sent.
import 'package:barechat/barechat/agent/domain/agent_provider.dart';
import 'package:barechat/barechat/agent/domain/agent_store.dart';
import 'package:barechat/barechat/agent/domain/agent_tools.dart';
import 'package:barechat/barechat/agent/domain/shown_text.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_secure_storage/test/test_flutter_secure_storage_platform.dart';
import 'package:flutter_secure_storage_platform_interface/flutter_secure_storage_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('the confirmation card', () {
    test('what it shows is what is sent: no unseen direction marks', () async {
      final sent = <String>[];
      final tool = SendMessageToContactTool(
        roomName: (_) => 'Family',
        sender: (_, text) async => sent.add(text),
      );
      final c = tool.confirmation({
        'room_id': '!r:x',
        'text': 'pay \u202Eeno\u202C now\u200B\nok \u{1F468}\u200D\u{1F469}',
      })!;
      expect(c.text, 'pay eno now\nok \u{1F468}\u200D\u{1F469}');
      expect(c.roomId, '!r:x');
      await tool.run({'room_id': '!r:x', 'text': c.text});
      expect(sent, [c.text]);
    });

    test('a name is one line without them; arguments spell them out', () {
      expect(plainName('Ann\u2067a\n\n  B\u0007'), 'Anna B');
      expect(spelledText('a\u202Eb'), r'a\u202eb');
    });
  });

  group('the key of the user\'s own provider', () {
    late Map<String, String> secure;
    setUp(() {
      SharedPreferences.setMockInitialValues({});
      secure = {};
      FlutterSecureStoragePlatform.instance = TestFlutterSecureStoragePlatform(
        secure,
      );
    });
    final store = AgentStore(secure: const FlutterSecureStorage());

    test('is given for the address it was saved for and no other', () async {
      await store.saveKey('new', AgentProvider.custom, 'https://b.org/v1/');
      expect(
        await store.readKey(AgentProvider.custom, 'https://b.org/v1'),
        'new',
      );
      expect(
        await store.readKey(AgentProvider.custom, 'https://a.org/v1'),
        isNull,
      );
      expect(await store.readKey(AgentProvider.custom), isNull);
      expect(await store.hasKey(AgentProvider.custom), isTrue);
      await store.removeKey(AgentProvider.custom);
      expect(secure, isEmpty);
    });

    test('saved by an earlier build it belongs to the address saved then, '
        'also when the address is changed first', () async {
      SharedPreferences.setMockInitialValues({
        AgentStore.customBasePref: 'https://a.org/v1',
      });
      secure[AgentProvider.custom.keyName] = 'old';
      await store.saveSelection(AgentProvider.custom, 'm', 'https://b.org/v1');
      expect(
        await store.readKey(AgentProvider.custom, 'https://b.org/v1'),
        isNull,
      );
      expect(
        await store.readKey(AgentProvider.custom, 'https://a.org/v1'),
        'old',
      );
    });
  });
}
