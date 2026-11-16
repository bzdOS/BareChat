// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Localisation of the "timeline renders nothing" report, host-only: the server
// contract is confirmed, so this drives the page through the same door the live
// app uses — `BCChatView` builds its own `ChatController`, that controller calls
// `BareChatBackend.getMessages`, and `injectTestBackend` is what feeds it a page.
// Nothing is injected above the controller and no events are handed to a
// widget directly, because a red result caused by a hand-built fixture would
// prove nothing about the screen.
//
// The page is the one from the accepted controller test: eight messages of
// 1..95 characters, which on the device laid out as bubbles of 88/92/111/92/
// 142/92 px — none of them 120, which is the assumed-height arithmetic this
// report was about.
import 'dart:io';

import 'package:barechat/barechat/app/failed_send_store.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/barechat/ui/widgets/message_bubble.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _roomId = '!blankrepro:example.org';

/// The eight bodies, in the order the server returned them (oldest first).
List<String> _bodies() => [
  'one',
  'two words here',
  'three: a somewhat longer sentence that should wrap onto a second line in the bubble',
  '4',
  'five five five five five five five five five five five',
  '6',
  'seven seven seven seven seven seven seven seven seven seven seven seven seven seven seven seven',
  'eight',
];

List<BCEvent> _page() => [
  for (var i = 0; i < _bodies().length; i++)
    BCEvent(
      '\$page${i + 1}',
      senderId: '@chat:example.org',
      body: _bodies()[i],
      messageType: 'm.text',
      eventType: 'm.room.message',
      originServerTs: 1759700000000 + i * 1000,
    ),
];

/// Serves exactly one page, the way the live backend does, and nothing else.
/// `noSuchMethod` keeps the rest of the interface out of this file; the drain
/// below then has to tolerate *only* those gaps.
class _OnePageBackend implements MatrixBackend {
  int calls = 0;

  @override
  String? get userId => '@me:example.org';

  @override
  Future<BCMessagesResult> getMessages(
    String roomId, {
    String? from,
    int limit = 30,
  }) async {
    calls++;
    // `end` empty means "no older page", so the timeline's itemCount is exactly
    // the page length instead of page length + 1 for the load-earlier row.
    return BCMessagesResult(_page());
  }

  @override
  Future<void> markRead(String roomId, String eventId) async {}

  // Room metadata the chat view asks for while it opens. Without these the view
  // has no room to draw, so a missing timeline would be the fixture's fault
  // rather than the screen's.
  @override
  Future<BCRoom?> getRoom(String roomId) async =>
      BCRoom(roomId, name: 'blank repro', isDirectChat: true);

  @override
  Future<List<BCUser>> getMembers(String roomId) async => [
    BCUser('@chat:example.org', displayName: 'chat', membership: 'join'),
  ];

  @override
  Future<String?> getStateEvent(String roomId, String eventType) async => null;

  @override
  Future<String?> getRoomImagePack(String roomId) async => null;

  @override
  Future<List<String>> getIgnoredUsers() async => const [];

  // Asked for while the chat view opens (presence of the other member, the
  // account's custom emoji); nothing here has either.
  @override
  Future<Map<String, dynamic>?> getPresence(String userId) async => null;

  @override
  Future<String?> getUserImagePack() async => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  final backend = _OnePageBackend();
  late Directory fallbackDir;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    // loadMessages() now awaits FailedSendStore (secure storage) on the
    // initial load (ead93bef). Unmocked, that platform-channel call goes to
    // the real engine, never completes under the test's fake clock, and the
    // awaiting test sits until the 10-minute timeout.
    FlutterSecureStorage.setMockInitialValues(<String, String>{});
    // The same load also reads FailedSendStore's app-directory fallback file
    // (b88100fb). Without an override that asks the unmocked path_provider
    // channel for a directory and never completes either.
    fallbackDir = Directory.systemTemp.createTempSync('blank_repro_');
    FailedSendStore.fallbackDirOverride = fallbackDir;
    BareChatBackend.injectTestBackend(backend);
  });
  tearDown(() {
    FailedSendStore.fallbackDirOverride = null;
    fallbackDir.deleteSync(recursive: true);
    BareChatBackend.resetBackend();
  });

  /// Only the fake's unimplemented methods may throw; anything else is a real
  /// defect on the way down to the screen and must fail the test.
  void drainOnlyFakeGaps(WidgetTester tester) {
    var e = tester.takeException();
    while (e != null) {
      expect(
        e,
        isA<NoSuchMethodError>(),
        reason: 'unexpected exception on the way to the timeline: $e',
      );
      e = tester.takeException();
    }
  }

  testWidgets('every layer from the page to the semantics tree keeps all eight', (
    tester,
  ) async {
    // A tall surface so the reversed list builds every row: with a short
    // viewport "some rows are below the fold" would be indistinguishable from
    // "rows are missing", which is the exact confusion this file exists to
    // remove.
    tester.view.physicalSize = const Size(1200, 4800);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    // Disposed at the end of the body, not in a tearDown: the framework's
    // end-of-test verification runs before tearDowns and would flag the handle
    // as still active.
    final semantics = tester.ensureSemantics();

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: const BCChatView(roomId: _roomId),
      ),
    );
    await tester.pump(); // let L10n's deferred load resolve
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 500));
      drainOnlyFakeGaps(tester);
    }

    // Layer 1 - the controller's own view of the page. The widget builds its
    // controller privately, so this exercises the same getMessages contract the
    // screen uses, with the same injected backend.
    final ctrl = ChatController(_roomId, BareChatBackend());
    // Real file I/O (the fallback read) does not resolve in the fake-async
    // zone, so the awaited load runs in the real one.
    await tester.runAsync(() => ctrl.loadMessages());
    expect(ctrl.loadError, isNull);
    expect(ctrl.filteredEvents.length, 8, reason: 'controller dropped events');
    // The layer verdict, named in the log rather than only in a reason string,
    // so a reader of the run output can see which layer was measured.
    // ignore: avoid_print
    print(
      'LAYER controller: ${ctrl.filteredEvents.length}/8 events reach '
      'ChatController.filteredEvents (loadError=${ctrl.loadError}); '
      'carried by chat_controller.dart loadMessages -> events = result.events',
    );
    // Disposed here, not in a tearDown: the framework checks for pending timers
    // before tearDowns run, and this controller starts a one-second ticker in
    // its constructor that only dispose() cancels.
    ctrl.dispose();

    // Layer 2 - the list widget is on screen.
    final rendered = tester
        .widgetList<Text>(find.byType(Text))
        .map((t) => t.data ?? t.semanticsLabel ?? '')
        .where((s) => s.isNotEmpty)
        .toList();
    expect(
      find.byType(ListView),
      findsWidgets,
      reason:
          'no list widget in the chat view; rendered text: $rendered; '
          'bubbles=${find.byType(BCMessageBubble).evaluate().length}; '
          'scrollables=${find.byType(Scrollable).evaluate().length}; '
          'chatViews=${find.byType(BCChatView).evaluate().length}; '
          'scaffolds=${find.byType(Scaffold).evaluate().length}; '
          'getMessagesCalls=${backend.calls}',
    );

    // Layer 3 - all eight rows were built and laid out.
    expect(
      find.byType(BCMessageBubble),
      findsNWidgets(8),
      reason:
          'the timeline built ${find.byType(BCMessageBubble).evaluate().length} of 8 bubbles',
    );
    // ignore: avoid_print
    print(
      'LAYER rendered-messages: ${find.byType(BCMessageBubble).evaluate().length}/8 '
      'BCMessageBubble built and laid out on a 1600px logical viewport',
    );
    for (final body in _bodies()) {
      expect(
        find.text(body),
        findsOneWidget,
        reason: 'body not rendered: $body',
      );
    }
    // ignore: avoid_print
    print(
      'LAYER list-widget: ListView present in the chat view; '
      'built by chat_view.dart ListView.builder(reverse: true, itemCount: events.length)',
    );

    // Layer 4 - every message body reaches the semantics tree. The bubble used
    // to be found by its "Message options" label; 52e15b74 removed that label
    // on purpose, so the node is now identified by the body it speaks, matched
    // as a whole line of the node's (possibly merged) label.
    var reached = 0;
    for (final body in _bodies()) {
      final nodes = find.semantics.byLabel(
        RegExp('(^|\\n)${RegExp.escape(body)}(\\n|\$)'),
      );
      expect(
        nodes.evaluate(),
        isNotEmpty,
        reason: 'semantics tree has no node speaking "$body"',
      );
      reached++;
    }
    expect(reached, 8, reason: 'a message body is missing from semantics');
    // ignore: avoid_print
    print(
      'LAYER semantics: $reached/8 message bodies in the semantics tree '
      '(same count as rendered bubbles)',
    );

    // Nothing here may have been replaced by the load-error empty state: that
    // branch also renders "no messages", and it is what a bare roomId without a
    // session always produced.
    expect(
      backend.calls,
      greaterThan(0),
      reason: 'the page was never requested',
    );
    // ignore: avoid_print
    print(
      'LAYER backend: getMessages served ${backend.calls} time(s) during the run; '
      'VERDICT: no layer loses events - backend serves the page, the controller keeps '
      'all 8, the view renders 8, semantics exposes 8',
    );
    drainOnlyFakeGaps(tester);

    // The view starts the sync loop in initState; its poll Timer would outlive
    // the test and fail the framework's own end-of-test invariant. Disposing the
    // tree cancels it.
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    // Stops the sync loop's poll Timer, which lives in SyncUseCase rather than
    // in the widget tree, so disposing the tree alone leaves it pending.
    BareChatBackend.resetBackend();
    semantics.dispose();
  });
}
