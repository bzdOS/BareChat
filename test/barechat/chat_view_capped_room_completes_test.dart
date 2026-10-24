// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// The device shape of a capped room, with the view in the loop.
//
// The rooms on the test homeserver hold eight messages. A capped sync hands
// over the newest four and a `prev_batch`; the room is opened AFTER that tick
// (the tick belonged to the chat list), so the room's controller never sees
// the truncation signal — and its own `/messages` answer repeats no such flag,
// so the only pointer to the four withheld messages is the token on the page.
//
// Four messages are shorter than the window, so the timeline cannot scroll:
// `_onScroll`'s "near the far end, call loadMore()" never fires. Before the
// fix that left the room showing four of eight forever, with three swipes up
// changing nothing — measured on the device, no error anywhere.
//
// This mounts the real view (the controller-level twin of the same shape lives
// in chat_capped_open_after_sync_test.dart) so the assertion is about what a
// user sees after opening a room, not about a method being called.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _roomId = '!capped:localhost';

/// Eight messages, `$t1` oldest — the room the stand holds.
final _wholeHistory = <String>[for (var i = 1; i <= 8; i++) '\$t$i'];

BCEvent _event(String id) => BCEvent(
  id,
  senderId: '@bob:localhost',
  body: 'message $id',
  messageType: 'm.text',
  eventType: 'm.room.message',
  originServerTs: 1700000000000 + int.parse(id.substring(2)),
);

/// A homeserver that caps: the first page is the newest [tailSize] messages
/// and hands back the token that points at the rest.
class _CappingBackend implements MatrixBackend {
  final List<String?> getMessagesFrom = [];
  int tailSize = 4;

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
    getMessagesFrom.add(from);
    if (from == null) {
      final tail = _wholeHistory.sublist(_wholeHistory.length - tailSize);
      return BCMessagesResult(tail.map(_event).toList(), end: r'$t4');
    }
    final older = _wholeHistory
        .where(
          (id) => int.parse(id.substring(2)) <= int.parse(from.substring(2)),
        )
        .toList();
    return BCMessagesResult(older.reversed.map(_event).toList(), end: '');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await initializeDateFormatting();
  });

  setUp(() {
    BareChatBackend.injectTestBackend(_CappingBackend());
  });

  tearDown(BareChatBackend.resetBackend);

  testWidgets('a capped room completes itself, with no scroll from the user', (
    tester,
  ) async {
    // A tall window on purpose: four messages must NOT fill it, which is what
    // makes the timeline unscrollable and the scroll listener silent.
    tester.view.physicalSize = const Size(1000, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      const MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: BCChatView(roomId: _roomId),
      ),
    );
    // No drag, no fling, no wheel: the user only opened the room.
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }

    for (final id in _wholeHistory) {
      expect(
        find.text('message $id'),
        findsOneWidget,
        reason:
            '$id is in this room\'s history on the server. A room the '
            'server capped shows the tail it was given and pages the rest '
            'in on its own — waiting for a scroll that cannot happen is what '
            'left four of eight messages on the device.',
      );
    }
  });
}
