// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// Widget tests for BCChatListItem: the space unread-aggregation override
// (REQ-ROOM-007), the folder chip (REQ-ROOM-028), and — using the exact
// Tooltip(child: BCChatListItem(...)) composition chat_list.dart renders
// every row with — that scrolling a long list of tooltip-wrapped rows isn't
// blocked and rows stay tappable underneath (REQ-ROOM-021).

import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/generated/settings.g.dart';
import 'package:barechat/barechat/ui/widgets/chat_list_item.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/l10n/l10n_en.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart' show ChatlistIds, ChatlistKeys;
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'support/glyph_finder.dart';

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    // Ephemeral (no dbPath) init — enough for BCChatListItem's `_backend
    // .userId`/`.resolveMxc` calls to be safe (not logged in, but not
    // uninitialized either).
    await BareChatBackend().init();
  });

  Widget listOf(List<BCRoom> rooms, {required List<String> tapped}) {
    return MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      home: Scaffold(
        body: ListView.builder(
          itemCount: rooms.length,
          itemBuilder: (context, i) => Tooltip(
            message: 'Open chat',
            child: BCChatListItem(
              key: ValueKey(rooms[i].id),
              room: rooms[i],
              onTap: () => tapped.add(rooms[i].id),
            ),
          ),
        ),
      ),
    );
  }

  SemanticsNode _semanticsRoot(WidgetTester tester) =>
      tester.binding.pipelineOwner.semanticsOwner!.rootSemanticsNode!;

  SemanticsNode? _nodeById(SemanticsNode root, String id) {
    SemanticsNode? found;
    void walk(SemanticsNode n) {
      if (found != null) return;
      if (n.getSemanticsData().identifier == id) {
        found = n;
        return;
      }
      n.visitChildren((c) {
        walk(c);
        return true;
      });
    }
    walk(root);
    return found;
  }

  // covers: REQ-PLAT-025
  testWidgets('REQ-PLAT-025: room row semantics label is the room name and '
      'tap action is named (not folded into label)', (tester) async {
    final room = BCRoom('!r:server.org', name: 'My Room');
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: Scaffold(
          body: BCChatListItem(room: room, onTap: () {}),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final handle = tester.ensureSemantics();
    try {
      final root = _semanticsRoot(tester);
      final row = _nodeById(root, ChatlistIds.roomRow);
      expect(row, isNotNull, reason: 'room row semantics node must exist');
      final data = row!.getSemanticsData();
      expect(data.label, 'My Room');
      expect(data.label, isNot(contains('Open chat')));
      // The row must still expose a tap action (named via onTapHint in code).
      expect(data.hasAction(SemanticsAction.tap), isTrue);
      // No tooltip folded into the accessible node (Windows folds it into name).
      expect(data.tooltip, '');
    } finally {
      handle.dispose();
    }
  });

  // covers: UI-SNAPSHOTS row-semantics class — no unlabeled tap target and no
  // nested duplicate of the preview text. Both were flagged on the android
  // chat_list/chat_view/timeline snapshots (three screens, one widget).
  testWidgets('row has no unlabeled tap target and one preview text node', (
    tester,
  ) async {
    final room = BCRoom('!r:server.org', name: 'Room');
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: Scaffold(
          body: BCChatListItem(
            room: room,
            onTap: () {},
            onLongPress: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final handle = tester.ensureSemantics();
    try {
      final root = _semanticsRoot(tester);
      final row = _nodeById(root, ChatlistIds.roomRow);
      expect(row, isNotNull, reason: 'room row semantics node must exist');

      var unnamedActionable = 0;
      var previewLabels = 0;
      void walk(SemanticsNode n) {
        final d = n.getSemanticsData();
        final actionable = d.hasAction(SemanticsAction.tap) ||
            d.hasAction(SemanticsAction.longPress);
        if (actionable && d.label.isEmpty) unnamedActionable++;
        if (d.label == L10nEn().noMessagesYet) previewLabels++;
        n.visitChildren((c) {
          walk(c);
          return true;
        });
      }
      walk(row!);

      expect(unnamedActionable, 0,
          reason: 'an actionable node in the row carries no label');
      expect(previewLabels, 1,
          reason: 'the preview label must be on one node, not nested twice');
    } finally {
      handle.dispose();
    }
  });

  // Windows UIA/MSAA matches a chat-list row by the row button's EXACT
  // accessible name and reads the preview as a separate child node
  // (tool/windows/uia_reader.py room_row; the MSAA tree is encoded in
  // tool/windows/test_uia_lookups.py _row_world_msaa). The preview Semantics
  // must stay an explicit child boundary (container + explicitChildNodes,
  // with no duplicate label): without it the engine folds the hint/preview
  // into the row button name and the row is not found, which turned the
  // unread_before_restart close-check into a missed Back control. Nodes are
  // located by their schema identifier, never by the room/preview text.
  testWidgets('row preview is an explicit semantics boundary so the row '
      'button name stays exact', (tester) async {
    final room = BCRoom('!r:server.org', name: 'My Room');
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: Scaffold(
          body: BCChatListItem(
            room: room,
            onTap: () {},
            onLongPress: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final handle = tester.ensureSemantics();
    try {
      final root = _semanticsRoot(tester);
      final row = _nodeById(root, ChatlistIds.roomRow);
      final preview = _nodeById(root, ChatlistIds.roomPreview);
      expect(row, isNotNull, reason: 'room row semantics node must exist');
      expect(preview, isNotNull,
          reason: 'room preview semantics node must exist');
      expect(row!.getSemanticsData().label, 'My Room',
          reason: 'the row button name is the room name only; the preview '
              'and hints are separate nodes (Windows MSAA exact-name match)');

      var previewChildren = 0;
      preview!.visitChildren((child) {
        previewChildren++;
        return true;
      });
      expect(previewChildren, greaterThan(0),
          reason: 'the preview is an explicit child semantics boundary, so '
              'its text is not merged into the row button accessible name');
    } finally {
      handle.dispose();
    }
  });

  // The same exact-name contract with everything the row can show at once:
  // a last event (timestamp), an unread badge, and the muted icon. Each of
  // those texts used to merge into the row button name ("<room>\n<time>\n
  // <n> unread"), so room_row() found no row after the first message and the
  // Windows unread close-check/relaunch check failed on an already-closed
  // chat. The row Semantics must keep every child an explicit node.
  testWidgets('row button name stays the room name with time, unread badge '
      'and muted icon', (tester) async {
    final room = BCRoom(
      '!r:server.org',
      name: 'My Room',
      latestEvent: BCEvent('e1',
          senderId: '@b:server.org', body: 'hi', originServerTs: 1766155000000),
      latestEventTime: 1766155000000,
      notificationCount: 3,
      hasNewMessages: true,
    )..isMuted = true;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: Scaffold(
          body: BCChatListItem(
            room: room,
            onTap: () {},
            onLongPress: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final handle = tester.ensureSemantics();
    try {
      final row = _nodeById(_semanticsRoot(tester), ChatlistIds.roomRow);
      expect(row, isNotNull, reason: 'room row semantics node must exist');
      expect(row!.getSemanticsData().label, 'My Room',
          reason: 'the row button name is the room name only; time, badge '
              'and tooltips are separate nodes (Windows MSAA exact-name '
              'match in tool/windows/uia_reader.py room_row)');
    } finally {
      handle.dispose();
    }
  });

  // The invite row is the one row whose name also carries a state word: the
  // frozen Android acceptance scenario finds the Accept button of a wanted
  // room by reading the invite badge off the row button
  // (tool/android_scenario/scenario_lib.py invite_row_name). With
  // explicitChildNodes the badge text is its own node, so the row name must
  // carry it too; the first line stays the room name, which is the line
  // invite_row_name reads.
  testWidgets('invite row button name is the room plus the invite badge', (
    tester,
  ) async {
    final room = BCRoom(
      '!r:server.org',
      name: 'Invite Room',
      membership: BCMembership.invite,
    );
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: Scaffold(
          body: BCChatListItem(
            room: room,
            onTap: () {},
            onInviteInfo: () {},
            onAccept: () {},
            onDecline: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final handle = tester.ensureSemantics();
    try {
      final row = _nodeById(_semanticsRoot(tester), ChatlistIds.roomRow);
      expect(row, isNotNull, reason: 'room row semantics node must exist');
      final label = row!.getSemanticsData().label;
      final badge = L10nEn().chatListInviteBadge.toUpperCase();
      expect(label.split('\n').first, 'Invite Room',
          reason: 'the first line stays the room name: invite_row_name '
              'reads splitlines()[0] and compares it with the room');
      expect(label.toUpperCase(), contains(badge),
          reason: 'the invite badge rides on the row name; its own text node '
              'is a child the scenario does not read');
      expect(label, isNot(contains(L10nEn().noMessagesYet)),
          reason: 'the preview stays an explicit child, not merged in');
    } finally {
      handle.dispose();
    }
  });

  // covers: REQ-ROOM-021
  testWidgets('REQ-ROOM-021: scrolling a tooltip-wrapped list moves it, and '
      'rows underneath stay tappable', (tester) async {
    final rooms = List.generate(
      40,
      (i) => BCRoom('!r$i:server.org', name: 'Room $i'),
    );
    final tapped = <String>[];
    await tester.pumpWidget(listOf(rooms, tapped: tapped));
    await tester.pumpAndSettle();

    expect(find.text('Room 0'), findsOneWidget);
    expect(find.text('Room 39'), findsNothing);

    // Drag-scroll like a real touch/mouse gesture would.
    await tester.drag(find.byType(ListView), const Offset(0, -4000));
    await tester.pumpAndSettle();

    expect(find.text('Room 0'), findsNothing);
    expect(find.text('Room 39'), findsOneWidget);

    // The row is still tappable after scrolling past tooltip-wrapped rows.
    await tester.tap(find.text('Room 39'));
    await tester.pump();
    expect(tapped, contains('!r39:server.org'));
  });

  // no semantics node may be named ONLY by a tooltip. A room
  // with no last message (so no trailing date) used to expose an inner node
  // with the avatar tooltip, a tap action and no label.
  testWidgets('a room with no messages exposes no tooltip-only '
      'tappable semantics node', (tester) async {
    final handle = tester.ensureSemantics();
    final room = BCRoom('!empty:server.org', name: 'lnx-empty');
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: Scaffold(
          body: Tooltip(
            message: 'Open chat',
            child: BCChatListItem(room: room, onTap: () {}),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final offenders = <String>[];
    void walk(SemanticsNode n) {
      final data = n.getSemanticsData();
      if (data.tooltip.isNotEmpty &&
          data.label.isEmpty &&
          (data.hasAction(SemanticsAction.tap) ||
              data.hasAction(SemanticsAction.longPress))) {
        offenders.add('node ${n.id} tooltip="${data.tooltip}"');
      }
      n.visitChildren((c) {
        walk(c);
        return true;
      });
    }

    walk(tester.binding.pipelineOwner.semanticsOwner!.rootSemanticsNode!);
    expect(offenders, isEmpty);
    handle.dispose();
  });

  // covers: REQ-ROOM-007
  testWidgets('REQ-ROOM-007: notificationCountOverride replaces the room\'s '
      'own count for a space\'s aggregated unread badge', (tester) async {
    final space = BCRoom(
      '!space:server.org',
      name: 'My Space',
      isSpace: true,
      notificationCount: 2,
    );
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: Scaffold(
          body: BCChatListItem(
            room: space,
            onTap: () {},
            notificationCountOverride: 9,
            hasUnreadOverride: true,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // the badge at the right edge says it: the number, named for a reader
    expect(find.text('9'), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('^9 unread')), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('^2 unread')), findsNothing);
  });

  // covers: REQ-ROOM-028
  testWidgets('REQ-ROOM-028: folder chip renders the assigned folder name', (
    tester,
  ) async {
    final room = BCRoom('!r:server.org', name: 'Room');
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: Scaffold(
          body: BCChatListItem(room: room, onTap: () {}, folder: 'Work'),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Work'), findsOneWidget);
  });

  // covers: REQ-ROOM-028
  testWidgets('no folder chip when the room is not in one', (tester) async {
    final room = BCRoom('!r:server.org', name: 'Room');
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: Scaffold(
          body: BCChatListItem(room: room, onTap: () {}),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(findGlyph(BCIcons.fleet), findsNothing);
  });

  // covers: REQ-PLAT-025
  testWidgets('REQ-PLAT-025: an encrypted room\'s lock icon has a VoiceOver-'
      'readable Tooltip, not a bare icon', (tester) async {
    final room = BCRoom('!r:server.org', name: 'Room', isEncrypted: true);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: Scaffold(
          body: BCChatListItem(room: room, onTap: () {}),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // UX 242: one lock icon per row; it must carry the "Encrypted" tooltip
    // (the readable label for screen readers), not be a bare icon.
    final lockIcons = findGlyph(BCIcons.lock);
    expect(lockIcons, findsOneWidget);
    expect(
      find.ancestor(of: lockIcons, matching: find.byType(Tooltip)),
      findsOneWidget,
      reason: 'the lock icon should be wrapped in a Tooltip',
    );
    expect(find.byTooltip('Encrypted'), findsOneWidget);
  });

  // covers: REQ-PLAT-025
  testWidgets('an unencrypted room shows no lock icon at all', (tester) async {
    final room = BCRoom('!r:server.org', name: 'Room', isEncrypted: false);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: Scaffold(
          body: BCChatListItem(room: room, onTap: () {}),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(findGlyph(BCIcons.lock), findsNothing);
  });

  // covers: REQ-CHAT-004
  // covers: REQ-PLAT-025
  testWidgets('REQ-PLAT-025: the manually-marked-unread dot has a '
      'VoiceOver-readable Tooltip, not a bare colored circle', (tester) async {
    final room = BCRoom('!r:server.org', name: 'Room');
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: Scaffold(
          body: BCChatListItem(room: room, onTap: () {}, manuallyUnread: true),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byTooltip('Marked as unread'), findsOneWidget);
  });

  // covers: REQ-PLAT-025
  testWidgets('the manually-unread dot is absent (and so is its tooltip) '
      'when the room isn\'t marked unread', (tester) async {
    final room = BCRoom('!r:server.org', name: 'Room');
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: Scaffold(
          body: BCChatListItem(room: room, onTap: () {}, manuallyUnread: false),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byTooltip('Marked as unread'), findsNothing);
  });

  // REQ-FIND-005 (#57): "Tab moves focus between search results" for the
  // chat-list search — chat_list.dart tints the current Tab/Shift-Tab match
  // via this flag (there was no keyboard-navigable highlighted-index
  // concept here at all before). Verified at the BCChatListItem level
  // (real BCChatList needs a live backend — see chat_list_layout_lifecycle_
  // test.dart's documented constraint) via the exact AnimatedContainer
  // this widget now wraps itself in.
  // AnimatedContainer folds its `color:` constructor argument into
  // `decoration: BoxDecoration(color: color)` internally (see
  // implicit_animations.dart) rather than exposing a `color` getter of its
  // own, so these read `decoration` and cast it.
  Color? _tint(WidgetTester tester) {
    final decoration = tester
        .widget<AnimatedContainer>(
          find.byKey(ChatlistKeys.bcChatListItemHighlightContainer),
        )
        .decoration;
    return (decoration as BoxDecoration?)?.color;
  }

  // covers: REQ-FIND-005
  testWidgets(
    'keyboardHighlighted tints the tile; unset it and the tint is gone',
    (tester) async {
      final room = BCRoom('!r:server.org', name: 'Room');
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: Scaffold(
            body: BCChatListItem(
              room: room,
              onTap: () {},
              keyboardHighlighted: true,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(_tint(tester), isNotNull);

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: Scaffold(
            body: BCChatListItem(
              room: room,
              onTap: () {},
              keyboardHighlighted: false,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.pump(
        const Duration(milliseconds: 250),
      ); // let the AnimatedContainer settle
      expect(_tint(tester), isNull);
    },
  );

  // covers: REQ-FIND-005
  testWidgets('keyboardHighlighted defaults to false (no tint) when unset', (
    tester,
  ) async {
    final room = BCRoom('!r:server.org', name: 'Room');
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: Scaffold(
          body: BCChatListItem(room: room, onTap: () {}),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(_tint(tester), isNull);
  });

  // REQ-MISC-003 (FC #784, "Allow disabling user status segment in chat
  // list"): the direct-chat presence dot chat_list.dart now populates via
  // its own `_dmPresence` map (a live homeserver/session-dependent load
  // this StatelessWidget itself never does — it only renders whatever
  // [BCChatListItem.presence] the caller passes in, same "presence" shape
  // REQ-CHAT-060's message-bubble sender-avatar dot already renders).
  // covers: REQ-MISC-003
  group('REQ-MISC-003: direct-chat presence dot', () {
    setUp(() async {
      // showOnlineStatusInChatList defaults to true — reset explicitly so
      // an earlier test in this group setting it off doesn't leak.
      await AppState().setBool(SettingKeys.showOnlineStatusInChatList, true);
    });

    testWidgets(
      'shows an "Online" dot for a direct chat with online presence',
      (tester) async {
        final room = BCRoom(
          '!dm:server.org',
          name: 'Alice',
          isDirectChat: true,
        );
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            home: Scaffold(
              body: BCChatListItem(
                room: room,
                onTap: () {},
                presence: 'online',
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byTooltip('Online'), findsOneWidget);
      },
    );

    testWidgets(
      'shows an "Away" dot for unavailable presence, "Offline" for offline',
      (tester) async {
        final room = BCRoom(
          '!dm:server.org',
          name: 'Alice',
          isDirectChat: true,
        );
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            home: Scaffold(
              body: BCChatListItem(
                room: room,
                onTap: () {},
                presence: 'unavailable',
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byTooltip('Away'), findsOneWidget);

        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            home: Scaffold(
              body: BCChatListItem(
                room: room,
                onTap: () {},
                presence: 'offline',
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byTooltip('Offline'), findsOneWidget);
      },
    );

    testWidgets(
      'no dot when presence is null/unknown, even for a direct chat',
      (tester) async {
        final room = BCRoom(
          '!dm:server.org',
          name: 'Alice',
          isDirectChat: true,
        );
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            home: Scaffold(
              body: BCChatListItem(room: room, onTap: () {}),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byTooltip('Online'), findsNothing);
        expect(find.byTooltip('Away'), findsNothing);
        expect(find.byTooltip('Offline'), findsNothing);
      },
    );

    testWidgets('no dot for a GROUP room even if presence happens to be set '
        '(chat_list.dart never populates it for one, but the widget itself '
        'defensively re-checks room.isDirectChat too)', (tester) async {
      final room = BCRoom(
        '!group:server.org',
        name: 'Group',
        isDirectChat: false,
      );
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: Scaffold(
            body: BCChatListItem(room: room, onTap: () {}, presence: 'online'),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byTooltip('Online'), findsNothing);
    });

    testWidgets('no dot when "Show online status in chat list" is turned off, '
        'even with known online presence', (tester) async {
      await AppState().setBool(SettingKeys.showOnlineStatusInChatList, false);
      final room = BCRoom('!dm:server.org', name: 'Alice', isDirectChat: true);
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: Scaffold(
            body: BCChatListItem(room: room, onTap: () {}, presence: 'online'),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byTooltip('Online'), findsNothing);
    });
  });

  // An `m.call.invite` event carries no body and no msgtype, so the room-list
  // preview has nothing to show unless the widget names the event itself — and
  // a name written into the widget would read as English under a Russian
  // locale. The widget test below proves the row reads the l10n getter; the
  // Russian half lives in the ARB lint, because gen-l10n's deferred
  // loading (on in l10n.yaml) makes mounting a second locale say nothing
  // about the translation — see l10n_display_name_warning_ru_test.dart.
  testWidgets('a call event\'s preview comes from the l10n getter, not a '
      'literal written into the widget', (tester) async {
    final room = BCRoom(
      '!call:server.org',
      name: 'Room',
      latestEvent: BCEvent('\$call', eventType: 'm.call.invite'),
    );
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: Scaffold(
          body: BCChatListItem(room: room, onTap: () {}),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text(L10nEn().chatListCallInvitePreview), findsOneWidget);
  });
}
