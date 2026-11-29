// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:barechat/barechat/barechat_backend.dart';
import 'dart:async';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

Completer<void>? gate;

class _B implements MatrixBackend {
  @override
  String? get userId => '@me:localhost';
  @override
  Future<void> syncStart({String? since}) async {}
  @override
  Future<void> markRead(String roomId, String eventId) async {}
  @override
  Future<BCSyncResult?> syncPoll() async => null;
  @override
  Future<BCMessagesResult> getMessages(
    String roomId, {
    String? from,
    int limit = 30,
  }) async {
    if (gate != null) await gate!.future;
    return BCMessagesResult([
      for (var i = 0; i < 3; i++)
        BCEvent(
          '\$m$i',
          senderId: i == 0 ? '@carol:localhost' : '@bob:localhost',
          senderName: 'Bob',
          body: 'msg $i',
          messageType: 'm.text',
          eventType: 'm.room.message',
          redacted: false,
          originServerTs: DateTime.now().millisecondsSinceEpoch - i * 1000,
        ),
    ], end: '');
  }

  @override
  Future<BCRoom?> getRoom(String roomId) async =>
      BCRoom(roomId, name: 'Room', memberCount: 2, isEncrypted: false);
  @override
  Future<List<BCRoom>> getRooms() async => [
    BCRoom('!r:localhost', name: 'Room', memberCount: 2, isEncrypted: false),
  ];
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await initializeDateFormatting();
    await BareChatBackend().init();
  });
  setUp(() {
    gate = null;
    BareChatBackend.injectTestBackend(_B());
    BareChatBackend().syncStoreForTest.merge([
      BCRoom.fromJson({
        'id': '!r:localhost',
        'name': 'Room',
        'membership': 'join',
        'member_count': 2,
      }),
    ]);
  });
  tearDown(BareChatBackend.resetBackend);

  Future<void> open(WidgetTester tester, String loc) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        locale: Locale(loc),
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: const BCChatView(roomId: '!r:localhost'),
      ),
    );
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }
  }

  testWidgets('syncing prefix is localized', (tester) async {
    gate = Completer<void>();
    await open(tester, 'ru');
    expect(
      find.byWidgetPredicate(
        (w) =>
            w is Text &&
            (w.data ?? w.textSpan?.toPlainText() ?? '').startsWith(
              'Синхронизация',
            ),
        skipOffstage: false,
      ),
      findsWidgets,
    );
    expect(find.textContaining('Syncing', skipOffstage: false), findsNothing);
    gate!.complete();
    await tester.pump(const Duration(milliseconds: 200));
  });
}
