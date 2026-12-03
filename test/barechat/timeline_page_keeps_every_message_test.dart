// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/generated/settings.g.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Body lengths mirror what a live room returned on 05.10 (3..95 characters),
/// where a page of eight messages rendered as eight rows.
List<BCEvent> messagePage() => [
  BCEvent(
    r'$m1',
    senderId: '@chat:example.org',
    body: 'one',
    messageType: 'm.text',
    eventType: 'm.room.message',
  ),
  BCEvent(
    r'$m2',
    senderId: '@chat:example.org',
    body: 'two words here',
    messageType: 'm.text',
    eventType: 'm.room.message',
  ),
  BCEvent(
    r'$m3',
    senderId: '@chat:example.org',
    body:
        'three: a somewhat longer sentence that should wrap onto a second line',
    messageType: 'm.text',
    eventType: 'm.room.message',
  ),
  BCEvent(
    r'$m4',
    senderId: '@chat:example.org',
    body: '4',
    messageType: 'm.text',
    eventType: 'm.room.message',
  ),
  BCEvent(
    r'$m5',
    senderId: '@chat:example.org',
    body: 'five five five five five five five five five five five',
    messageType: 'm.text',
    eventType: 'm.room.message',
  ),
  BCEvent(
    r'$m6',
    senderId: '@chat:example.org',
    body: '6',
    messageType: 'm.text',
    eventType: 'm.room.message',
  ),
  BCEvent(
    r'$m7',
    senderId: '@chat:example.org',
    body:
        'seven seven seven seven seven seven seven seven seven seven seven seven seven seven seven',
    messageType: 'm.text',
    eventType: 'm.room.message',
  ),
  BCEvent(
    r'$m8',
    senderId: '@chat:example.org',
    body: 'eight',
    messageType: 'm.text',
    eventType: 'm.room.message',
  ),
];

/// A fake covering only what these tests touch; `noSuchMethod` keeps the rest
/// of the interface out of the file.
class _FakeBackend implements MatrixBackend {
  @override
  String? get userId => '@me:localhost';

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    BareChatBackend.injectTestBackend(_FakeBackend());
  });
  tearDown(BareChatBackend.resetBackend);

  ChatController controller() {
    final ctrl = ChatController('!room:example.org', BareChatBackend());
    addTearDown(ctrl.dispose);
    return ctrl;
  }

  test('a page of eight messages reaches the timeline as eight rows', () {
    final ctrl = controller();
    ctrl.events = messagePage();

    expect(ctrl.filteredEvents.length, 8);
    expect(
      ctrl.filteredEvents.map((e) => e.id).toList(),
      messagePage().map((e) => e.id).toList(),
    );
  });

  test('a message with an empty body is not mistaken for state noise', () {
    final ctrl = controller();
    ctrl.events = [
      BCEvent(
        r'$empty',
        senderId: '@chat:example.org',
        messageType: 'm.text',
        eventType: 'm.room.message',
      ),
      BCEvent(
        r'$after',
        senderId: '@chat:example.org',
        body: 'after the empty one',
        messageType: 'm.text',
        eventType: 'm.room.message',
      ),
    ];

    expect(ctrl.filteredEvents.length, 2);
  });

  test(
    'a membership event leaves only when the hide toggle asks for it',
    () async {
      final ctrl = controller();
      ctrl.events = [
        ...messagePage(),
        BCEvent(
          r'$member',
          senderId: '@chat:example.org',
          eventType: 'm.room.member',
        ),
      ];

      expect(ctrl.filteredEvents.length, 9);

      await AppState().setBool(SettingKeys.hideStateEvents, true);
      final filtered = ctrl.filteredEvents;

      expect(filtered.length, 8);
      expect(filtered.map((e) => e.id), isNot(contains(r'$member')));
      expect(
        filtered.map((e) => e.id).toList(),
        messagePage().map((e) => e.id).toList(),
      );
    },
  );
}
