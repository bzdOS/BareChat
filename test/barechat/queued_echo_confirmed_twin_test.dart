// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// A queued send shows a local echo (`queued-<txn>`). When the confirmed event
// arrives through sync while the send queue still lists the request, echo and
// event are one message: one bubble, and deleting it leaves one removed stub
// and no bubble with the original text.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _id = '!twin:localhost';
const _me = '@me:localhost';
const _body = 'delete-me 1';

class _Backend implements MatrixBackend {
  List<BCSyncResult?> pollResults = const [];
  List<Map<String, dynamic>> pending = const [];
  final List<String> redacted = [];
  int polled = 0;

  @override
  String? get userId => _me;
  @override
  Future<void> syncStart({String? since}) async {}
  @override
  Future<void> markRead(String roomId, String eventId) async {}
  @override
  Future<String?> sendMessage(String roomId, String body, {String? sendToken}) async =>
      throw const MessageQueuedException('txn-twin');
  Future<String?> sendTextMessage(String roomId, String body) async =>
      throw const MessageQueuedException('txn-twin');
  @override
  Future<void> redact(String roomId, String eventId, {String? reason}) async {
    redacted.add(eventId);
  }

  @override
  Future<BCSyncResult?> syncPoll() async {
    if (polled >= pollResults.length) return null;
    return pollResults[polled++];
  }

  @override
  Future<BCMessagesResult> getMessages(String roomId,
          {String? from, int limit = 30}) async =>
      BCMessagesResult(<BCEvent>[], end: '');
  @override
  Future<BCRoom?> getRoom(String roomId) async => null;
  @override
  Future<List<BCRoom>> getRooms() async => [];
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
  Future<List<Map<String, dynamic>>> getPendingSends(String roomId) async =>
      pending;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

BCSyncResult _tick(List<BCEvent> newEvents) => BCSyncResult('b', rooms: [
      BCRoom(_id, name: 'R', newEvents: newEvents),
    ]);

BCEvent _confirmed({String? txn}) => BCEvent(
      '\$real:localhost',
      transactionId: txn,
      senderId: _me,
      body: _body,
      messageType: 'm.text',
      eventType: 'm.room.message',
      originServerTs: DateTime.now().millisecondsSinceEpoch,
    );

Map<String, dynamic> _queuedEntry([String txn = 'txn-twin']) => {
      'transaction_id': txn,
      'body': _body,
      'msgtype': 'm.text',
      'wedged': false,
      'created_at_ms': 1000,
    };

Iterable<BCEvent> _visible(ChatController c) =>
    c.events.where((e) => e.body == _body && !e.redacted);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Backend backend;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await initializeDateFormatting();
  });
  setUp(() {
    backend = _Backend();
    BareChatBackend.injectTestBackend(backend);
  });
  tearDown(() {
    BareChatBackend().stopSync();
    BareChatBackend.resetBackend();
  });

  Future<void> waitPolled(WidgetTester tester, int n) async {
    for (var i = 0; i < 50 && backend.polled < n; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(backend.polled, n);
    await tester.pump(const Duration(milliseconds: 200));
  }

  testWidgets('confirmed event arrives while the queue still lists it: one bubble',
      (tester) async {
    final ctrl = ChatController(_id, BareChatBackend());
    await ctrl.sendText(_body);
    backend.pending = [_queuedEntry()];
    // Tick 1 turns the optimistic bubble into the queue echo; tick 2 brings
    // the confirmed event while the queue entry has not been dropped yet.
    backend.pollResults = [_tick(const []), _tick([_confirmed()])];
    await BareChatBackend().startSync();
    await waitPolled(tester, 2);
    expect(_visible(ctrl), hasLength(1),
        reason: 'echo and confirmed event are one message');
    expect(ctrl.events.any((e) => e.id == '\$real:localhost'), isTrue);

    // Later ticks keep listing the stale queue entry: still one bubble.
    backend.pollResults = [..._seen(2), _tick(const []), _tick(const [])];
    await waitPolled(tester, 4);
    expect(_visible(ctrl), hasLength(1));
    BareChatBackend().stopSync();
    ctrl.dispose();
  });

  // Two identical texts queued back to back: the confirmed event names its
  // send by transaction id, so exactly that echo goes and the other stays.
  testWidgets('two identical bodies: the transaction id picks the right echo',
      (tester) async {
    final ctrl = ChatController(_id, BareChatBackend());
    await ctrl.sendText(_body);
    await ctrl.sendText(_body);
    backend.pending = [_queuedEntry('txn-1'), _queuedEntry('txn-2')];
    backend.pollResults = [_tick(const [])];
    await BareChatBackend().startSync();
    await waitPolled(tester, 1);
    expect(
      ctrl.events.where((e) => e.id.startsWith('queued-')).map((e) => e.id),
      unorderedEquals(['queued-txn-1', 'queued-txn-2']),
    );

    // The first send is confirmed first; the newest echo (txn-2) is the one a
    // body-only match would wrongly take.
    backend.pending = [_queuedEntry('txn-2')];
    backend.pollResults = [..._seen(1), _tick([_confirmed(txn: 'txn-1')])];
    await waitPolled(tester, 2);
    expect(
      ctrl.events.where((e) => e.id.startsWith('queued-')).map((e) => e.id),
      ['queued-txn-2'],
      reason: 'the echo of txn-1 is replaced, the echo of txn-2 stays',
    );
    expect(_visible(ctrl), hasLength(2));
    BareChatBackend().stopSync();
    ctrl.dispose();
  });

  for (final viaEcho in [false, true]) {
    testWidgets('delete on the ${viaEcho ? 'echo' : 'confirmed'} copy: one stub, '
        'no bubble with the original text', (tester) async {
      final ctrl = ChatController(_id, BareChatBackend());
      await ctrl.sendText(_body);
      backend.pending = [_queuedEntry()];
      backend.pollResults = [_tick(const [])];
      await BareChatBackend().startSync();
      await waitPolled(tester, 1);
      // Both copies present at once, as when the event beat the queue update.
      ctrl.events.insert(0, _confirmed());
      final echo = ctrl.events.firstWhere((e) => e.id == 'queued-txn-twin');
      final real = ctrl.events.firstWhere((e) => e.id == '\$real:localhost');
      expect(_visible(ctrl), hasLength(2));

      await ctrl.deleteMessage(viaEcho ? echo : real);

      expect(_visible(ctrl), isEmpty,
          reason: 'no bubble may keep the original text');
      expect(ctrl.events.where((e) => e.redacted), hasLength(1),
          reason: 'one removed stub, not two');
      expect(backend.redacted, ['\$real:localhost'],
          reason: 'the real event is the one redacted on the server');
      BareChatBackend().stopSync();
      ctrl.dispose();
    });
  }
}

List<BCSyncResult?> _seen(int n) =>
    List<BCSyncResult?>.filled(n, _tick(const []));
