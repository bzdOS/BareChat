// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Order is taken from the core, not decided in Dart:
//  - the thread list sheet shows thread roots in the timeline's own order
//    (ChatController.events, newest first), not re-sorted by origin_server_ts;
//  - the spaces sidebar lists a space's children in the order the core's
//    space-children answer gives them, not re-sorted by anything Dart reads.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:barechat/barechat/ui/thread_view.dart';
import 'package:barechat/barechat/ui/widgets/spaces_sidebar.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart'
    show SpacesSidebarKeys;
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

BCEvent _root(String id, {required int ts}) => BCEvent(
  id,
  senderId: '@a:x',
  body: 'root $id',
  messageType: 'm.text',
  eventType: 'm.room.message',
  originServerTs: ts,
  content: {
    'body': 'root $id',
    'msgtype': 'm.text',
    BCEvent.threadSummaryContentKey: {'count': 2},
  },
);

BCEvent _threadReply(String id, String rootId, {required int ts}) => BCEvent(
  id,
  senderId: '@a:x',
  body: 'reply $id',
  messageType: 'm.text',
  eventType: 'm.room.message',
  originServerTs: ts,
  content: {
    'm.relates_to': {'rel_type': 'm.thread', 'event_id': rootId},
  },
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await BareChatBackend().init();
  });

  testWidgets('thread list sheet keeps the timeline order of the roots', (
    t,
  ) async {
    final ctrl = ChatController('!r:x', BareChatBackend());
    // Timeline (newest first) puts "first" before "second", although the
    // timestamps say the opposite: the sheet must follow the timeline.
    ctrl.events = [_root('first', ts: 10), _root('second', ts: 99)];
    late BuildContext ctx;
    await t.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: Builder(
          builder: (c) {
            ctx = c;
            return const Scaffold();
          },
        ),
      ),
    );
    await t.pumpAndSettle();
    showThreadListSheet(
      ctx,
      roomId: '!r:x',
      controller: ctrl,
      resolveMxc: (s) => s,
      currentUserId: '@me:x',
    );
    await t.pumpAndSettle();
    final top1 = t.getTopLeft(find.text('root first')).dy;
    final top2 = t.getTopLeft(find.text('root second')).dy;
    expect(top1, lessThan(top2));
    await t.pumpWidget(const SizedBox());
    ctrl.dispose();
  });

  testWidgets(
    'sheet lists a root that is not loaded and tap opens its thread',
    (t) async {
      final ctrl = ChatController('!r:x', BareChatBackend());
      // Only the replies are loaded; the root event itself is not in events.
      ctrl.events = [
        _threadReply('reply2', 'hidden-root', ts: 20),
        _threadReply('reply1', 'hidden-root', ts: 10),
      ];
      var resolveCalls = 0;
      late BuildContext ctx;
      await t.pumpWidget(
        MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: Builder(
            builder: (c) {
              ctx = c;
              return const Scaffold();
            },
          ),
        ),
      );
      await t.pumpAndSettle();
      showThreadListSheet(
        ctx,
        roomId: '!r:x',
        controller: ctrl,
        resolveMxc: (s) => s,
        currentUserId: '@me:x',
        resolveRootEventJson: (id) async {
          resolveCalls++;
          expect(id, 'hidden-root');
          return '{"event_id":"hidden-root","body":"hidden root text",'
              '"sender":"@a:x"}';
        },
      );
      await t.pumpAndSettle();
      expect(find.byType(ListTile), findsOneWidget);
      expect(find.text('hidden root text'), findsOneWidget);
      await t.tap(find.byType(ListTile));
      await t.pumpAndSettle();
      expect(find.byType(BCThreadView), findsOneWidget);
      expect(find.text('hidden root text'), findsOneWidget);
      expect(find.text('reply reply1'), findsOneWidget);
      expect(resolveCalls, 1);
      await t.pumpWidget(const SizedBox());
      ctrl.dispose();
    },
  );

  testWidgets('spaces sidebar lists children in the order the core gave', (
    t,
  ) async {
    BCRoom room(String id, String name) => BCRoom(id, name: name);
    final rooms = [
      BCRoom(
        '!p:x',
        name: 'Parent',
        isSpace: true,
        spaceChildren: ['!a:x', '!b:x', '!c:x', '!d:x'],
      ),
      room('!a:x', 'Aaa'),
      room('!b:x', 'Bbb'),
      room('!c:x', 'Ccc'),
      room('!d:x', 'Ddd'),
    ];
    final router = GoRouter(
      routes: [
        GoRoute(
          path: '/',
          builder: (c, s) => Scaffold(
            body: BCSpacesSidebar(
              rooms: rooms,
              // The core's answer: Ccc, Aaa, then Ddd; Bbb is not in it.
              // The order strings are deliberately not in that order.
              childOrderFetcher: (_) async => const [
                BCSpaceChild(roomId: '!c:x', order: 'z'),
                BCSpaceChild(roomId: '!a:x', order: 'a'),
                BCSpaceChild(roomId: '!d:x', order: 'm'),
              ],
            ),
          ),
        ),
      ],
    );
    await t.pumpWidget(MaterialApp.router(routerConfig: router));
    await t.pump();
    await t.tap(find.byKey(SpacesSidebarKeys.toggle('!p:x')));
    await t.pump();
    await t.pump();
    double top(String s) => t.getTopLeft(find.text(s)).dy;
    expect(top('Ccc'), lessThan(top('Aaa')));
    expect(top('Aaa'), lessThan(top('Ddd')));
    // A child the answer does not name stays after every named one.
    expect(top('Ddd'), lessThan(top('Bbb')));
  });
}
