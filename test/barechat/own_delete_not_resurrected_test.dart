// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-CHAT-088: a message the user deleted stays deleted on screen. A copy of
// it that was fetched or cached before the server applied the redaction must
// not put the text back; a failed redact still does.
import 'dart:async';

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _roomId = '!r:localhost';
const _me = '@me:localhost';

class _Backend implements MatrixBackend, CachedMessagesSource {
  bool fail = false;
  Completer<void>? hang;
  final redacted = <String>[];
  final _ticks = <BCSyncResult>[];
  Completer<void>? _waiter;
  Completer<BCMessagesResult>? network;
  Completer<BCMessagesResult?>? cache;

  void tick(List<BCEvent> events) {
    _ticks.add(
      BCSyncResult(
        'b',
        rooms: [
          BCRoom(
            _roomId,
            name: 'Room',
            membership: BCMembership.join,
            memberCount: 2,
            latestEventTime: 1700000000000,
            newEvents: events,
          ),
        ],
      ),
    );
    final waiter = _waiter;
    if (waiter != null && !waiter.isCompleted) {
      waiter.complete();
    }
  }

  @override
  String? get userId => _me;

  @override
  Future<void> syncStart({String? since}) async {}

  @override
  Future<BCSyncResult?> syncPoll() async {
    while (_ticks.isEmpty) {
      _waiter = Completer<void>();
      await _waiter!.future;
    }
    return _ticks.removeAt(0);
  }

  @override
  Future<void> redact(String roomId, String eventId, {String? reason}) async {
    if (hang != null) await hang!.future;
    if (fail) throw Exception('rejected');
    redacted.add(eventId);
  }

  @override
  Future<BCMessagesResult> getMessages(
    String roomId, {
    String? from,
    int limit = 30,
  }) => network!.future;

  @override
  Future<BCMessagesResult?> getCachedMessages(
    String roomId, {
    int limit = 30,
  }) => cache?.future ?? Future<BCMessagesResult?>.value(null);

  @override
  Future<List<Map<String, dynamic>>> getPendingSends(String roomId) async =>
      const [];

  @override
  Future<void> markRead(String roomId, String eventId) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

BCEvent _msg(String id, String body) => BCEvent(
  id,
  senderId: _me,
  body: body,
  messageType: 'm.text',
  eventType: 'm.room.message',
  originServerTs: 1700000000000,
  content: <String, dynamic>{'body': body, 'msgtype': 'm.text'},
);

Future<void> _settle() =>
    Future<void>.delayed(const Duration(milliseconds: 50));

/// Waits (real time: the sync loop runs on a 1 s timer) until the tick pushed
/// to the backend was consumed and the controller had time to merge it.
Future<void> _delivered(_Backend b) async {
  for (var i = 0; i < 80 && b._ticks.isNotEmpty; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
  expect(b._ticks, isEmpty, reason: 'sync tick was never polled');
  await _settle();
}

BCEvent _at(ChatController c, String id) =>
    c.events.firstWhere((e) => e.id == id);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Backend b;
  late ChatController c;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    ChatController.prefsProvider = SharedPreferences.getInstance;
    b = _Backend();
    BareChatBackend.enableTestMode();
    BareChatBackend.injectTestBackend(b);
    c = ChatController(_roomId, BareChatBackend());
    c.events = [_msg(r'$a', 'secret')];
  });
  tearDown(() {
    BareChatBackend().stopSync();
    c.dispose();
    BareChatBackend.resetBackend();
  });

  // covers: REQ-CHAT-088
  test('a sync tick with the old copy after a successful delete keeps it redacted',
      () async {
    await BareChatBackend().startSync();
    expect(await c.deleteMessage(_at(c, r'$a')), isTrue);
    // The tick carries a second, new event too: seeing it proves the tick
    // was really delivered to the controller.
    b.tick([_msg(r'$a', 'secret'), _msg(r'$b', 'other')]);
    await _delivered(b);
    expect(c.events.any((e) => e.id == r'$b'), isTrue);
    expect(_at(c, r'$a').redacted, isTrue);
    expect(_at(c, r'$a').body ?? '', isEmpty);
  });

  // covers: REQ-CHAT-088
  test('a sync tick with the old copy while redact is pending, then after it',
      () async {
    await BareChatBackend().startSync();
    b.hang = Completer<void>();
    final del = c.deleteMessage(_at(c, r'$a'));
    await _settle();
    b.tick([_msg(r'$a', 'secret'), _msg(r'$c', 'x')]);
    await _delivered(b);
    expect(c.events.any((e) => e.id == r'$c'), isTrue);
    expect(_at(c, r'$a').redacted, isTrue);
    b.hang!.complete();
    expect(await del, isTrue);
    expect(_at(c, r'$a').redacted, isTrue);
    b.tick([_msg(r'$a', 'secret'), _msg(r'$d', 'y')]);
    await _delivered(b);
    expect(c.events.any((e) => e.id == r'$d'), isTrue);
    expect(_at(c, r'$a').redacted, isTrue);
  });

  // covers: REQ-CHAT-088
  test('a failed redact puts the original text back', () async {
    b.fail = true;
    expect(await c.deleteMessage(_at(c, r'$a')), isFalse);
    expect(_at(c, r'$a').redacted, isFalse);
    expect(_at(c, r'$a').body, 'secret');
  });

  // covers: REQ-CHAT-088
  test('a first page requested before the delete and landing after it keeps '
      'the message redacted', () async {
    b.network = Completer<BCMessagesResult>();
    final load = c.loadMessages();
    await _settle();
    expect(await c.deleteMessage(_at(c, r'$a')), isTrue);
    b.network!.complete(BCMessagesResult([_msg(r'$a', 'secret')]));
    await load;
    expect(_at(c, r'$a').redacted, isTrue);
  });

  // covers: REQ-CHAT-088
  test('a cached page landing after the delete keeps it redacted', () async {
    b.network = Completer<BCMessagesResult>();
    b.cache = Completer<BCMessagesResult?>();
    final load = c.loadMessages();
    await _settle();
    expect(await c.deleteMessage(_at(c, r'$a')), isTrue);
    b.cache!.complete(
      BCMessagesResult([_msg(r'$a', 'secret')], fromCache: true),
    );
    await _settle();
    expect(_at(c, r'$a').redacted, isTrue);
    b.network!.complete(BCMessagesResult([_msg(r'$a', 'secret')]));
    await load;
    expect(_at(c, r'$a').redacted, isTrue);
  });

  // covers: REQ-CHAT-088
  test('a failed redact is forgotten: a later page shows the text again',
      () async {
    b.fail = true;
    expect(await c.deleteMessage(_at(c, r'$a')), isFalse);
    b.network = Completer<BCMessagesResult>()
      ..complete(BCMessagesResult([_msg(r'$a', 'secret')]));
    await c.loadMessages();
    expect(_at(c, r'$a').redacted, isFalse);
  });
}
