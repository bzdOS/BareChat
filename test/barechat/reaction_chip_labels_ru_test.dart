// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-L10N-001: accessibility labels (semantics tree) of the chat-list filter
// chips and of a message bubble's reaction chips follow the app locale
// (Russian here); none of the English strings screen readers used to read
// out may appear.
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_list.dart';
import 'package:barechat/barechat/ui/widgets/message_bubble.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart' show ChatlistKeys;

class _ThinBackend implements MatrixBackend {
  @override
  String? get userId => '@me:example.org';
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

BCEvent _reaction(String id, String sender, String key) => BCEvent(
  id,
  senderId: sender,
  eventType: 'm.reaction',
  content: {
    'm.relates_to': {'event_id': r'$t1', 'key': key, 'rel_type': 'm.annotation'},
  },
);

const _english = [
  'Show chats with unread messages',
  'Rooms grouped in a space',
  'Show pending invites',
  'Show only direct messages',
  'Show only group rooms',
  'Show chats where you were mentioned',
  'Show muted chats',
  'Show favourite chats',
  'Show archived chats',
  'Text message',
  'Font:',
  'reaction',
  'reacted',
  'tap to toggle',
  'long-press to copy',
  'You and',
  'more',
];

void _noEnglish(String all) {
  for (final e in _english) {
    expect(all.contains(e), isFalse, reason: 'English "$e" in: $all');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(
    () => SharedPreferences.setMockInitialValues({
      'whats_new_seen_version': 'test-version',
    }),
  );
  setUp(() => BareChatBackend.injectTestBackend(_ThinBackend()));
  tearDown(BareChatBackend.resetBackend);

  testWidgets('ru: chat-list filter chip/menu tooltips are Russian', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(600, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final handle = tester.ensureSemantics();
    final router = GoRouter(
      routes: [
        GoRoute(
          path: '/',
          builder: (c, s) => BCChatList(
            rooms: [BCRoom('!a:s.org', name: 'Работа', unreadCount: 5)],
            isLoggedIn: true,
          ),
        ),
      ],
    );
    await tester.pumpWidget(
      MaterialApp.router(
        locale: const Locale('ru'),
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        routerConfig: router,
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.byTooltip('Показать чаты с непрочитанными сообщениями'),
      findsWidgets,
    );
    // Open the "More filters" menu: the remaining chips live there.
    await tester.tap(find.byKey(ChatlistKeys.moreFilters));
    await tester.pumpAndSettle();
    expect(
      find.byTooltip('Комнаты, сгруппированные в пространство'),
      findsWidgets,
    );
    final all = StringBuffer();
    final root = tester.binding.pipelineOwner.semanticsOwner!.rootSemanticsNode!;
    void walk(SemanticsNode n) {
      final d = n.getSemanticsData();
      all.writeln('${d.label} | ${d.tooltip}');
      n.visitChildren((c) {
        walk(c);
        return true;
      });
    }

    walk(root);
    _noEnglish(all.toString());
    handle.dispose();
  });

  testWidgets('ru: bubble reaction chips and menu labels are Russian', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1200, 2400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    SharedPreferences.setMockInitialValues({});
    final handle = tester.ensureSemantics();
    final reactions = [
      _reaction('r1', '@bob:localhost', '👍'),
      _reaction('r2', '@carol:localhost', '👍'),
      _reaction('r3', '@dave:localhost', '👍'),
      _reaction('r4', '@erin:localhost', '👍'),
      _reaction('r5', '@bob:localhost', '🎉'),
      _reaction('r6', '@bob:localhost', '❤'),
      _reaction('r7', '@bob:localhost', '😂'),
      _reaction('r8', '@bob:localhost', '🔥'),
      _reaction('r9', '@bob:localhost', '👀'),
      _reaction('r10', '@bob:localhost', '🙏'),
      _reaction('r11', '@bob:localhost', '😮'),
    ];
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('ru'),
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: Scaffold(
          body: BCMessageBubble(
            event: BCEvent(
              r'$t1',
              senderId: '@bob:localhost',
              body: 'hello',
              messageType: 'm.text',
              eventType: 'm.room.message',
              originServerTs: 1700000000000,
              status: BCEventStatus.sent,
              content: {'msgtype': 'm.text', 'body': 'hello'},
            ),
            roomId: '!r:localhost',
            outgoing: false,
            reactions: reactions,
            onReact: (_) {},
            onDelete: () {},
            resolveMxc: (s) => s,
            isImage: false,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final all = StringBuffer();
    void walk(SemanticsNode n) {
      final d = n.getSemanticsData();
      all.writeln('${d.label} | ${d.tooltip}');
      n.visitChildren((c) {
        walk(c);
        return true;
      });
    }

    walk(tester.binding.pipelineOwner.semanticsOwner!.rootSemanticsNode!);
    final text = all.toString();
    expect(text, contains('реакци'));
    expect(text, contains('долгое нажатие — копировать'));
    _noEnglish(text);

    final node = tester.getSemantics(find.text('hello'));
    tester.binding.pipelineOwner.semanticsOwner!
        .performAction(node.id, SemanticsAction.longPress);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    tester.takeException(); // pre-existing sheet overflow, not under test
    expect(find.textContaining('Шрифт: '), findsOneWidget);
    expect(find.textContaining('Текстовое сообщение'), findsWidgets);
    expect(find.textContaining('Font: '), findsNothing);
    expect(find.textContaining('Text message'), findsNothing);
    final menu = StringBuffer();
    void walkMenu(SemanticsNode n) {
      final d = n.getSemanticsData();
      menu.writeln('${d.label} | ${d.tooltip}');
      n.visitChildren((c) {
        walkMenu(c);
        return true;
      });
    }

    walkMenu(tester.binding.pipelineOwner.semanticsOwner!.rootSemanticsNode!);
    expect(menu.toString(), contains('Шрифт: '));
    expect(menu.toString().contains('Font:'), isFalse);
    expect(menu.toString().contains('Text message'), isFalse);
    handle.dispose();
  });
}
