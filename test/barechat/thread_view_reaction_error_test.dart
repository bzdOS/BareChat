// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// purpose: A reaction that fails to send from inside a thread must tell the
//   user, the way it does in the main timeline, instead of only being logged.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:barechat/barechat/ui/thread_view.dart';
import 'package:barechat/barechat/ui/widgets/message_bubble.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _roomId = '!room:example.org';

class _FailingReactionBackend implements MatrixBackend {
  bool fail = true;
  int sends = 0;

  @override
  String? get userId => '@me:example.org';

  @override
  Future<void> sendReaction(
    String roomId,
    String eventId,
    String reaction,
  ) async {
    sends++;
    if (fail) throw Exception('reaction rejected by server');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

BCEvent _root() => BCEvent(
  r'$root',
  senderId: '@alice:example.org',
  senderName: 'Alice',
  body: 'thread root',
  messageType: 'm.text',
  eventType: 'm.room.message',
  originServerTs: 1,
  content: {'body': 'thread root', 'msgtype': 'm.text'},
);

Future<ChatController> _pumpThread(
  WidgetTester tester,
  _FailingReactionBackend backend,
) async {
  BareChatBackend.injectTestBackend(backend);
  final ctrl = ChatController(_roomId, BareChatBackend());
  final root = _root();
  ctrl.events = [root];
  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      home: BCThreadView(
        roomId: _roomId,
        rootEvent: root,
        controller: ctrl,
        resolveMxc: (s) => s,
        currentUserId: '@me:example.org',
      ),
    ),
  );
  await tester.pumpAndSettle();
  return ctrl;
}

/// Tears the tree and controller down inside the test body: the pending-timer
/// invariant runs before addTearDown callbacks.
Future<void> _teardown(WidgetTester tester, ChatController ctrl) async {
  await tester.pumpWidget(const SizedBox());
  ctrl.dispose();
  await tester.pump(const Duration(seconds: 10));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => SharedPreferences.setMockInitialValues({}));
  tearDown(BareChatBackend.resetBackend);

  testWidgets('a failed reaction in a thread shows the error', (tester) async {
    final backend = _FailingReactionBackend();
    final ctrl = await _pumpThread(tester, backend);
    expect(find.byType(SnackBar), findsNothing);

    final bubble = tester.widget<BCMessageBubble>(
      find.byType(BCMessageBubble).first,
    );
    bubble.onReact('👍');
    await tester.pump();
    await tester.pump();

    expect(backend.sends, 1);
    expect(find.byType(SnackBar), findsOneWidget);
    expect(find.textContaining('reaction rejected by server'), findsOneWidget);
    await _teardown(tester, ctrl);
  });

  testWidgets('a reaction that succeeds shows no error', (tester) async {
    final backend = _FailingReactionBackend()..fail = false;
    final ctrl = await _pumpThread(tester, backend);

    tester
        .widget<BCMessageBubble>(find.byType(BCMessageBubble).first)
        .onReact('👍');
    await tester.pump();
    await tester.pump();

    expect(backend.sends, 1);
    expect(find.byType(SnackBar), findsNothing);
    await _teardown(tester, ctrl);
  });
}
