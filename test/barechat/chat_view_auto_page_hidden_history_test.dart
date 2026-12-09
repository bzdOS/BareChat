// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Auto-paging of older history decides on what the timeline DRAWS, and is
// bounded. Pages made only of events the timeline hides (reactions here) leave
// the rendered list unscrollable; before the bound the view called loadMore()
// page after page until the server ran out of history.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

// A room id per test: the message cache is keyed by room and outlives a test.
int _roomSeq = 0;

BCEvent _message(String id, [int n = 0]) => BCEvent(
  id,
  senderId: '@bob:localhost',
  body: 'message $id',
  messageType: 'm.text',
  eventType: 'm.room.message',
  // Older pages carry older timestamps, as a real server's do.
  originServerTs: 1700000000000 - n * 1000,
);

BCEvent _reaction(String id) => BCEvent(
  id,
  senderId: '@bob:localhost',
  eventType: 'm.reaction',
  originServerTs: 1700000000000,
  content: {
    'm.relates_to': {
      'rel_type': 'm.annotation',
      'event_id': r'$target',
      'key': 'x',
    },
  },
);

/// Page [n] (0 = the initial page, 1.. = older pages) -> result.
typedef _Pages = BCMessagesResult Function(int n);

class _PagedBackend implements MatrixBackend {
  _PagedBackend(this.pages);
  final _Pages pages;
  int calls = 0;

  /// getMessages calls made with a `from` token, i.e. older-history pages.
  int get olderCalls => calls > 0 ? calls - 1 : 0;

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
  }) async => pages(calls++);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<_PagedBackend> _open(WidgetTester tester, _Pages pages) async {
  final backend = _PagedBackend(pages);
  BareChatBackend.injectTestBackend(backend);
  tester.view.physicalSize = const Size(1000, 1600);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      home: BCChatView(roomId: '!hidden${_roomSeq++}:localhost'),
    ),
  );
  for (var i = 0; i < 40; i++) {
    // Real time too: the controller awaits real I/O (the local store read)
    // that the fake clock of pump() alone never lets finish.
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 15)),
    );
    await tester.pump(const Duration(milliseconds: 120));
  }
  return backend;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await initializeDateFormatting();
  });

  tearDown(BareChatBackend.resetBackend);

  const bound = 3; // BCChatView state's kAutoPagesWithoutVisibleEvent

  testWidgets('(a) only hidden older pages: paging stops at the bound', (
    tester,
  ) async {
    final backend = await _open(tester, (n) {
      if (n == 0) return BCMessagesResult([_message(r'$m0')], end: 't0');
      return BCMessagesResult([
        for (var i = 0; i < 5; i++) _reaction('\$r$n.$i'),
      ], end: 't$n'); // the server never runs out
    });
    expect(find.text(r'message $m0'), findsOneWidget);
    expect(
      backend.olderCalls,
      bound,
      reason:
          'older pages brought nothing visible: exactly $bound automatic '
          'pages, then silence',
    );
  });

  testWidgets('(b) a visible event resets the bound and shows', (tester) async {
    final backend = await _open(tester, (n) {
      if (n == 0) return BCMessagesResult([_message(r'$m0')], end: 't0');
      if (n == 3) return BCMessagesResult([_message(r'$old', 3)], end: 't3');
      return BCMessagesResult([_reaction('\$r$n')], end: 't$n');
    });
    expect(find.text(r'message $old'), findsOneWidget);
    // 2 hidden pages + the visible one + a fresh budget of `bound`.
    expect(backend.olderCalls, 3 + bound);
  });

  testWidgets('(c) short room with a server that has more still completes', (
    tester,
  ) async {
    final backend = await _open(tester, (n) {
      if (n == 0) return BCMessagesResult([_message(r'$m0')], end: 't0');
      return BCMessagesResult([_message('\$m$n', n)], end: n < 6 ? 't$n' : '');
    });
    for (var n = 0; n <= 6; n++) {
      expect(find.text('message \$m$n'), findsOneWidget, reason: 'm$n');
    }
    expect(backend.olderCalls, 6);
  });

  testWidgets('(d) hasMore=false: no older page is requested', (tester) async {
    final backend = await _open(
      tester,
      (n) => BCMessagesResult([_message(r'$m0')], end: ''),
    );
    expect(find.text(r'message $m0'), findsOneWidget);
    expect(backend.olderCalls, 0);
  });
}
