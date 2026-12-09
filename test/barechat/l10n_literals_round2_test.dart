// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// Second pass over the English literals: error texts, presence, the bulk
// redact status, the verification status and the reply bar's edit mode come
// from l10n. A call with no localisations (a test, a log) keeps the English
// text, a Russian run gets Russian with the right plural.
import 'package:barechat/barechat/domain/core_error_kind.dart';
import 'package:barechat/barechat/domain/location_beacon_usecase.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:barechat/barechat/ui/utils.dart';
import 'package:barechat/barechat/ui/widgets/chat_input.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late L10n en;
  late L10n ru;
  setUpAll(() async {
    en = await L10n.delegate.load(const Locale('en'));
    ru = await L10n.delegate.load(const Locale('ru'));
  });

  group('friendlyError', () {
    test('every kind the core gives has an English and a Russian text', () {
      for (final (kind, enText, ruText) in [
        (CoreErrorKind.notFound, 'Not found', 'Не найдено'),
        (CoreErrorKind.limitExceeded, 'Rate limited — slow down', 'Слишком много запросов — подождите'),
        (CoreErrorKind.userInUse, 'This username is taken', 'Это имя пользователя занято'),
        (CoreErrorKind.unrecognized, "This server doesn't support that yet", 'Этот сервер пока не поддерживает это'),
        (CoreErrorKind.timeout, 'Request timed out', 'Время ожидания запроса истекло'),
      ]) {
        final e = CoreError('whatever the server said', kind: kind);
        expect(friendlyError(e), enText, reason: '$kind');
        expect(friendlyError(e, en), enText, reason: '$kind');
        expect(friendlyError(e, ru), ruText, reason: '$kind');
      }
    });

    test('Dart does not read an errcode out of the text: only the core kind decides', () {
      for (final raw in ['M_NOT_FOUND', 'M_LIMIT_EXCEEDED', 'M_USER_IN_USE', 'M_UNRECOGNIZED', 'M_FORBIDDEN', 'M_UNKNOWN_TOKEN']) {
        expect(friendlyError(CoreError(raw)), 'Exception: $raw', reason: 'unclassified text stays as it is');
        expect(friendlyError(Exception(raw)), 'Exception: $raw', reason: raw);
      }
    });

    test('network and timeout words of a non-core exception still read as before', () {
      expect(friendlyError(Exception('SocketException: x'), ru), 'Ошибка сети — проверьте соединение');
      expect(friendlyError(Exception('connection timeout'), ru), 'Время ожидания запроса истекло');
    });

    test('the core error kinds are translated too', () {
      expect(friendlyError(const CoreError('x', kind: CoreErrorKind.notFound), ru), 'Не найдено');
      expect(friendlyError(const CoreError('x', kind: CoreErrorKind.timeout), ru), 'Время ожидания запроса истекло');
      expect(friendlyError(const CoreError('x', kind: CoreErrorKind.sessionExpired), ru), ru.loginErrorSessionExpired);
      expect(friendlyError(const CoreError('x', kind: CoreErrorKind.userInUse)), 'This username is taken');
    });
  });

  test('presence reads in the interface language and in English without one', () {
    expect(presenceLabel('online'), 'Online');
    expect(presenceLabel('unavailable'), 'Away');
    expect(presenceLabel('offline'), 'Offline');
    expect(presenceLabel('online', ru), 'В сети');
    expect(presenceLabel('unavailable', ru), 'Нет на месте');
    expect(presenceLabel('offline', ru), 'Не в сети');
    expect(presenceLabel(null, ru), '');
  });

  group('bulk redact', () {
    BulkRedactResult result(int attempted, int ok, {int failed = 0, bool cancelled = false}) => BulkRedactResult(
      attempted: attempted,
      succeeded: ok,
      failures: [for (var i = 0; i < failed; i++) BulkRedactFailure('e$i', 'r')],
      cancelled: cancelled,
    );

    test('the English summary is what it was', () {
      expect(result(352, 340, failed: 12).summary, 'Redacted 340 of 352 messages; 12 could not be redacted.');
      expect(result(1, 1).summary, 'Redacted 1 of 1 message.');
      expect(result(0, 0).summary, 'No messages found to redact.');
      expect(result(0, 0, cancelled: true).summary, 'Cancelled — no messages had been redacted yet.');
      expect(result(5, 3, failed: 2, cancelled: true).summary, 'Redacted 3 of 5 messages; 2 could not be redacted (cancelled before finishing).');
      expect(result(352, 340, failed: 12).summaryFor(en), result(352, 340, failed: 12).summary);
    });

    test('the Russian summary takes the plural of the message count', () {
      expect(result(1, 1).summaryFor(ru), 'Удалено 1 из 1 сообщения.');
      expect(result(2, 2).summaryFor(ru), 'Удалено 2 из 2 сообщений.');
      expect(result(5, 3, failed: 2).summaryFor(ru), 'Удалено 3 из 5 сообщений; не удалось удалить: 2.');
      expect(result(22, 20, failed: 2, cancelled: true).summaryFor(ru), 'Удалено 20 из 22 сообщений; не удалось удалить: 2 (отменено до завершения).');
      expect(result(0, 0).summaryFor(ru), 'Сообщений для удаления не найдено.');
    });

    test('the status line of the running dialog', () {
      expect(bulkRedactStatusText(null), 'Starting…');
      expect(bulkRedactStatusText(null, ru), 'Запуск…');
      const scanning = BulkRedactProgress(phase: BulkRedactPhase.scanning, scanned: 40);
      expect(bulkRedactStatusText(scanning), 'Scanning room history… (40 events checked)');
      expect(bulkRedactStatusText(scanning, ru), 'Просмотр истории комнаты… (проверено событий: 40)');
      const redacting = BulkRedactProgress(phase: BulkRedactPhase.redacting, total: 10, processed: 4, succeeded: 3, failed: 1);
      expect(bulkRedactStatusText(redacting), 'Redacting message 4 of 10… (3 done, 1 failed)');
      expect(bulkRedactStatusText(redacting, en), 'Redacting message 4 of 10… (3 done, 1 failed)');
      expect(bulkRedactStatusText(redacting, ru), 'Удаление сообщения 4 из 10… (готово: 3, с ошибкой: 1)');
      const clean = BulkRedactProgress(phase: BulkRedactPhase.redacting, total: 10, processed: 4, succeeded: 4);
      expect(bulkRedactStatusText(clean), 'Redacting message 4 of 10… (4 done)');
      expect(bulkRedactStatusText(clean, ru), 'Удаление сообщения 4 из 10… (готово: 4)');
    });
  });

  test('verification status', () {
    expect(verificationCancelMessage(null), 'Verification cancelled');
    expect(verificationCancelMessage('Cancelled by the other side'), 'Verification cancelled');
    expect(verificationCancelMessage('keys do not match'), 'Verification failed: keys do not match');
    expect(verificationCancelMessage(null, ru), 'Подтверждение отменено');
    expect(verificationCancelMessage('keys do not match', ru), 'Подтверждение не удалось: keys do not match');
  });

  test('chat list preview words and counts take the Russian plural', () {
    expect(ru.chatListTypingOne('anna'), 'anna печатает...');
    expect(ru.chatListTypingMany(2), 'печатают 2 человека');
    expect(ru.chatListTypingMany(5), 'печатают 5 человек');
    expect(ru.chatListTypingMany(21), 'печатает 21 человек');
    expect(en.chatListTypingMany(3), '3 people typing...');
    expect(en.chatListTypingOne('anna'), 'anna typing...');
    expect(ru.chatListMembersCount(1), '1 участник');
    expect(ru.chatListMembersCount(3), '3 участника');
    expect(ru.chatListMembersCount(11), '11 участников');
    expect(en.chatListMembersCount(1), '1 member');
    expect(en.chatListMembersCount(4), '4 members');
    expect(ru.chatListUnreadCount(1), '1 непрочитанное');
    expect(ru.chatListUnreadCount(7), '7 непрочитанных');
    expect(en.chatListUnreadCount(1), '1 unread');
    expect(en.chatListUnreadCount(9), '9 unread');
    expect(ru.messageExpandHiddenLinesTooltip(1), contains('скрыта ещё 1 строка'));
    expect(ru.messageExpandHiddenLinesTooltip(3), contains('скрыто ещё 3 строки'));
    expect(ru.messageExpandHiddenLinesTooltip(8), contains('скрыто ещё 8 строк'));
    expect(en.messageExpandHiddenLinesTooltip(1), 'Tap to expand full message — 1 more line hidden');
    expect(en.messageExpandHiddenLinesTooltip(8), 'Tap to expand full message — 8 more lines hidden');
    expect(ru.messageSearchMatches(2), '2 совпадения');
    expect(en.messageSearchMatches(2), '2 matches');
  });

  test('the English text of every key of this pass is the text the widget had', () {
    expect(en.chatListRoomMarkedUnread('R'), 'R marked as unread');
    expect(en.chatListFavouritesHeader(3), 'Favourites (3)');
    expect(en.chatListInviteTopic('t'), 'Topic: t');
    expect(en.chatListInviteMembers(4), 'Members: 4');
    expect(en.chatListStopNotificationsFor('R'), 'Stop notifications for R');
    expect(en.messageVoiceDurationTooltip(7), 'Voice message (7s)');
    expect(en.messageVoicePlayPauseDurationTooltip(7), 'Play/pause voice message (7 s)');
    expect(en.messageLiveLocationSharing('A', '12:30'), 'A is sharing their live location · until 12:30');
    expect(en.messageSearchMatchedWithCountTooltip('q', 3), 'Matched search: q (3 matches)');
    expect(en.messageImageTapToViewZoom, 'Tap to view full image\nDouble-tap to zoom in\nLong-press to save image');
    expect(en.messageQuoteMediaDuration('Voice', 12), 'Voice · 12s');
  });

  group('the reply bar knows it edits from a flag, not from the label text', () {
    BCEvent event() => BCEvent(
      'e1',
      senderId: '@a:x',
      body: 'hello',
      messageType: 'm.text',
      eventType: 'm.room.message',
      originServerTs: 1,
    );

    Widget host(Widget bar) => MaterialApp(
      locale: const Locale('ru'),
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      home: Scaffold(body: bar),
    );

    testWidgets('editing in Russian: the cancel tooltip is the editing one', (t) async {
      await t.pumpWidget(host(BCReplyBar(event: event(), onCancel: () {}, label: ru.chatViewEditingLabel, editing: true)));
      await t.pumpAndSettle();
      expect(find.byTooltip('Отменить редактирование'), findsOneWidget);
      expect(find.byTooltip('Отменить ответ'), findsNothing);
    });

    testWidgets('replying in Russian: the cancel tooltip is the reply one', (t) async {
      await t.pumpWidget(host(BCReplyBar(event: event(), onCancel: () {}, label: ru.chatViewReplyingToLabel)));
      await t.pumpAndSettle();
      expect(find.byTooltip('Отменить ответ'), findsOneWidget);
      expect(find.byTooltip('Replying to a message'), findsNothing);
      expect(find.byTooltip('Ответ на сообщение'), findsOneWidget);
    });

    testWidgets('no localisations: an English "Editing" label still means editing', (t) async {
      await t.pumpWidget(MaterialApp(home: Scaffold(body: BCReplyBar(event: event(), onCancel: () {}, label: 'Editing'))));
      await t.pump();
      expect(find.byTooltip('Cancel editing'), findsOneWidget);
    });
  });

  test('a refused location says why, so the UI can word it in its own language', () {
    const off = LocationPermissionDeniedException('Location services are turned off.', LocationDenial.servicesOff);
    expect(off.reason, LocationDenial.servicesOff);
    expect(off.toString(), 'Location services are turned off.');
    expect(ru.locationServicesOff, 'Службы геолокации выключены.');
    expect(ru.locationPermissionRequired, isNot(en.locationPermissionRequired));
    expect(ru.locationPermissionDeniedForever, isNot(en.locationPermissionDeniedForever));
  });
}
