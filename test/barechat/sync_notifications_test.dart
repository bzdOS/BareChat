// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/domain/notification_strings.dart';
import 'package:barechat/barechat/domain/sync_usecase.dart';
import 'package:barechat/barechat/generated/settings.g.dart';
import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_test/flutter_test.dart';
import 'package:barechat/l10n/l10n.dart';
import 'notification_l10n_en.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeBackend implements MatrixBackend {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final useCase = SyncUseCase(_FakeBackend());
  late L10n ru;
  setUpAll(() async {
    await loadEnL10n();
    ru = await L10n.delegate.load(const Locale('ru'));
  });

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
    expect(useCase.reactionNotificationText(ev, enL10n), 'Reacted with 🔥');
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
    expect(useCase.reactionNotificationText(ev, enL10n), isNull);
  });

  test('null event yields null notification text', () {
    expect(useCase.reactionNotificationText(null, enL10n), isNull);
  });

  test('showContent on -> message body shown with sender prefix', () {
    final ev = BCEvent(
      'e3',
      senderId: '@b:o',
      body: 'secret',
      eventType: 'm.room.message',
    );
    expect(useCase.notificationBody(ev, enL10n), 'b: secret');
  });

  test(
    'showContent off -> generic "New message" hides the body (#49/#1588)',
    () async {
      final state = AppState();
      await state.setBool(SettingKeys.showContent, false);
      final ev = BCEvent(
        'e4',
        senderId: '@b:o',
        body: 'secret',
        eventType: 'm.room.message',
      );
      expect(useCase.notificationBody(ev, enL10n), 'New message');
    },
  );

  test('showContent on -> reaction text still shown', () async {
    final state = AppState();
    await state.setBool(SettingKeys.showContent, true);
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
    expect(useCase.notificationBody(ev, enL10n), 'Reacted with 🔥');
  });

  group('Russian notification text', () {
    test('reaction, generic and sender fallback come out in Russian', () async {
      final reaction = BCEvent(
        'r1',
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
      await AppState().setBool(SettingKeys.showContent, true);
      expect(useCase.reactionNotificationText(reaction, ru), 'Реакция: 🔥');
      expect(useCase.notificationBody(reaction, ru), 'Реакция: 🔥');
      await AppState().setBool(SettingKeys.showContent, false);
      final msg = BCEvent(
        'm1',
        senderId: '@b:o',
        body: 'secret',
        eventType: 'm.room.message',
      );
      expect(useCase.notificationBody(msg, ru), 'Новое сообщение');
    });

    test('channel names and action labels are Russian', () {
      expect(useCase.androidChannelFor('default', ru).channelName, 'Сообщения');
      expect(
        useCase.androidChannelFor('silent', ru).channelName,
        'Сообщения (без звука)',
      );
      final actions = SyncUseCase.messageNotificationActions(ru);
      expect(actions.map((a) => a.title), ['Ответить', 'Отметить как прочитанное']);
      expect(actions.first.inputs.single.label, 'Сообщение');
      final darwin = darwinMessageCategories(ru).single.actions;
      expect(darwin.map((a) => a.title), ['Ответить', 'Отметить как прочитанное']);
    });

    test('the loader picks the in-app language override', () async {
      await AppState().setLocale('ru');
      final l10n = await loadNotificationL10n();
      expect(l10n.chatViewNewMessageTooltip, 'Новое сообщение');
      await AppState().setLocale('en');
      expect(
        (await loadNotificationL10n()).chatViewNewMessageTooltip,
        'New message',
      );
      await AppState().setLocale('');
    });
  });
}
