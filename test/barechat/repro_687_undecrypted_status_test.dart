// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Repro probe: an undecrypted event (m.room.encrypted, empty body) in the
// timeline must not show the "Delivered" status.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _UndecBackend implements MatrixBackend {
  @override
  String? get userId => '@me:localhost';
  @override
  Future<void> syncStart({String? since}) async {}
  @override
  Future<void> markRead(String roomId, String eventId) async {}
  @override
  Future<BCSyncResult?> syncPoll() async => null;
  @override
  Future<BCMessagesResult> getMessages(String roomId, {String? from, int limit = 30}) async =>
      BCMessagesResult([
        BCEvent(
          r'$u1',
          senderId: '@me:localhost',
          body: '',
          messageType: '',
          eventType: 'm.room.encrypted',
          originServerTs: 1700000000000,
        ),
      ], end: '');
  @override
  Future<BCRoom?> getRoom(String roomId) async =>
      BCRoom(roomId, name: 'Enc', memberCount: 2);
  @override
  Future<List<BCRoom>> getRooms() async => [BCRoom('!u:localhost', name: 'Enc', memberCount: 2)];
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
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await initializeDateFormatting();
  });
  setUp(() => BareChatBackend.injectTestBackend(_UndecBackend()));
  tearDown(BareChatBackend.resetBackend);

  testWidgets('undecrypted event does not show delivered status', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(const MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      home: BCChatView(roomId: '!u:localhost'),
    ));
    for (var i = 0; i < 8; i++) await tester.pump(const Duration(milliseconds: 120));
    // ignore: avoid_print
    print('DELIVERED_COUNT: ${find.text('Доставлено').evaluate().length}');
    expect(find.text('Доставлено'), findsNothing);
  });
}