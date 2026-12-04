// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// The room avatar in the chat header must be tappable at >=48x48.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'support/semantics.dart';

class _AvatarBackend implements MatrixBackend {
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
  }) async => BCMessagesResult(const [], end: '');
  @override
  Future<BCRoom?> getRoom(String roomId) async =>
      BCRoom(roomId, name: 'Room', memberCount: 2);
  @override
  Future<List<BCRoom>> getRooms() async => [
    BCRoom('!r:localhost', name: 'Room', memberCount: 2),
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
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await initializeDateFormatting();
  });
  setUp(() => BareChatBackend.injectTestBackend(_AvatarBackend()));
  tearDown(BareChatBackend.resetBackend);

  testWidgets('room avatar semantics node is tappable at >=48x48', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: const BCChatView(roomId: '!r:localhost'),
      ),
    );
    for (var i = 0; i < 10; i++)
      await tester.pump(const Duration(milliseconds: 120));

    final l10n = L10n.of(tester.element(find.byType(BCChatView)));
    final label = l10n.chatViewRoomAvatarSettingsLabel;
    final root = rootSemanticsNodeOf(tester);
    SemanticsNode? node;
    void walk(SemanticsNode n) {
      if (node != null) return;
      final data = n.getSemanticsData();
      if (data.label == label && data.hasAction(SemanticsAction.tap)) {
        node = n;
        return;
      }
      n.visitChildren((c) {
        if (node == null) walk(c);
        return node == null;
      });
    }

    walk(root);

    expect(node, isNotNull, reason: 'avatar semantics node not found');
    final rect = node!.rect;
    final dpr = tester.view.devicePixelRatio;
    final wDp = rect.width / dpr;
    final hDp = rect.height / dpr;
    expect(wDp, greaterThanOrEqualTo(48.0));
    expect(hDp, greaterThanOrEqualTo(48.0));
  });
}
