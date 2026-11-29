// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// A reacted message shows the chip only (no "N reactions" / hint text inside
// the bubble), the chat header has no reaction summary line, and the peer
// avatar sits beside the bubble, not on a row above it.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/barechat/ui/widgets/bc_avatar.dart';
import 'package:barechat/barechat/ui/widgets/message_bubble.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _roomId = '!r:localhost';

BCEvent _msg() => BCEvent(
  r'$m1',
  senderId: '@peer:localhost',
  senderName: 'Peer',
  body: 'offline from B',
  messageType: 'm.text',
  eventType: 'm.room.message',
  originServerTs: 1700000000000,
  status: BCEventStatus.sent,
);

BCEvent _react() => BCEvent(
  r'$r1',
  senderId: '@peer:localhost',
  body: '',
  messageType: '',
  eventType: 'm.reaction',
  originServerTs: 1700000001000,
  status: BCEventStatus.sent,
  content: {
    'm.relates_to': {
      'rel_type': 'm.annotation',
      'event_id': r'$m1',
      'key': '❤',
    },
  },
);

class _Backend implements MatrixBackend {
  @override
  String? get userId => '@me:localhost';
  @override
  Future<BCMessagesResult> getMessages(
    String roomId, {
    String? from,
    int limit = 30,
  }) async => BCMessagesResult([_msg(), _react()], end: '');
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

Widget _bubbleApp() => MaterialApp(
  localizationsDelegates: L10n.localizationsDelegates,
  supportedLocales: L10n.supportedLocales,
  home: Scaffold(
    body: ListView(
      children: [
        BCMessageBubble(
          event: _msg(),
          roomId: _roomId,
          outgoing: false,
          reactions: [_react()],
          onReact: (_) {},
          onDelete: () {},
          resolveMxc: (s) => s,
          isImage: false,
        ),
      ],
    ),
  ),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    // init() no longer builds the sync use case without a native core, so
    // resetBackend() would hit an uninitialised _sync; inject the fake instead.
    BareChatBackend.injectTestBackend(_Backend());
  });
  tearDown(BareChatBackend.resetBackend);

  testWidgets('reacted bubble: chip only, count and toggle stay in semantics', (
    t,
  ) async {
    final h = t.ensureSemantics();
    await t.pumpWidget(_bubbleApp());
    await t.pumpAndSettle();
    expect(find.text('❤'), findsOneWidget);
    expect(find.text('1 reaction'), findsNothing);
    expect(find.text('Tap a reaction to toggle'), findsNothing);
    expect(
      find.byWidgetPredicate(
        (w) =>
            w is Semantics &&
            (w.properties.label ?? '').contains('1 reaction') &&
            (w.properties.label ?? '').contains('Tap a reaction to toggle'),
      ),
      findsOneWidget,
    );
    h.dispose();
  });

  testWidgets('peer avatar sits beside the bubble', (t) async {
    await t.pumpWidget(_bubbleApp());
    await t.pumpAndSettle();
    final av = t.getRect(find.byType(BCAvatar).first);
    final body = t.getRect(find.text('offline from B'));
    final bubbleBox = t.getRect(
      find
          .ancestor(
            of: find.text('offline from B'),
            matching: find.byWidgetPredicate(
              (w) => w is Container && w.decoration != null,
            ),
          )
          .first,
    );
    expect(av.right, lessThanOrEqualTo(bubbleBox.left));
    expect(
      av.top < bubbleBox.bottom && av.bottom > bubbleBox.top,
      isTrue,
      reason: 'avatar $av vs bubble $bubbleBox (text $body)',
    );
  });

  testWidgets('chat header has no reaction summary line', (t) async {
    BareChatBackend.injectTestBackend(_Backend());
    await initializeDateFormatting();
    t.view.physicalSize = const Size(1280, 800);
    t.view.devicePixelRatio = 1.0;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    await t.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: const BCChatView(roomId: _roomId),
      ),
    );
    await t.pump();
    for (var i = 0; i < 8; i++) {
      await t.pump(const Duration(milliseconds: 500));
    }
    t.takeException();
    // The reacted message is loaded (its chip is on screen)...
    expect(find.text('❤'), findsWidgets);
    // ...but no header line summarises reactions.
    expect(
      find.textContaining('most reactions', findRichText: true),
      findsNothing,
    );
    expect(find.textContaining(RegExp(r'\d reactions? ·')), findsNothing);
  });
}
