// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// Widget tests for BCSpacesSidebar/BCSpacesRailShell (REQ-ROOM-020): the
// requirement's `<verify>` clause specifically describes scrolling a
// "spaces sidebar containing sub-spaces" — before this widget existed,
// BareChat had no persistent surface showing a space's sub-spaces at all;
// the only way to see a sub-space was a full-screen push into
// space_browser.dart, one space at a time. These tests lock down:
//  - only TOP-LEVEL joined spaces render as root entries (a space already
//    nested inside another joined space must not also show at the root);
//  - expanding a space reveals its direct children (sub-spaces AND
//    sub-rooms) in place, without any navigation;
//  - tapping a room/space navigates exactly like the rest of the app
//    already does (context.go for a room, context.push for a space);
//  - the avatar/name layout this requirement's title names never hides the
//    name behind the avatar, even for a very long name;
//  - a cyclical m.space.child hierarchy can't crash/hang the widget;
//  - BCSpacesRailShell's own setting+width gate, mirroring
//    adaptive_chat_shell_test.dart's conventions for the analogous
//    room-list sidebar.
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/widgets/spaces_sidebar.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    // Ephemeral (no dbPath) init — enough for BCSpacesSidebar's
    // `_backend.resolveMxc`/change-notifier plumbing to be safe (not
    // logged in, but not uninitialized either) — same precedent as
    // chat_list_item_test.dart.
    await BareChatBackend().init();
  });

  // A space with two children: a sub-space and a plain room.
  BCRoom space(String id, {String? name, List<String> children = const [], int notificationCount = 0}) =>
      BCRoom(id, name: name ?? id, isSpace: true, spaceChildren: children, notificationCount: notificationCount);
  BCRoom room(String id, {String? name, int notificationCount = 0, bool hasNewMessages = false}) =>
      BCRoom(id, name: name ?? id, notificationCount: notificationCount, hasNewMessages: hasNewMessages);

  Widget sidebarOf(List<BCRoom> rooms, {Map<String, void Function(GoRouterState)>? onNav}) {
    final router = GoRouter(initialLocation: '/', routes: [
      GoRoute(
        path: '/',
        builder: (context, state) => Scaffold(body: BCSpacesSidebar(rooms: rooms)),
      ),
      GoRoute(
        path: '/bc/rooms/:roomid',
        builder: (context, state) {
          onNav?['room']?.call(state);
          return const Scaffold(body: Text('fake room screen'));
        },
      ),
      GoRoute(
        path: '/bc/spaces/:spaceid',
        builder: (context, state) {
          onNav?['space']?.call(state);
          return const Scaffold(body: Text('fake space browser screen'));
        },
      ),
    ]);
    return MaterialApp.router(routerConfig: router);
  }

  // covers: REQ-ROOM-020
  group('BCSpacesSidebar: top-level filtering', () {
    testWidgets('only a space with no parent shows as a root entry', (tester) async {
      final rooms = [
        space('!parent:s', name: 'Parent Space', children: ['!child:s']),
        space('!child:s', name: 'Child Space'),
      ];
      await tester.pumpWidget(sidebarOf(rooms));
      await tester.pump();

      expect(find.text('Parent Space'), findsOneWidget);
      // The nested space must not ALSO appear as a root entry — only after
      // its parent is expanded.
      expect(find.text('Child Space'), findsNothing);
    });

    testWidgets('shows "No spaces yet" when there are no spaces at all', (tester) async {
      await tester.pumpWidget(sidebarOf([room('!r:s', name: 'Just a room')]));
      await tester.pump();

      expect(find.text('No spaces yet'), findsOneWidget);
    });
  });

  group('BCSpacesSidebar: expand/collapse reveals real hierarchy', () {
    testWidgets('expanding a space reveals both a sub-space and a sub-room', (tester) async {
      final rooms = [
        space('!parent:s', name: 'Parent Space', children: ['!child:s', '!room1:s']),
        space('!child:s', name: 'Child Space'),
        room('!room1:s', name: 'Room One'),
      ];
      await tester.pumpWidget(sidebarOf(rooms));
      await tester.pump();

      expect(find.text('Child Space'), findsNothing);
      expect(find.text('Room One'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('spaces-sidebar-toggle-!parent:s')));
      await tester.pump();

      expect(find.text('Child Space'), findsOneWidget);
      expect(find.text('Room One'), findsOneWidget);
    });

    testWidgets('a sub-space can itself be expanded to reveal ITS children (2 levels deep)', (tester) async {
      final rooms = [
        space('!parent:s', name: 'Parent Space', children: ['!child:s']),
        space('!child:s', name: 'Child Space', children: ['!grandchild:s']),
        room('!grandchild:s', name: 'Grandchild Room'),
      ];
      await tester.pumpWidget(sidebarOf(rooms));
      await tester.pump();

      await tester.tap(find.byKey(const ValueKey('spaces-sidebar-toggle-!parent:s')));
      await tester.pump();
      expect(find.text('Child Space'), findsOneWidget);
      expect(find.text('Grandchild Room'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('spaces-sidebar-toggle-!child:s')));
      await tester.pump();
      expect(find.text('Grandchild Room'), findsOneWidget);
    });

    testWidgets('collapsing hides children again', (tester) async {
      final rooms = [
        space('!parent:s', name: 'Parent Space', children: ['!room1:s']),
        room('!room1:s', name: 'Room One'),
      ];
      await tester.pumpWidget(sidebarOf(rooms));
      await tester.pump();

      final toggle = find.byKey(const ValueKey('spaces-sidebar-toggle-!parent:s'));
      await tester.tap(toggle);
      await tester.pump();
      expect(find.text('Room One'), findsOneWidget);

      await tester.tap(toggle);
      await tester.pump();
      expect(find.text('Room One'), findsNothing);
    });

    testWidgets('a childless space has no expand toggle', (tester) async {
      await tester.pumpWidget(sidebarOf([space('!lonely:s', name: 'Lonely Space')]));
      await tester.pump();

      expect(find.byKey(const ValueKey('spaces-sidebar-toggle-!lonely:s')), findsNothing);
    });
  });

  group('BCSpacesSidebar: navigation wiring reuses existing routes', () {
    testWidgets('tapping a room row navigates to /bc/rooms/:roomid', (tester) async {
      String? navigatedRoomId;
      final rooms = [
        space('!parent:s', name: 'Parent Space', children: ['!room1:s']),
        room('!room1:s', name: 'Room One'),
      ];
      await tester.pumpWidget(sidebarOf(rooms, onNav: {
        'room': (state) => navigatedRoomId = state.pathParameters['roomid'],
      }));
      await tester.pump();

      await tester.tap(find.byKey(const ValueKey('spaces-sidebar-toggle-!parent:s')));
      await tester.pump();
      await tester.tap(find.text('Room One'));
      await tester.pumpAndSettle();

      expect(navigatedRoomId, '!room1:s');
    });

    testWidgets('tapping a space row navigates to /bc/spaces/:spaceid (not just expands it)', (tester) async {
      String? navigatedSpaceId;
      final rooms = [space('!parent:s', name: 'Parent Space')];
      await tester.pumpWidget(sidebarOf(rooms, onNav: {
        'space': (state) => navigatedSpaceId = state.pathParameters['spaceid'],
      }));
      await tester.pump();

      await tester.tap(find.text('Parent Space'));
      await tester.pumpAndSettle();

      expect(navigatedSpaceId, '!parent:s');
    });
  });

  group('BCSpacesSidebar: REQ-ROOM-020 avatar/name layout', () {
    testWidgets('a very long room name is truncated, never overlapping the avatar '
        '(Expanded slot + maxLines:1 + ellipsis, same guard as chat_list_item.dart)', (tester) async {
      final longName = 'A' * 200;
      await tester.pumpWidget(sidebarOf([
        space('!parent:s', name: 'Parent Space', children: ['!room1:s']),
        room('!room1:s', name: longName),
      ]));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('spaces-sidebar-toggle-!parent:s')));
      await tester.pump();

      final textWidget = tester.widget<Text>(find.text(longName));
      expect(textWidget.maxLines, 1);
      expect(textWidget.overflow, TextOverflow.ellipsis);
      // The name sits inside an Expanded slot (its own row-level Expanded,
      // nested inside the sidebar's outer Expanded ListView area — hence
      // "at least one", not "exactly one"), not stacked on the avatar.
      expect(
        find.ancestor(of: find.text(longName), matching: find.byType(Expanded)),
        findsAtLeastNWidgets(1),
      );
    });
  });

  // covers: REQ-ROOM-007
  group('BCSpacesSidebar: unread aggregation (REQ-ROOM-007)', () {
    testWidgets('a space badge reflects its own count plus its children\'s, even collapsed', (tester) async {
      final rooms = [
        space('!parent:s', name: 'Parent Space', children: ['!room1:s'], notificationCount: 2),
        room('!room1:s', name: 'Room One', notificationCount: 5),
      ];
      await tester.pumpWidget(sidebarOf(rooms));
      await tester.pump();

      // Collapsed — the child row isn't rendered, but the space's own
      // badge already includes its count (2 + 5 = 7).
      expect(find.text('7'), findsOneWidget);
    });
  });

  group('BCSpacesSidebar: cycle safety', () {
    testWidgets('a space listing itself as its own child does not hang or crash '
        '(known v1 edge case: spaceChildRoomIds — reused as-is from room_store.dart '
        '— treats a self-reference as "already has a dedicated entry point", so a '
        'space that only ever lists itself has no top-level entry to expand from; '
        'a real client never creates this via SpaceUseCase.addChild\'s own '
        'spaceId==childRoomId guard, so this only matters for a malformed/'
        'adversarial hierarchy, not normal use — documented, not silently '
        'special-cased away)', (tester) async {
      final rooms = [space('!loopy:s', name: 'Loopy Space', children: ['!loopy:s'])];
      await tester.pumpWidget(sidebarOf(rooms));
      await tester.pump();

      // Renders fine — no hang, no crash, no duplicate/infinite rows — it
      // just has no reachable root entry to expand from, same as the
      // mutual-cycle case below.
      expect(find.text('No spaces yet'), findsOneWidget);
      expect(find.text('Loopy Space'), findsNothing);
    });

    testWidgets('a mutual two-space cycle (A child B, B child A) does not hang or crash', (tester) async {
      final rooms = [
        space('!a:s', name: 'Space A', children: ['!b:s']),
        space('!b:s', name: 'Space B', children: ['!a:s']),
      ];
      await tester.pumpWidget(sidebarOf(rooms));
      await tester.pump();

      // Both are children of each other, so per spaceChildRoomIds neither
      // is "top-level" — a real (if unusual) consequence of a cyclical
      // hierarchy the sidebar must still not crash on.
      expect(find.text('No spaces yet'), findsOneWidget);
    });
  });

  group('BCSpacesRailShell', () {
    setUp(() async {
      await AppState().setBool('spacesSidebar', false);
    });

    Future<void> pump(WidgetTester tester, {required bool enabled, required Size size}) async {
      await AppState().setBool('spacesSidebar', enabled);
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(MaterialApp(
        home: BCSpacesRailShell(
          child: Container(key: const Key('chat-content')),
          // The real rail is BCSpacesSidebar, which needs a live backend
          // this sandbox doesn't have — see BCSpacesRailShell's `rail` DI
          // seam (same shape as AdaptiveChatShell's own `sidebar` param).
          rail: Container(key: const Key('rail-content')),
        ),
      ));
      await tester.pump();
    }

    testWidgets('setting off + wide screen: renders child unchanged, no rail', (tester) async {
      await pump(tester, enabled: false, size: const Size(1600, 900));

      expect(find.byKey(const Key('chat-content')), findsOneWidget);
      expect(find.byKey(const Key('rail-content')), findsNothing);
    });

    testWidgets('setting on + narrow screen: renders child unchanged, no rail', (tester) async {
      await pump(tester, enabled: true, size: const Size(900, 900));

      expect(find.byKey(const Key('chat-content')), findsOneWidget);
      expect(find.byKey(const Key('rail-content')), findsNothing);
    });

    testWidgets('setting on + wide screen (>= wideBreakpoint): shows the rail alongside the child', (tester) async {
      await pump(tester, enabled: true, size: const Size(1600, 900));

      expect(find.byKey(const Key('chat-content')), findsOneWidget);
      expect(find.byKey(const Key('rail-content')), findsOneWidget);
      expect(
        tester.getSize(find.byKey(const Key('rail-content'))).width,
        BCSpacesRailShell.railWidth,
      );
    });

    testWidgets('exactly at the breakpoint counts as wide', (tester) async {
      await pump(tester, enabled: true, size: Size(BCSpacesRailShell.wideBreakpoint, 900));

      expect(find.byKey(const Key('rail-content')), findsOneWidget);
    });

    testWidgets('just under the breakpoint falls back to unchanged child', (tester) async {
      await pump(tester, enabled: true, size: Size(BCSpacesRailShell.wideBreakpoint - 1, 900));

      expect(find.byKey(const Key('rail-content')), findsNothing);
    });
  });
}
