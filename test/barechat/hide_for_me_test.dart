// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/hidden_messages.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Thin implements MatrixBackend {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

// covers: REQ-CHAT-071
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    HiddenMessages.resetMemory();
    BareChatBackend.injectTestBackend(_Thin());
  });
  tearDown(BareChatBackend.resetBackend);

  BCEvent msg(String id) => BCEvent(
    id,
    senderId: 'u',
    body: 'text $id',
    messageType: 'm.text',
    eventType: 'm.room.message',
  );
  List<String> ids(ChatController c) => c.events.map((e) => e.id).toList();

  test(
    'hide removes the message, others stay, still gone after reload',
    () async {
      final c = ChatController('!r:x', BareChatBackend());
      await c.hiddenIdsLoaded;
      c.events = [msg('\$a'), msg('\$b'), msg('\$c')];
      await c.hideForMe(c.events[1]);
      expect(ids(c), ['\$a', '\$c']);
      // a later sync delivering the same events again must not bring it back
      c.events = [msg('\$a'), msg('\$b'), msg('\$c')];
      expect(ids(c), ['\$a', '\$c']);

      // fresh controller, fresh memory: only storage remains
      HiddenMessages.resetMemory();
      final c2 = ChatController('!r:x', BareChatBackend());
      await c2.hiddenIdsLoaded;
      c2.events = [msg('\$a'), msg('\$b'), msg('\$c')];
      expect(ids(c2), ['\$a', '\$c']);
      // another room is untouched
      final c3 = ChatController('!other:x', BareChatBackend());
      await c3.hiddenIdsLoaded;
      c3.events = [msg('\$b')];
      expect(ids(c3), ['\$b']);
    },
  );

  test('a hidden pinned message is not shown as pinned', () async {
    final c = ChatController('!r:x', BareChatBackend());
    await c.hiddenIdsLoaded;
    c.events = [msg('\$a'), msg('\$b')];
    c.pinnedEventIds = ['\$a', '\$b'];
    await c.hideForMe(c.events[0]);
    expect(c.visiblePinnedEventIds, ['\$b']);
  });
}
