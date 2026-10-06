// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

// The same layer walk as the host-side widget test, run on a real Android
// device: the page comes in through `injectTestBackend`, `BCChatView` builds its
// own controller from it, and the run prints one named LAYER line per layer so
// the device log carries the verdict. No homeserver and no stand involved.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/barechat/ui/widgets/message_bubble.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _roomId = '!devicelayer:example.org';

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
          '\$dev${i + 1}',
          senderId: '@chat:example.org',
          body: _bodies()[i],
          messageType: 'm.text',
          eventType: 'm.room.message',
          originServerTs: 1759700000000 + i * 1000,
        ),
    ];

class _OnePageBackend implements MatrixBackend {
  int calls = 0;

  @override
  String? get userId => '@me:example.org';

  @override
  Future<BCMessagesResult> getMessages(String roomId, {String? from, int limit = 30}) async {
    calls++;
    return BCMessagesResult(_page());
  }

  @override
  Future<void> markRead(String roomId, String eventId) async {}

  @override
  Future<BCRoom?> getRoom(String roomId) async =>
      BCRoom(roomId, name: 'device layer', isDirectChat: true);

  @override
  Future<List<BCUser>> getMembers(String roomId) async =>
      [BCUser('@chat:example.org', displayName: 'chat', membership: 'join')];

  @override
  Future<String?> getStateEvent(String roomId, String eventType) async => null;

  @override
  Future<String?> getRoomImagePack(String roomId) async => null;

  @override
  Future<List<String>> getIgnoredUsers() async => const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  final backend = _OnePageBackend();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    BareChatBackend.injectTestBackend(backend);
  });
  tearDown(BareChatBackend.resetBackend);

  void drainOnlyFakeGaps(WidgetTester tester) {
    var e = tester.takeException();
    while (e != null) {
      expect(e, isA<NoSuchMethodError>(),
          reason: 'unexpected exception on the way to the timeline: $e');
      e = tester.takeException();
    }
  }

  testWidgets('device: every layer from the page to the semantics tree keeps all eight',
      (tester) async {
    // Tall logical surface so all rows build: on a short one "below the fold"
    // looks exactly like "missing", which is the confusion this run removes.
    tester.view.physicalSize = const Size(1200, 4800);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final semantics = tester.ensureSemantics();

    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      home: const BCChatView(roomId: _roomId),
    ));
    await tester.pump();
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 500));
      drainOnlyFakeGaps(tester);
    }

    final ctrl = ChatController(_roomId, BareChatBackend());
    await ctrl.loadMessages();
    expect(ctrl.loadError, isNull);
    expect(ctrl.filteredEvents.length, 8, reason: 'controller dropped events');
    // ignore: avoid_print
    print('LAYER controller: ${ctrl.filteredEvents.length}/8 events reach '
        'ChatController.filteredEvents (loadError=${ctrl.loadError}); '
        'carried by chat_controller.dart loadMessages -> events = result.events');
    // The controller starts a one-second ticker in its constructor that only
    // dispose() cancels, so it is disposed here rather than in a tearDown.
    ctrl.dispose();

    expect(find.byType(ListView), findsWidgets, reason: 'no list widget in the chat view');
    // ignore: avoid_print
    print('LAYER list-widget: ListView present in the chat view; '
        'built by chat_view.dart ListView.builder(reverse: true, itemCount: events.length)');

    expect(find.byType(BCMessageBubble), findsNWidgets(8),
        reason: 'the timeline built ${find.byType(BCMessageBubble).evaluate().length} of 8 bubbles');
    // ignore: avoid_print
    print('LAYER rendered-messages: ${find.byType(BCMessageBubble).evaluate().length}/8 '
        'BCMessageBubble built and laid out');

    for (final body in _bodies()) {
      expect(find.text(body), findsOneWidget, reason: 'body not rendered: $body');
    }

    final messageNodes = find.bySemanticsLabel(RegExp('Message options'));
    expect(messageNodes, findsNWidgets(8),
        reason: 'semantics tree carries ${messageNodes.evaluate().length} of 8 message nodes');
    // ignore: avoid_print
    print('LAYER semantics: ${messageNodes.evaluate().length}/8 message nodes in the '
        'semantics tree (same count as rendered bubbles)');

    expect(backend.calls, greaterThan(0), reason: 'the page was never requested');
    // ignore: avoid_print
    print('LAYER backend: getMessages served ${backend.calls} time(s); '
        'VERDICT: no layer loses events on the device - backend serves the page, '
        'the controller keeps all 8, the view renders 8, semantics exposes 8');
    drainOnlyFakeGaps(tester);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    BareChatBackend.resetBackend();
    semantics.dispose();
  });
}