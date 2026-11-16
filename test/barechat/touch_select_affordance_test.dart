// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-PLAT: chat view exposes a touch affordance to enter message selection
// mode (not only via the overflow menu).
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _ThinBackend implements MatrixBackend {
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
        BCEvent(r'$a', senderId: '@bob:localhost', body: 'm1', messageType: 'm.text', eventType: 'm.room.message', originServerTs: DateTime.now().millisecondsSinceEpoch),
      ], end: '');
  @override
  Future<BCRoom?> getRoom(String roomId) async => BCRoom(roomId, name: 'Room', memberCount: 2, isEncrypted: false);
  @override
  Future<List<BCRoom>> getRooms() async => [BCRoom('!r:localhost', name: 'Room', memberCount: 2, isEncrypted: false)];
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
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await initializeDateFormatting();
  });
  setUp(() => BareChatBackend.injectTestBackend(_ThinBackend()));
  tearDown(BareChatBackend.resetBackend);

  testWidgets('chat view exposes a touch affordance to enter selection mode', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      home: const BCChatView(roomId: '!r:localhost'),
    ));
    for (var i = 0; i < 10; i++) await tester.pump(const Duration(milliseconds: 120));

    // The touch affordance must be present as an IconButton with the
    // select-messages tooltip, not only buried in the overflow menu.
    expect(
      find.byTooltip('Select messages'),
      findsWidgets,
      reason: 'no touch affordance to enter message selection mode',
    );
  });
}
