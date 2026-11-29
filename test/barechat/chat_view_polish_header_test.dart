// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _PolishBackend implements MatrixBackend {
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
  }) async => BCMessagesResult([
    for (var i = 0; i < 3; i++)
      BCEvent(
        '\$m$i',
        senderId: '@bob:localhost',
        senderName: 'Bob',
        body: i == 2 ? '' : 'msg $i',
        messageType: 'm.text',
        eventType: 'm.room.message',
        redacted: i == 2,
        originServerTs: DateTime.now().millisecondsSinceEpoch - i * 1000,
      ),
  ], end: '');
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
  setUp(() => BareChatBackend.injectTestBackend(_PolishBackend()));
  tearDown(BareChatBackend.resetBackend);

  Future<void> open(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('ru'),
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: const BCChatView(roomId: '!r:localhost'),
      ),
    );
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }
  }

  testWidgets('header counts only live messages, deleted stays a placeholder', (
    tester,
  ) async {
    await open(tester);
    // The deleted message is still drawn as a placeholder in the timeline.
    expect(find.text('Сообщение удалено'), findsWidgets);
    final counts = tester
        .widgetList<Text>(find.byType(Text))
        .where((t) => t.data != null && t.data!.contains('сообщ'))
        .map((t) => t.data!)
        .toList();
    expect(counts, isNotEmpty);
    expect(
      counts.any((d) => RegExp(r'(^|\D)2 сообщ').hasMatch(d)),
      isTrue,
      reason: 'header: $counts',
    );
    expect(
      counts.any((d) => RegExp(r'(^|\D)3 сообщ').hasMatch(d)),
      isFalse,
      reason: 'header: $counts',
    );
  });
}
