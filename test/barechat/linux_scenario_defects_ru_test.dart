// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Five non-blocking defects from the Linux end-to-end scenario.

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/barechat/ui/media_settings.dart';
import 'package:barechat/barechat/ui/widgets/dialogs.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/l10n/l10n_ru.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../mocks/mock_matrix_backend.dart';

class _HeaderBackend implements MatrixBackend {
  @override
  String? get userId => '@me:localhost';
  @override
  Future<void> syncStart({String? since}) async {}
  @override
  Future<void> markRead(String roomId, String eventId) async {}
  @override
  Future<BCSyncResult?> syncPoll() async => BCSyncResult('b1', rooms: [
        BCRoom('!r:localhost',
            name: 'Room',
            membership: BCMembership.join,
            memberCount: 2,
            latestEventTime: 1700000000000)
      ]);
  @override
  Future<BCMessagesResult> getMessages(String roomId,
          {String? from, int limit = 30}) async =>
      BCMessagesResult([
        BCEvent(r'$a',
            senderId: '@bob:localhost',
            body: 'one',
            messageType: 'm.text',
            eventType: 'm.room.message',
            originServerTs: 1700000000003),
        BCEvent(r'$b',
            senderId: '@bob:localhost',
            body: 'two',
            messageType: 'm.text',
            eventType: 'm.room.message',
            originServerTs: 1700000000002),
        // State rows: a join and a topic change are not messages.
        BCEvent(r'$c',
            senderId: '@me:localhost',
            body: 'joined',
            eventType: 'm.room.member',
            originServerTs: 1700000000001),
        BCEvent(r'$d',
            senderId: '@me:localhost',
            body: 'topic changed',
            eventType: 'm.room.topic',
            originServerTs: 1700000000000),
      ], end: '');
  @override
  Future<BCRoom?> getRoom(String roomId) async =>
      BCRoom(roomId, name: 'Room', memberCount: 2, isEncrypted: false);
  @override
  Future<List<BCRoom>> getRooms() async =>
      [BCRoom('!r:localhost', name: 'Room', memberCount: 2, isEncrypted: false)];
  @override
  Future<String?> getStateEvent(String roomId, String eventType) async => null;
  @override
  Future<List<String>> getIgnoredUsers() async => const [];
  @override
  Future<String?> getRoomImagePack(String roomId) async => null;
  @override
  Future<String?> getUserImagePack() async => null;
  @override
  Future<List<BCUser>> getMembers(String roomId) async => const [];
  @override
  String? getAccessTokenSync() => null;
  @override
  Future<String?> decryptMedia(String jobId, String fileJson) async => null;
  @override
  Future<void> setTyping(String roomId, bool typing) async {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Widget _app(Widget home, {String locale = 'en'}) => MaterialApp(
      locale: locale == 'en' ? null : Locale(locale),
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      home: home,
    );

/// Locale loading is deferred and does not finish under fake async by itself:
/// give it real time until [f] shows up, so no assertion passes on a blank
/// first frame.
Future<void> _until(WidgetTester tester, Finder f) async {
  for (var i = 0; i < 60 && f.evaluate().isEmpty; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  expect(f, findsWidgets, reason: 'screen never rendered');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await initializeDateFormatting();
    BareChatBackend.enableTestMode();
  });

  Future<void> openDialog(WidgetTester tester, String locale) async {
    await tester.pumpWidget(_app(
        Scaffold(
            body: Builder(
                builder: (c) => TextButton(
                    onPressed: () => showDialog(
                        context: c,
                        builder: (_) =>
                            const BCInputDialog(title: 't', label: 'l')),
                    child: const Text('open')))),
        locale: locale));
    await _until(tester, find.text('open'));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  testWidgets('3a. Cancel in the shared dialog is Russian in a Russian UI',
      (tester) async {
    await openDialog(tester, 'ru');
    expect(find.text('Cancel'), findsNothing);
    expect(find.text(L10nRu().cancel), findsOneWidget);
  });

  testWidgets('4. media settings do not show the internal tracker id', (tester) async {
    final mock = MockMatrixBackend();
    when(() => mock.mediaCacheSize()).thenAnswer((_) async => 0);
    when(() => mock.mediaArchiveSize()).thenAnswer((_) async => 0);
    BareChatBackend.injectTestBackend(mock);
    addTearDown(BareChatBackend.resetBackend);
    await tester.pumpWidget(_app(const BCMediaSettings(), locale: 'ru'));
    await _until(tester, find.text(L10nRu().autoLoadImages));
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.textContaining('FC #'), findsNothing);
  });

  testWidgets('5. header message counter does not count room-state rows', (tester) async {
    BareChatBackend.injectTestBackend(_HeaderBackend());
    addTearDown(BareChatBackend.resetBackend);
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(_app(const BCChatView(roomId: '!r:localhost'), locale: 'ru'));
    await BareChatBackend().startSync();
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    BareChatBackend().stopSync();
    await tester.pump(const Duration(seconds: 2));
    await _until(tester, find.textContaining('сообщ'));
    final counts = tester
        .widgetList<Text>(find.byType(Text))
        .map((t) => t.data ?? t.textSpan?.toPlainText() ?? '')
        .where((s) => s.contains('сообщ') && RegExp(r'\d').hasMatch(s))
        .toList();
    expect(counts.any((s) => s.contains('2 сообщ')), isTrue,
        reason: 'header texts: $counts');
  });
}
