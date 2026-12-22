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
import 'dart:async';

import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/generated/settings.g.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart';
import 'package:barechat/barechat/ui/widgets/spaces_sidebar.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart' show SpacesSidebarKeys;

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
  BCRoom space(
    String id, {
    String? name,
    List<String> children = const [],
    int notificationCount = 0,
  }) => BCRoom(
    id,
    name: name ?? id,
    isSpace: true,
    spaceChildren: children,
    notificationCount: notificationCount,
  );
  BCRoom room(
    String id, {
    String? name,
    int notificationCount = 0,
    bool hasNewMessages = false,
  }) => BCRoom(
    id,
    name: name ?? id,
    notificationCount: notificationCount,
    hasNewMessages: hasNewMessages,
  );

  Widget sidebarOf(
    List<BCRoom> rooms, {
    Map<String, void Function(GoRouterState)>? onNav,
    Future<List<BCSpaceChild>> Function(String spaceId)? childOrderFetcher,
  }) {
    final router = GoRouter(
      initialLocation: '/',
      routes: [
        GoRoute(
          path: '/',
          builder: (context, state) => Scaffold(
            body: BCSpacesSidebar(
              rooms: rooms,
              childOrderFetcher: childOrderFetcher,
            ),
          ),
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
      ],
    );
    return MaterialApp.router(routerConfig: router);
  }

  // covers: REQ-ROOM-020
  group('BCSpacesSidebar: top-level filtering', () {
    testWidgets('only a space with no parent shows as a root entry', (
      tester,
    ) async {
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

    testWidgets('shows "No spaces yet" when there are no spaces at all', (
      tester,
    ) async {
      await tester.pumpWidget(sidebarOf([room('!r:s', name: 'Just a room')]));
      await tester.pump();

      expect(find.text('No spaces yet'), findsOneWidget);
    });
  });

  group('BCSpacesSidebar: expand/collapse reveals real hierarchy', () {
    testWidgets('expanding a space reveals both a sub-space and a sub-room', (
      tester,
    ) async {
      final rooms = [
        space(
          '!parent:s',
          name: 'Parent Space',
          children: ['!child:s', '!room1:s'],
        ),
        space('!child:s', name: 'Child Space'),
        room('!room1:s', name: 'Room One'),
      ];
      await tester.pumpWidget(sidebarOf(rooms));
      await tester.pump();

      expect(find.text('Child Space'), findsNothing);
      expect(find.text('Room One'), findsNothing);

      await tester.tap(
        find.byKey(SpacesSidebarKeys.toggle('!parent:s')),
      );
      await tester.pump();

      expect(find.text('Child Space'), findsOneWidget);
      expect(find.text('Room One'), findsOneWidget);
    });

    testWidgets(
      'a sub-space can itself be expanded to reveal ITS children (2 levels deep)',
      (tester) async {
        final rooms = [
          space('!parent:s', name: 'Parent Space', children: ['!child:s']),
          space('!child:s', name: 'Child Space', children: ['!grandchild:s']),
          room('!grandchild:s', name: 'Grandchild Room'),
        ];
        await tester.pumpWidget(sidebarOf(rooms));
        await tester.pump();

        await tester.tap(
          find.byKey(SpacesSidebarKeys.toggle('!parent:s')),
        );
        await tester.pump();
        expect(find.text('Child Space'), findsOneWidget);
        expect(find.text('Grandchild Room'), findsNothing);

        await tester.tap(
          find.byKey(SpacesSidebarKeys.toggle('!child:s')),
        );
        await tester.pump();
        expect(find.text('Grandchild Room'), findsOneWidget);
      },
    );

    // covers: REQ-ROOM-036 (depth clause)
    testWidgets('renders correctly 4 levels deep, not just the original 2 '
        '(REQ-ROOM-036: `_buildNode` recurses with no depth cap in code, but '
        'was only ever exercised to 2 levels before this)', (tester) async {
      final rooms = [
        space('!l1:s', name: 'Level 1', children: ['!l2:s']),
        space('!l2:s', name: 'Level 2', children: ['!l3:s']),
        space('!l3:s', name: 'Level 3', children: ['!l4:s']),
        space('!l4:s', name: 'Level 4', children: ['!leafroom:s']),
        room('!leafroom:s', name: 'Leaf Room'),
      ];
      await tester.pumpWidget(sidebarOf(rooms));
      await tester.pump();

      for (final id in ['!l1:s', '!l2:s', '!l3:s', '!l4:s']) {
        await tester.tap(find.byKey(SpacesSidebarKeys.toggle(id)));
        await tester.pump();
      }

      // Every level actually rendered on the way down, and the leaf room 4
      // levels below the root is reachable and visible.
      expect(find.text('Level 2'), findsOneWidget);
      expect(find.text('Level 3'), findsOneWidget);
      expect(find.text('Level 4'), findsOneWidget);
      expect(find.text('Leaf Room'), findsOneWidget);

      // Indentation actually increases monotonically with depth (not just
      // "present somewhere") — each level's row starts further right than
      // its parent's, via the same Padding(EdgeInsets.fromLTRB(8 + depth*16,
      // ...)) this widget already uses.
      double leftOf(String text) => tester.getTopLeft(find.text(text)).dx;
      final l1Left = leftOf('Level 1');
      final l2Left = leftOf('Level 2');
      final l3Left = leftOf('Level 3');
      final l4Left = leftOf('Level 4');
      final leafLeft = leftOf('Leaf Room');
      expect(l2Left, greaterThan(l1Left));
      expect(l3Left, greaterThan(l2Left));
      expect(l4Left, greaterThan(l3Left));
      expect(leafLeft, greaterThan(l4Left));
    });

    testWidgets('a row and its toggle are two tappable semantics nodes', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(
        sidebarOf([
          space('!parent:s', name: 'Parent Space', children: ['!room1:s']),
          room('!room1:s', name: 'Room One'),
        ]),
      );
      await tester.pump();

      SemanticsNode node(String identifier) => tester.getSemantics(
        find.bySemanticsIdentifier(identifier),
      );
      final row = node(SpacesSidebarIds.row);
      final toggle = node(SpacesSidebarIds.toggle);
      expect(row.id, isNot(toggle.id));
      expect(
        toggle.getSemanticsData().hasAction(SemanticsAction.tap),
        isTrue,
      );
      var rowTaps = 0;
      void count(SemanticsNode n) {
        if (n.id == toggle.id) return;
        if (n.getSemanticsData().hasAction(SemanticsAction.tap)) rowTaps++;
        n.visitChildren((child) {
          count(child);
          return true;
        });
      }

      count(row);
      expect(rowTaps, 1);
      handle.dispose();
    });

    testWidgets('collapsing hides children again', (tester) async {
      final rooms = [
        space('!parent:s', name: 'Parent Space', children: ['!room1:s']),
        room('!room1:s', name: 'Room One'),
      ];
      await tester.pumpWidget(sidebarOf(rooms));
      await tester.pump();

      final toggle = find.byKey(
        SpacesSidebarKeys.toggle('!parent:s'),
      );
      await tester.tap(toggle);
      await tester.pump();
      expect(find.text('Room One'), findsOneWidget);

      await tester.tap(toggle);
      await tester.pump();
      expect(find.text('Room One'), findsNothing);
    });

    testWidgets('a childless space has no expand toggle', (tester) async {
      await tester.pumpWidget(
        sidebarOf([space('!lonely:s', name: 'Lonely Space')]),
      );
      await tester.pump();

      expect(
        find.byKey(SpacesSidebarKeys.toggle('!lonely:s')),
        findsNothing,
      );
    });
  });

  group('BCSpacesSidebar: navigation wiring reuses existing routes', () {
    testWidgets('tapping a room row navigates to /bc/rooms/:roomid', (
      tester,
    ) async {
      String? navigatedRoomId;
      final rooms = [
        space('!parent:s', name: 'Parent Space', children: ['!room1:s']),
        room('!room1:s', name: 'Room One'),
      ];
      await tester.pumpWidget(
        sidebarOf(
          rooms,
          onNav: {
            'room': (state) => navigatedRoomId = state.pathParameters['roomid'],
          },
        ),
      );
      await tester.pump();

      await tester.tap(
        find.byKey(SpacesSidebarKeys.toggle('!parent:s')),
      );
      await tester.pump();
      await tester.tap(find.text('Room One'));
      await tester.pumpAndSettle();

      expect(navigatedRoomId, '!room1:s');
    });

    testWidgets(
      'tapping a space row navigates to /bc/spaces/:spaceid (not just expands it)',
      (tester) async {
        String? navigatedSpaceId;
        final rooms = [space('!parent:s', name: 'Parent Space')];
        await tester.pumpWidget(
          sidebarOf(
            rooms,
            onNav: {
              'space': (state) =>
                  navigatedSpaceId = state.pathParameters['spaceid'],
            },
          ),
        );
        await tester.pump();

        await tester.tap(find.text('Parent Space'));
        await tester.pumpAndSettle();

        expect(navigatedSpaceId, '!parent:s');
      },
    );
  });

  group('BCSpacesSidebar: REQ-ROOM-020 avatar/name layout', () {
    testWidgets(
      'a very long room name is truncated, never overlapping the avatar '
      '(Expanded slot + maxLines:1 + ellipsis, same guard as chat_list_item.dart)',
      (tester) async {
        final longName = 'A' * 200;
        await tester.pumpWidget(
          sidebarOf([
            space('!parent:s', name: 'Parent Space', children: ['!room1:s']),
            room('!room1:s', name: longName),
          ]),
        );
        await tester.pump();
        await tester.tap(
          find.byKey(SpacesSidebarKeys.toggle('!parent:s')),
        );
        await tester.pump();

        final textWidget = tester.widget<Text>(find.text(longName));
        expect(textWidget.maxLines, 1);
        expect(textWidget.overflow, TextOverflow.ellipsis);
        // The name sits inside an Expanded slot (its own row-level Expanded,
        // nested inside the sidebar's outer Expanded ListView area — hence
        // "at least one", not "exactly one"), not stacked on the avatar.
        expect(
          find.ancestor(
            of: find.text(longName),
            matching: find.byType(Expanded),
          ),
          findsAtLeastNWidgets(1),
        );
      },
    );
  });

  // covers: REQ-ROOM-007
  group('BCSpacesSidebar: unread aggregation (REQ-ROOM-007)', () {
    testWidgets(
      'a space badge reflects its own count plus its children\'s, even collapsed',
      (tester) async {
        final rooms = [
          space(
            '!parent:s',
            name: 'Parent Space',
            children: ['!room1:s'],
            notificationCount: 2,
          ),
          room('!room1:s', name: 'Room One', notificationCount: 5),
        ];
        await tester.pumpWidget(sidebarOf(rooms));
        await tester.pump();

        // Collapsed — the child row isn't rendered, but the space's own
        // badge already includes its count (2 + 5 = 7).
        expect(find.text('7'), findsOneWidget);
      },
    );
  });

  // covers: REQ-ROOM-036 (ordering clause)
  group(
    'BCSpacesSidebar: respects admin-set m.space.child order (REQ-ROOM-036)',
    () {
      // Real out-of-sync-order fixture: [BCRoom.spaceChildren] (the plain
      // synced id list `_buildNode` used to render directly, unordered) lists
      // Zebra before Apple before Mango — but the space admin set a real
      // `order` field putting Mango first, Apple second, Zebra last. Only
      // once `childOrderFetcher` (the same `barechat_get_space_children` call
      // space_browser.dart already makes) resolves should the tree reorder to
      // match the admin's `order`, not the arbitrary sync order.
      testWidgets(
        'reorders children to the admin-set order once the fetch resolves, '
        'not the arbitrary sync order they came in',
        (tester) async {
          final rooms = [
            space(
              '!parent:s',
              name: 'Parent Space',
              children: ['!zebra:s', '!apple:s', '!mango:s'],
            ),
            room('!zebra:s', name: 'Zebra Room'),
            room('!apple:s', name: 'Apple Room'),
            room('!mango:s', name: 'Mango Room'),
          ];
          await tester.pumpWidget(
            sidebarOf(
              rooms,
              childOrderFetcher: (spaceId) async {
                expect(spaceId, '!parent:s');
                return const [
                  BCSpaceChild(roomId: '!mango:s', order: '0'),
                  BCSpaceChild(roomId: '!apple:s', order: '1'),
                  BCSpaceChild(roomId: '!zebra:s', order: '2'),
                ];
              },
            ),
          );
          await tester.pump();

          await tester.tap(
            find.byKey(SpacesSidebarKeys.toggle('!parent:s')),
          );
          // One pump runs the tap's setState (expand) and starts the fetch;
          // the fetch's own `await` needs a further pump to flush the
          // microtask that delivers its result and `setState`s again.
          await tester.pump();
          await tester.pump();

          double topOf(String text) => tester.getTopLeft(find.text(text)).dy;
          final mangoTop = topOf('Mango Room');
          final appleTop = topOf('Apple Room');
          final zebraTop = topOf('Zebra Room');
          expect(
            mangoTop,
            lessThan(appleTop),
            reason:
                'admin order puts Mango before Apple, opposite of sync order',
          );
          expect(
            appleTop,
            lessThan(zebraTop),
            reason:
                'admin order puts Apple before Zebra, opposite of sync order',
          );
        },
      );

      testWidgets(
        'before the fetch resolves, falls back to the plain sync order '
        '(never blocks the tree from rendering)',
        (tester) async {
          final rooms = [
            space(
              '!parent:s',
              name: 'Parent Space',
              children: ['!zebra:s', '!apple:s'],
            ),
            room('!zebra:s', name: 'Zebra Room'),
            room('!apple:s', name: 'Apple Room'),
          ];
          final fetchStarted = Completer<void>();
          await tester.pumpWidget(
            sidebarOf(
              rooms,
              childOrderFetcher: (spaceId) {
                fetchStarted.complete();
                return Completer<List<BCSpaceChild>>().future; // never resolves
              },
            ),
          );
          await tester.pump();

          await tester.tap(
            find.byKey(SpacesSidebarKeys.toggle('!parent:s')),
          );
          await tester.pump();
          expect(fetchStarted.isCompleted, isTrue);

          // Sync order (Zebra, then Apple) unchanged — no crash/hang waiting on
          // a fetch that never comes back.
          expect(
            tester.getTopLeft(find.text('Zebra Room')).dy,
            lessThan(tester.getTopLeft(find.text('Apple Room')).dy),
          );
        },
      );

      testWidgets(
        'a failed order fetch is swallowed, keeping the sync-order fallback',
        (tester) async {
          final rooms = [
            space(
              '!parent:s',
              name: 'Parent Space',
              children: ['!zebra:s', '!apple:s'],
            ),
            room('!zebra:s', name: 'Zebra Room'),
            room('!apple:s', name: 'Apple Room'),
          ];
          await tester.pumpWidget(
            sidebarOf(
              rooms,
              childOrderFetcher: (spaceId) async => throw Exception('offline'),
            ),
          );
          await tester.pump();

          await tester.tap(
            find.byKey(SpacesSidebarKeys.toggle('!parent:s')),
          );
          await tester.pump();
          await tester.pump();

          // Still rendered (no crash propagated from the failed fetch), still
          // in sync order.
          expect(find.text('Zebra Room'), findsOneWidget);
          expect(find.text('Apple Room'), findsOneWidget);
        },
      );

      testWidgets(
        'a child present locally but missing from a partial order response '
        'still renders, appended after the known-order ones',
        (tester) async {
          final rooms = [
            space(
              '!parent:s',
              name: 'Parent Space',
              children: ['!zebra:s', '!apple:s', '!newroom:s'],
            ),
            room('!zebra:s', name: 'Zebra Room'),
            room('!apple:s', name: 'Apple Room'),
            room('!newroom:s', name: 'Brand New Room'),
          ];
          await tester.pumpWidget(
            sidebarOf(
              rooms,
              // The fetch raced a very recently-added child: it only knows about
              // the original two.
              childOrderFetcher: (spaceId) async => const [
                BCSpaceChild(roomId: '!apple:s', order: '0'),
                BCSpaceChild(roomId: '!zebra:s', order: '1'),
              ],
            ),
          );
          await tester.pump();

          await tester.tap(
            find.byKey(SpacesSidebarKeys.toggle('!parent:s')),
          );
          await tester.pump();
          await tester.pump();

          // Known order applied (Apple before Zebra, reversing sync order)...
          expect(
            tester.getTopLeft(find.text('Apple Room')).dy,
            lessThan(tester.getTopLeft(find.text('Zebra Room')).dy),
          );
          // ...and the one missing from the fetch response still shows up,
          // rather than silently disappearing from the tree.
          expect(find.text('Brand New Room'), findsOneWidget);
        },
      );
    },
  );

  group('BCSpacesSidebar: cycle safety', () {
    testWidgets(
      'a space listing itself as its own child does not hang or crash '
      '(known v1 edge case: spaceChildRoomIds — reused as-is from room_store.dart '
      '— treats a self-reference as "already has a dedicated entry point", so a '
      'space that only ever lists itself has no top-level entry to expand from; '
      'a real client never creates this via SpaceUseCase.addChild\'s own '
      'spaceId==childRoomId guard, so this only matters for a malformed/'
      'adversarial hierarchy, not normal use — documented, not silently '
      'special-cased away)',
      (tester) async {
        final rooms = [
          space('!loopy:s', name: 'Loopy Space', children: ['!loopy:s']),
        ];
        await tester.pumpWidget(sidebarOf(rooms));
        await tester.pump();

        // Renders fine — no hang, no crash, no duplicate/infinite rows — it
        // just has no reachable root entry to expand from, same as the
        // mutual-cycle case below.
        expect(find.text('No spaces yet'), findsOneWidget);
        expect(find.text('Loopy Space'), findsNothing);
      },
    );

    testWidgets(
      'a mutual two-space cycle (A child B, B child A) does not hang or crash',
      (tester) async {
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
      },
    );
  });

  group('BCSpacesRailShell', () {
    setUp(() async {
      await AppState().setBool(SettingKeys.spacesSidebar, false);
      // AppState() is a process-wide singleton whose in-memory `_doubles`
      // cache isn't reset by `SharedPreferences.setMockInitialValues` alone
      // — reset the resize target explicitly so each test starts from a
      // known width regardless of what an earlier test in this file left it
      // at (same precaution as adaptive_chat_shell_test.dart's own setUp).
      await AppState().setDouble(
        SettingKeys.spacesSidebarWidth,
        BCSpacesRailShell.defaultRailWidth,
      );
    });

    Future<void> pump(
      WidgetTester tester, {
      required bool enabled,
      required Size size,
    }) async {
      await AppState().setBool(SettingKeys.spacesSidebar, enabled);
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          home: BCSpacesRailShell(
            child: Container(key: const Key('chat-content')),
            // The real rail is BCSpacesSidebar, which needs a live backend
            // this sandbox doesn't have — see BCSpacesRailShell's `rail` DI
            // seam (same shape as AdaptiveChatShell's own `sidebar` param).
            rail: Container(key: const Key('rail-content')),
          ),
        ),
      );
      await tester.pump();
    }

    testWidgets('setting off + wide screen: renders child unchanged, no rail', (
      tester,
    ) async {
      await pump(tester, enabled: false, size: const Size(1600, 900));

      expect(find.byKey(const Key('chat-content')), findsOneWidget);
      expect(find.byKey(const Key('rail-content')), findsNothing);
    });

    testWidgets(
      'setting on + narrow screen: renders child unchanged, no rail',
      (tester) async {
        await pump(tester, enabled: true, size: const Size(900, 900));

        expect(find.byKey(const Key('chat-content')), findsOneWidget);
        expect(find.byKey(const Key('rail-content')), findsNothing);
      },
    );

    testWidgets(
      'setting on + wide screen (>= wideBreakpoint): shows the rail alongside the child',
      (tester) async {
        await pump(tester, enabled: true, size: const Size(1600, 900));

        expect(find.byKey(const Key('chat-content')), findsOneWidget);
        expect(find.byKey(const Key('rail-content')), findsOneWidget);
        expect(
          tester.getSize(find.byKey(const Key('rail-content'))).width,
          BCSpacesRailShell.defaultRailWidth,
        );
      },
    );

    testWidgets('exactly at the breakpoint counts as wide', (tester) async {
      await pump(
        tester,
        enabled: true,
        size: Size(BCSpacesRailShell.wideBreakpoint, 900),
      );

      expect(find.byKey(const Key('rail-content')), findsOneWidget);
    });

    testWidgets('just under the breakpoint falls back to unchanged child', (
      tester,
    ) async {
      await pump(
        tester,
        enabled: true,
        size: Size(BCSpacesRailShell.wideBreakpoint - 1, 900),
      );

      expect(find.byKey(const Key('rail-content')), findsNothing);
    });

    // REQ-ROOM-036: the divider is itself a drag handle, mirroring
    // AdaptiveChatShell/REQ-THEME-006's own resize mechanism for the
    // room-list sidebar.
    // covers: REQ-ROOM-036 (resize clause)
    group('drag-resize (REQ-ROOM-036)', () {
      testWidgets(
        'defaults to the persisted/default spacesSidebarWidth (220px)',
        (tester) async {
          await pump(tester, enabled: true, size: const Size(1600, 900));
          expect(
            tester.getSize(find.byKey(const Key('rail-content'))).width,
            220,
          );
        },
      );

      testWidgets(
        'dragging the divider right widens the rail live, and the '
        'chosen width persists to AppState.spacesSidebarWidth once the drag ends',
        (tester) async {
          await pump(tester, enabled: true, size: const Size(1600, 900));

          await tester.drag(
            find.byKey(const Key('spaces-rail-resize-handle')),
            const Offset(50, 0),
          );
          await tester.pump();

          expect(
            tester.getSize(find.byKey(const Key('rail-content'))).width,
            270,
          );
          // Persisted (not just a live drag value that would snap back on a
          // fresh mount) — verified via the real AppState().doubleOf, the
          // same getter BCSpacesRailShell itself reads.
          expect(AppState().doubleOf(SettingKeys.spacesSidebarWidth), 270);
        },
      );

      testWidgets('dragging left narrows the rail', (tester) async {
        await pump(tester, enabled: true, size: const Size(1600, 900));

        await tester.drag(
          find.byKey(const Key('spaces-rail-resize-handle')),
          const Offset(-40, 0),
        );
        await tester.pump();

        expect(
          tester.getSize(find.byKey(const Key('rail-content'))).width,
          180,
        );
        expect(AppState().doubleOf(SettingKeys.spacesSidebarWidth), 180);
      });

      testWidgets('cannot be dragged narrower than minRailWidth', (
        tester,
      ) async {
        await pump(tester, enabled: true, size: const Size(1600, 900));

        await tester.drag(
          find.byKey(const Key('spaces-rail-resize-handle')),
          const Offset(-500, 0),
        );
        await tester.pump();

        expect(
          tester.getSize(find.byKey(const Key('rail-content'))).width,
          BCSpacesRailShell.minRailWidth,
        );
      });

      testWidgets('cannot be dragged wider than maxRailWidth', (tester) async {
        await pump(tester, enabled: true, size: const Size(1600, 900));

        await tester.drag(
          find.byKey(const Key('spaces-rail-resize-handle')),
          const Offset(500, 0),
        );
        await tester.pump();

        expect(
          tester.getSize(find.byKey(const Key('rail-content'))).width,
          BCSpacesRailShell.maxRailWidth,
        );
      });

      testWidgets('a fresh BCSpacesRailShell reflects a previously-persisted '
          'spacesSidebarWidth on the very first frame (survives "restart")', (
        tester,
      ) async {
        await AppState().setDouble(SettingKeys.spacesSidebarWidth, 280);
        await pump(tester, enabled: true, size: const Size(1600, 900));

        expect(
          tester.getSize(find.byKey(const Key('rail-content'))).width,
          280,
        );
      });
    });

    // REQ-ROOM-036 (verify clause: "the sidebar can be resized or collapsed
    // to icons-only" — see BCSpacesRailShell's own doc comment for why this
    // follows AdaptiveChatShell's real precedent, a full hide, rather than
    // inventing an icons-only mode nothing else in this app has).
    // covers: REQ-ROOM-036 (collapse clause)
    group('in-context collapse affordance (REQ-ROOM-036)', () {
      testWidgets(
        'tapping it turns off the persisted spacesSidebar setting, hiding the rail',
        (tester) async {
          await pump(tester, enabled: true, size: const Size(1600, 900));
          expect(find.byKey(const Key('rail-content')), findsOneWidget);

          await tester.tap(
            find.byKey(const Key('spaces-rail-collapse-button')),
          );
          await tester.pump();

          expect(find.byKey(const Key('rail-content')), findsNothing);
          expect(find.byKey(const Key('chat-content')), findsOneWidget);
          expect(AppState().boolOf(SettingKeys.spacesSidebar), isFalse);
        },
      );

      testWidgets('meets the 48x48 minimum touch target size', (tester) async {
        await pump(tester, enabled: true, size: const Size(1600, 900));

        final size = tester.getSize(
          find.byKey(const Key('spaces-rail-collapse-button')),
        );
        expect(size.width, greaterThanOrEqualTo(48));
        expect(size.height, greaterThanOrEqualTo(48));
      });
    });
  });
}
