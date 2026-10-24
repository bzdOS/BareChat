// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// One unread counter, and no room statistics on the conversation surface.
//
// A room with unread messages used to print the same number three times at
// once: the app-bar subtitle's '· N unread', the read-boundary pill's
// '-- N unread messages --', and the 'jump to newest' pill's '● N new'. The
// UX audit of 02.10 named the pattern on one frame — a number the user was
// reading repeated in three places — and the same frame's summary strip (rows
// counting the room itself) came off in ebd1af0. These two remained.
//
// The rule this pins: the app-bar subtitle is the ONLY place the unread count
// is printed. The boundary pill and the scroll pill answer "where am I", not
// "how many", and the room's 'Most active' sender line is the room's own
// statistic — it lives in the room-options menu now, where it is asked for,
// instead of sitting permanently above the conversation it describes.
//
// Counting assertions are deliberately on the whole screen rather than on one
// widget: the defect was a count appearing in several places, so a test that
// only checked the intended line would stay green with the duplicates back.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _roomId = '!counter:localhost';

/// Eight messages, newest first (the timeline's own order), of which the four
/// newest sit above the read marker — the state the audit frame showed.
final _history = <String>[for (var i = 8; i >= 1; i--) '\$t$i'];

/// [ChatViewController._newCount] is the INDEX of the read marker in that
/// newest-first list, so the marker on '$t4' (index 4) leaves the four
/// messages '$t8'…'$t5' above it — the ones the boundary pill divides off.
const _unread = 4;
const _readMarker = '\$t4';

BCEvent _event(String id) => BCEvent(
  id,
  senderId: '@bob:localhost',
  body: 'message $id',
  messageType: 'm.text',
  eventType: 'm.room.message',
  originServerTs: 1700000000000 + int.parse(id.substring(2)),
);

class _ReadMarkerBackend implements MatrixBackend {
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
  Future<BCRoom?> getRoom(String roomId) async =>
      BCRoom(roomId, name: 'Design', fullyRead: _readMarker, memberCount: 2);

  @override
  Future<List<BCRoom>> getRooms() async => [
    BCRoom(_roomId, name: 'Design', fullyRead: _readMarker, memberCount: 2),
  ];

  @override
  Future<String?> getStateEvent(String roomId, String eventType) async => null;

  @override
  Future<List<String>> getIgnoredUsers() async => const [];

  @override
  Future<String?> getRoomImagePack(String roomId) async => null;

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

  setUp(() {
    BareChatBackend.injectTestBackend(_ReadMarkerBackend());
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
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }
  }

  testWidgets('the unread count is printed exactly once on the chat screen', (
    tester,
  ) async {
    await openRoom(tester);

    // The timeline rendered at all: without this the absence checks below
    // could pass on an empty tree. Any message will do — the timeline builds
    // lazily, so a specific id can sit outside the built viewport.
    expect(find.textContaining(r'message $t'), findsWidgets);

    // The canonical place, with the count the read marker implies.
    expect(
      find.textContaining('$_unread unread'),
      findsOneWidget,
      reason:
          'the app-bar subtitle is the one place the unread count is allowed '
          "to be printed — '$_unread unread' must be there, exactly once",
    );

    // …and nowhere else: every printed 'unread' on this screen, whatever the
    // widget that printed it.
    expect(
      find.textContaining('unread'),
      findsOneWidget,
      reason:
          'a room with $_unread unread messages used to print the number in '
          "three places at once: the app-bar subtitle ('· $_unread unread'), "
          "the read-boundary pill ('-- $_unread unread messages --') and the "
          "scroll pill ('● $_unread new'). The boundary and the scroll "
          'position are not counts, so they say where, not how many',
    );

    // The two former duplicates, named: a pill that restates the number is a
    // regression even if the word 'unread' were to change.
    expect(find.textContaining('unread messages'), findsNothing);
    expect(find.textContaining('new ·'), findsNothing);

    // The boundary pill still marks the boundary — the removal is of the
    // count, not of the marker.
    expect(find.textContaining('New message'), findsOneWidget);
  });

  testWidgets("the room's own statistics are not on the conversation", (
    tester,
  ) async {
    await openRoom(tester);

    expect(
      find.textContaining('Most active'),
      findsNothing,
      reason:
          "the sender ranking is the room's statistic, not a message of the "
          'conversation, and the audit found it sitting permanently above the '
          'feed. It is asked for in the room-options menu instead',
    );
    expect(
      find.textContaining('Last activity'),
      findsNothing,
      reason:
          'service statistics do not occupy the feed; "Last activity" was the '
          'other of the two the audit named',
    );
  });

  testWidgets('the jump the statistics line offered survived, in the menu', (
    tester,
  ) async {
    await openRoom(tester);

    await tester.tap(find.byTooltip('Room options'));
    await tester.pumpAndSettle();

    expect(
      find.text('Jump to most active sender'),
      findsOneWidget,
      reason:
          'the line went, the action must not: the room-options menu carries '
          'the jump, and Ctrl+Shift+Y runs the same [_jumpToTopSender]',
    );
  });
}
