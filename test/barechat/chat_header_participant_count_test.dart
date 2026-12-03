// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// The room header's participant count and its a11y name.
//
// Measured on the stand (android capture): the header read
// "8 сообщ. · 0 участников" in a room the client was in — the server's
// member_count said 0 while the client sat in the room. The count is now
// taken from facts the client holds (itself + the distinct senders of the
// loaded timeline), and the header's a11y name is assembled once: the
// subtitle line rendered twice (its own line plus an embedded copy in the
// topic/else line), so a screen reader read the counters twice.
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

const _roomId = '!header:localhost';

BCEvent _event(String id, String sender) => BCEvent(
  id,
  senderId: sender,
  body: 'message $id',
  messageType: 'm.text',
  eventType: 'm.room.message',
  originServerTs: 1700000000000 + int.parse(id.substring(2)),
);

/// A homeserver whose room carries a deliberately wrong member_count — the
/// stand's state, measured at 0 on a room the client is in — plus whatever
/// timeline the scenario needs.
class _HeaderBackend implements MatrixBackend {
  _HeaderBackend({required this.memberCount, required this.messages});

  final int memberCount;
  final List<BCEvent> messages;

  @override
  String? get userId => '@me:localhost';

  @override
  Future<void> syncStart({String? since}) async {}

  @override
  Future<void> markRead(String roomId, String eventId) async {}

  @override
  Future<BCSyncResult?> syncPoll() async => BCSyncResult(
    'b1',
    rooms: [
      BCRoom(
        _roomId,
        name: 'Stand room',
        membership: BCMembership.join,
        memberCount: memberCount,
        latestEventTime: 1700000000000,
      ),
    ],
  );

  @override
  Future<BCMessagesResult> getMessages(
    String roomId, {
    String? from,
    int limit = 30,
  }) async => BCMessagesResult(messages, end: '');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await initializeDateFormatting();
  });

  Future<void> pumpHeader(WidgetTester tester, _HeaderBackend backend) async {
    BareChatBackend.injectTestBackend(backend);
    addTearDown(BareChatBackend.resetBackend);
    await tester.pumpWidget(
      const MaterialApp(
        locale: Locale('ru'),
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: BCChatView(roomId: _roomId),
      ),
    );
    await BareChatBackend().startSync();
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    // Stop the poll loop inside the body and flush the in-flight poll, so no
    // timer outlives the tree (the pending-timer invariant is checked at
    // disposal).
    BareChatBackend().stopSync();
    await tester.pump(const Duration(seconds: 2));
  }

  /// The header's own semantics node — the one carrying the header flag and
  /// the merged subtitle text. The AppBar's own header node has an empty
  /// label, so "header flag plus a non-empty name" identifies ours.
  String headerName(WidgetTester tester) {
    final root =
        tester.binding.pipelineOwner.semanticsOwner!.rootSemanticsNode!;
    SemanticsNode? walk(SemanticsNode node) {
      if (node.flagsCollection.isHeader && node.label.isNotEmpty) return node;
      SemanticsNode? found;
      node.visitChildren((child) {
        found ??= walk(child);
        return found == null;
      });
      return found;
    }

    final header = walk(root);
    expect(
      header,
      isNotNull,
      reason: 'no header semantics node with a name was found at all',
    );
    // The room name and the subtitle line each carry their own schema
    // identifier, so each is a node of its own below the header node: what a
    // screen reader reads for the header is the header node's label plus the
    // labels of everything below it. Counting over that whole text keeps the
    // "once, not twice" check meaningful.
    final labels = <String>[];
    void collect(SemanticsNode node) {
      if (node.label.isNotEmpty) labels.add(node.label);
      node.visitChildren((child) {
        collect(child);
        return true;
      });
    }

    collect(header!);
    return labels.join('\n');
  }

  testWidgets(
    'the header counts participants by fact: 2 senders say "2 участника", not the server\'s 0',
    (tester) async {
      await pumpHeader(
        tester,
        _HeaderBackend(
          memberCount: 0,
          messages: [
            _event(r'$m1', '@bob:localhost'),
            _event(r'$m2', '@me:localhost'),
          ],
        ),
      );

      expect(
        find.text('2 сообщ. · 2 участника'),
        findsOneWidget,
        reason:
            'two distinct senders — the local user and one other — are in '
            'the room, so the header must say 2 участника; the server\'s '
            'member_count of 0 was measured wrong on a room the client is in',
      );
      expect(
        find.textContaining('0 участников'),
        findsNothing,
        reason: 'the server\'s 0 must not reach the header',
      );
    },
  );

  testWidgets('a room the client is in shows at least 1 участник', (
    tester,
  ) async {
    await pumpHeader(
      tester,
      _HeaderBackend(memberCount: 0, messages: const []),
    );

    expect(
      find.text('0 сообщ. · 1 участник'),
      findsOneWidget,
      reason:
          'the client being in the room is itself a fact: one '
          'participant, even with an empty timeline and the server\'s 0',
    );
  });

  testWidgets('the header a11y name carries the counters once, not twice', (
    tester,
  ) async {
    await pumpHeader(
      tester,
      _HeaderBackend(
        memberCount: 0,
        messages: [
          _event(r'$m1', '@bob:localhost'),
          _event(r'$m2', '@me:localhost'),
        ],
      ),
    );

    final name = headerName(tester);
    expect(
      name.contains('· 2 участника'),
      isTrue,
      reason: 'the header name must still carry the participant count: "$name"',
    );
    expect(
      '· 2 участника'.allMatches(name).length,
      1,
      reason:
          'the subtitle rendered twice — its own line plus an embedded '
          'copy in the topic/else line — so a screen reader read the '
          'counters twice: "$name"',
    );
  });

  testWidgets(
    'the empty-timeline room shape counts by fact, not the server 0',
    (tester) async {
      await pumpHeader(
        tester,
        _HeaderBackend(memberCount: 0, messages: const []),
      );

      // The server reports 0 members for a room the client is in — the
      // empty-timeline body must still count the local user as one
      // participant by fact (the same [_participantCount] the header
      // subtitle uses), never echoing the server's 0.
      expect(find.textContaining('0 участников'), findsNothing);
      expect(
        find.textContaining('В комнате 1 участник'),
        findsOneWidget,
      );
    },
  );
}
