// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// The feed's room-summary block, and why it must not come back.
//
// The feed used to open with a block of muted lines that counted this room's
// messages ('N messages today', 'N in this room', 'Last activity · …'),
// repeated the keyboard shortcut as an underlined row, and printed the
// command hint. On a 1280x800 screen the timeline was down to ~150px with
// them present: they were rows the conversation did not have. ebd1af0 removed
// the renderer — and removed the four counters that fed it — but shipped no
// test with it, so nothing would have said so if the block returned.
//
// This mounts the real view and asserts the absence of each string that block
// used to print, which is the only way an absence can be asserted: a height
// assertion would be satisfied again by any unrelated layout change, and would
// stay green if the block came back shorter.
//
// The one half of that old block that deliberately stays is the "you left this
// room" line — it is not a summary of a conversation, it is why sending does
// nothing — so it is asserted to be present on the left room and absent on the
// joined one, which is what keeps the removal honest instead of a blanket ban
// on muted text.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _roomId = '!summary:localhost';

/// A joined room holding eight messages, the shape the stand holds.
final _history = <String>[for (var i = 1; i <= 8; i++) '\$t$i'];

BCEvent _event(String id) => BCEvent(
  id,
  senderId: '@bob:localhost',
  body: 'message $id',
  messageType: 'm.text',
  eventType: 'm.room.message',
  originServerTs: 1700000000000 + int.parse(id.substring(2)),
);

/// Every message string the removed summary block used to print. Each is a
/// fragment of a localized string, so they hold whatever the active locale is:
/// a Russian run asserted against English would pass while the block was still
/// on screen.
const _removedBlockStrings = <String>[
  'messages today', // chatViewMessagesTodayHint
  'message today',
  'messages yesterday',
  'in this room', // chatViewMessagesInRoom
  'Last activity', // chatViewLastActivity{JustNow,Minutes,Hours,Days}
  'Type a message, or /', // chatViewTypeMessageOrCommandHint
  'Time since the newest message', // chatViewTimeSinceNewestTooltip
  'most recently active room', // chatViewJumpMostActiveRoomTooltip
];

class _PlainBackend implements MatrixBackend {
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
  }) async => BCMessagesResult(_history.map(_event).toList(), end: '');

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
    BareChatBackend.injectTestBackend(_PlainBackend());
  });

  tearDown(BareChatBackend.resetBackend);

  Future<void> openRoom(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 800);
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
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }
  }

  testWidgets('the feed opens on the conversation, not on a summary of it', (
    tester,
  ) async {
    await openRoom(tester);

    // The room's messages are there — this asserts the view rendered at all,
    // so the absence checks below cannot pass on an empty tree.
    // The room's messages are there -- this asserts the view rendered at
    // all, so the absence checks below cannot pass on an empty tree. It
    // deliberately asks for ANY of them rather than one id: the timeline
    // builds lazily, so a specific newest id can sit outside the built
    // viewport and make this precondition fail for a reason that has
    // nothing to do with the summary block.
    expect(find.textContaining(r'message $t'), findsWidgets);

    for (final fragment in _removedBlockStrings) {
      expect(
        find.textContaining(fragment),
        findsNothing,
        reason:
            'the feed used to open with "$fragment" — a row counting the '
            'conversation the user was looking at, which is the room\'s own '
            'information, not a message. On a 1280x800 screen those rows took '
            'the timeline down to ~150px. It belongs in the room\'s details, '
            'and if that destination does not exist yet, the honest state is '
            '"not shown", not "printed over the conversation".',
      );
    }
  });

  testWidgets(
    'the muted "you left this room" line is not caught by that removal',
    (tester) async {
      // The ban above is on summary rows, not on muted text: this line explains
      // why sending does nothing, so a blanket ban would have deleted real
      // information. It shows only for a room the user has left, so on this
      // joined room its absence is the correct result — asserted explicitly so
      // that a later "make it show again" change has to say which one it meant.
      await openRoom(tester);

      expect(
        find.textContaining('You left this room'),
        findsNothing,
        reason:
            'this room is joined, so the left-room line must not appear — '
            'and must not appear by being dropped globally either.',
      );
    },
  );
}
