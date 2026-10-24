// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Repro probe: an m.file message rendered in the timeline.
// Pumps a BCChatView whose backend returns one m.file event and checks
// whether the unsupported-message placeholder shows up.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FileBackend implements MatrixBackend {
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
          r'$f1',
          senderId: '@bob:localhost',
          body: 'report.pdf',
          messageType: 'm.file',
          eventType: 'm.room.message',
          originServerTs: 1700000000000,
          content: const {
            'body': 'report.pdf',
            'msgtype': 'm.file',
            'file': {'url': 'mxc://localhost/file', 'mimetype': 'application/pdf'},
            'info': {'size': 12345, 'mimetype': 'application/pdf'},
          },
        ),
      ], end: '');
  @override
  Future<BCRoom?> getRoom(String roomId) async =>
      BCRoom(roomId, name: 'Files', memberCount: 2);
  @override
  Future<List<BCRoom>> getRooms() async => [BCRoom('!f:localhost', name: 'Files', memberCount: 2)];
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
  setUp(() => BareChatBackend.injectTestBackend(_FileBackend()));
  tearDown(BareChatBackend.resetBackend);

  testWidgets('m.file message renders without unsupported placeholder', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(const MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      home: BCChatView(roomId: '!f:localhost'),
    ));
    for (var i = 0; i < 8; i++) await tester.pump(const Duration(milliseconds: 120));
    // ignore: avoid_print
    print('UNSUPPORTED_COUNT: ${find.text('Unsupported message type').evaluate().length}');
    expect(find.text('Unsupported message type'), findsNothing);
  });
}