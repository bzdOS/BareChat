// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/domain/sync_usecase.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeBackend implements MatrixBackend {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final useCase = SyncUseCase(_FakeBackend());

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('reaction notification text uses the reaction key', () {
    final ev = BCEvent(
      'e1',
      senderId: '@bob:example.org',
      eventType: 'm.reaction',
      content: {
        'm.relates_to': {
          'rel_type': 'm.annotation',
          'event_id': 't1',
          'key': '🔥',
        },
      },
    );
    expect(useCase.reactionNotificationText(ev), 'Reacted with 🔥');
  });

  // covers: REQ-EMOJI-015 C1, C2
  test('normal message keeps its body (no reaction text)', () {
    final ev = BCEvent(
      'e2',
      senderId: '@bob:example.org',
      body: 'hello',
      messageType: 'm.text',
      eventType: 'm.room.message',
    );
    expect(useCase.reactionNotificationText(ev), isNull);
  });

  test('null event yields null notification text', () {
    expect(useCase.reactionNotificationText(null), isNull);
  });

  test('showContent on -> message body shown with sender prefix', () {
    final ev = BCEvent(
      'e3',
      senderId: '@b:o',
      body: 'secret',
      eventType: 'm.room.message',
    );
    expect(useCase.notificationBody(ev), 'b: secret');
  });

  test(
    'showContent off -> generic "New message" hides the body (#49/#1588)',
    () async {
      final state = AppState();
      await state.setBool('showContent', false);
      final ev = BCEvent(
        'e4',
        senderId: '@b:o',
        body: 'secret',
        eventType: 'm.room.message',
      );
      expect(useCase.notificationBody(ev), 'New message');
    },
  );

  test('showContent on -> reaction text still shown', () async {
    final state = AppState();
    await state.setBool('showContent', true);
    final ev = BCEvent(
      'e5',
      senderId: '@b:o',
      eventType: 'm.reaction',
      content: {
        'm.relates_to': {
          'rel_type': 'm.annotation',
          'event_id': 't',
          'key': '🔥',
        },
      },
    );
    expect(useCase.notificationBody(ev), 'Reacted with 🔥');
  });
}
