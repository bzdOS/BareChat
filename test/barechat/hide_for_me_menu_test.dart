// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/hidden_messages.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Backend implements MatrixBackend {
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
  }) async => BCMessagesResult(
    List.generate(
      2,
      (i) => BCEvent(
        '\$m$i',
        senderId: '@bob:localhost',
        body: 'msg $i',
        messageType: 'm.text',
        eventType: 'm.room.message',
        originServerTs: DateTime.now().millisecondsSinceEpoch - i * 1000,
      ),
    ),
    end: '',
  );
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

// covers: REQ-CHAT-071
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await initializeDateFormatting();
  });
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    HiddenMessages.resetMemory();
    BareChatBackend.injectTestBackend(_Backend());
  });
  tearDown(BareChatBackend.resetBackend);

  Future<void> openMenuAndTapDelete(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 4000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: const BCChatView(roomId: '!r:localhost'),
      ),
    );
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }
    expect(find.text('msg 0'), findsOneWidget);
    // Same route as message_bubble_test: pointer long-presses lose the
    // gesture arena under flutter_test, so fire the bubble's own long-press
    // callback through its semantics action. The sheet overflows its default
    // height (known, unrelated), hence takeException.
    final semantics = tester.ensureSemantics();
    final node = tester.getSemantics(find.text('msg 0'));
    tester.binding.pipelineOwner.semanticsOwner!.performAction(
      node.id,
      SemanticsAction.longPress,
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    tester.takeException();
    semantics.dispose();
    await tester.tap(find.text('Delete for me'));
    await tester.pump(const Duration(milliseconds: 400));
  }

  testWidgets('Delete for me: dialog explains, Cancel keeps the message', (
    tester,
  ) async {
    await openMenuAndTapDelete(tester);
    expect(find.text('Delete for me?'), findsOneWidget);
    expect(
      find.textContaining('It stays visible to the other participants'),
      findsOneWidget,
    );
    await tester.tap(find.text('Cancel'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('msg 0'), findsOneWidget);
    expect(find.text('msg 1'), findsOneWidget);
    expect(HiddenMessages.isHidden('!r:localhost', '\$m0'), isFalse);
  });

  testWidgets('Delete for me: Confirm removes only that message', (
    tester,
  ) async {
    await openMenuAndTapDelete(tester);
    await tester.tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text('Delete for me'),
      ),
    );
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('msg 0'), findsNothing);
    expect(find.text('msg 1'), findsOneWidget);
    expect(HiddenMessages.isHidden('!r:localhost', '\$m0'), isTrue);
  });
}
