// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// START_CHAT_RETRY_PENDING_TEST
// purpose: A wedged own send the core still holds offers Retry exactly when
//   the core's pending entry says can_retry, and Retry asks the core to send
//   the same queue request again.
// intent: Before, a wedged `queued-<txn>` bubble was retried through
//   retrySend, a brand new send next to the stuck request. The pending entry
//   now carries can_retry (the core decides, Dart never derives it), the bubble
//   shows Retry only for true, and a tap calls retryPendingSend with the txn;
//   on `retried` the bubble goes back to queued.
// END_CHAT_RETRY_PENDING_TEST
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart' show ChatIds;
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _roomId = '!r:localhost';

class _Backend implements MatrixBackend {
  _Backend({required this.canRetry});
  final bool canRetry;
  String answer = 'retried';
  bool wedged = true;
  final retries = <List<String>>[];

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
    <BCEvent>[
      BCEvent(
        r'$m0',
        senderId: '@bob:localhost',
        body: 'older message',
        messageType: 'm.text',
        eventType: 'm.room.message',
        originServerTs: DateTime.now().millisecondsSinceEpoch - 5000,
      ),
    ],
    end: '',
  );
  @override
  Future<BCRoom?> getRoom(String roomId) async =>
      BCRoom(roomId, name: 'Room', memberCount: 2, isEncrypted: false);
  @override
  Future<List<BCRoom>> getRooms() async => [
    BCRoom(_roomId, name: 'Room', memberCount: 2, isEncrypted: false),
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
  Future<void> setTyping(String roomId, bool typing) async {}

  @override
  Future<List<Map<String, dynamic>>> getPendingSends(String roomId) async {
    return [
    {
      'transaction_id': 'txn9',
      'body': 'stuck text',
      'msgtype': 'm.text',
      'wedged': wedged,
      'created_at_ms': DateTime.now().millisecondsSinceEpoch,
      'kind': 'text',
      'wedge_reason': wedged ? 'M_FORBIDDEN' : null,
      'can_retry': wedged && canRetry,
    },
  ]; }

  @override
  Future<String> retryPendingSend(String roomId, String txnId) async {
    retries.add([roomId, txnId]);
    if (answer == 'retried') wedged = false;
    return answer;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

// covers: REQ-CHAT-092
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await initializeDateFormatting();
  });
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    FlutterSecureStorage.setMockInitialValues(<String, String>{});
  });
  tearDown(BareChatBackend.resetBackend);

  const retryText = 'Not sent — tap to retry';

  // The failed-send store reads real files; fake async never finishes that,
  // so each pump is followed by a slice of real time.
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 60)),
      );
      await tester.pump(const Duration(milliseconds: 120));
    }
  }

  Future<void> openRoom(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 4000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: const BCChatView(roomId: _roomId),
      ),
    );
    await settle(tester);
    expect(find.text('stuck text'), findsOneWidget);
  }

  testWidgets('can_retry true: Retry shows, tap retries the same txn, bubble queued', (
    tester,
  ) async {
    final b = _Backend(canRetry: true);
    BareChatBackend.injectTestBackend(b);
    await openRoom(tester);
    expect(find.text(retryText), findsOneWidget);
    final retryAction = find.byWidgetPredicate(
      (w) => w is Semantics && w.properties.identifier == ChatIds.messageRetry,
    );
    expect(retryAction, findsOneWidget);
    await tester.tap(retryAction);
    await settle(tester);
    expect(b.retries, [
      [_roomId, 'txn9'],
    ]);
    expect(find.text(retryText), findsNothing);
    expect(find.text('stuck text'), findsOneWidget);
  });

  testWidgets('can_retry false: no Retry action, a tap on the bubble retries nothing', (
    tester,
  ) async {
    final b = _Backend(canRetry: false);
    BareChatBackend.injectTestBackend(b);
    await openRoom(tester);
    expect(find.text(retryText), findsNothing);
    final handle = tester.ensureSemantics();
    expect(
      find.byWidgetPredicate(
        (w) => w is Semantics && w.properties.identifier == ChatIds.messageRetry,
      ),
      findsNothing,
    );
    handle.dispose();
    await tester.tap(find.text('stuck text'));
    await tester.pump(const Duration(milliseconds: 300));
    tester.takeException();
    expect(b.retries, isEmpty);
  });

  test('controller: canRetry comes from the core; retried -> queued, other answers keep error', () async {
    final b = _Backend(canRetry: true);
    BareChatBackend.injectTestBackend(b);
    final c = ChatController(_roomId, BareChatBackend());
    addTearDown(c.dispose);
    c.events = [];
    await c.loadMessages();
    await Future<void>.delayed(const Duration(milliseconds: 100));
    final e = c.events.singleWhere((e) => e.id == 'queued-txn9');
    expect(e.status, BCEventStatus.error);
    expect(e.canRetry, isTrue);

    b.answer = 'bytes_gone';
    expect(await c.retryPending('txn9'), isFalse);
    expect(c.events.singleWhere((e) => e.id == 'queued-txn9').status, BCEventStatus.error);

    b.answer = 'retried';
    expect(await c.retryPending('txn9'), isTrue);
    expect(c.events.singleWhere((e) => e.id == 'queued-txn9').status, BCEventStatus.queued);
    expect(b.retries.map((r) => r[1]), ['txn9', 'txn9']);
  });
}
