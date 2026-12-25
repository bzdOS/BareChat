// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-ROOM-012: "Type @ in message to trigger mention autocomplete; verify
// suggestions show whether item is a room or space." Before this fix,
// `_loadMentions` (chat_view.dart) only ever suggested the literal `@room`
// token and joined-room *members* — it never queried or suggested rooms or
// spaces at all, so there was nothing in the list to visually distinguish.
//
// The fix has three pieces, all in chat_view.dart:
//   1. `buildMentionSuggestions` — a pure function (like this file's
//      pre-existing `resolveSlashCommandTarget`/`lennyText`) that now also
//      matches the user's joined rooms/spaces (`BareChatBackend.rooms`)
//      against the typed text, alongside the pre-existing `@room`/member
//      matching, each tagged with a `MentionSuggestionKind`.
//   2. `applyMentionSuggestion` — the pure text/cursor splicing logic behind
//      `_acceptSuggestion`. A person/`@room` suggestion still inserts literal
//      `@name` text as before; a room/space suggestion instead inserts a
//      real matrix.to permalink (`permalinkFor`, message_bubble.dart — the
//      same convention already used for room links everywhere else in this
//      app), since a room/space has no MXID to write after an `@`.
//   3. The suggestion list's ListTile now shows a kind-specific leading icon
//      and a trailing "Person"/"Room"/"Space"/"Everyone" pill (mirroring
//      chat_list_item.dart's/chat_view.dart's own pre-existing "Space" pill
//      styling), plus a subtitle with the room/space's alias/id.
//
// `buildMentionSuggestions`/`applyMentionSuggestion` are plain top-level
// functions, so they're tested directly with no backend or widget needed.
// The actual suggestion-list rendering lives on `BCChatViewController`,
// which (like every other BCChatView-dependent test in this suite, e.g.
// chat_view_space_badge_test.dart) needs a real logged-in backend to pump
// directly — so the widget-tree assertions below reproduce that exact
// ListTile verbatim, driven by the real `MentionSuggestion`/
// `buildMentionSuggestions`/`applyMentionSuggestion` production logic
// rather than by hand-built fixtures, so a regression in the real logic
// would still show up here.
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/barechat/ui/widgets/message_bubble.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'support/glyph_finder.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';

// Verbatim reproduction of the ListTile chat_view.dart's suggestion list
// renders per `MentionSuggestion` (`_mentionKindIcon`/`_mentionKindPill`
// inlined directly rather than via a private-method call, since those live
// on `BCChatViewController`, which needs a live backend to construct).
BCGlyph _mentionKindIcon(MentionSuggestionKind kind) {
  switch (kind) {
    case MentionSuggestionKind.everyone:
      return BCIcons.at;
    case MentionSuggestionKind.person:
      return BCIcons.user;
    case MentionSuggestionKind.room:
      return BCIcons.chat;
    case MentionSuggestionKind.space:
      return BCIcons.fleet;
  }
}

Widget _mentionKindPill(ThemeData theme, MentionSuggestionKind kind) {
  final label = switch (kind) {
    MentionSuggestionKind.everyone => 'Everyone',
    MentionSuggestionKind.person => 'Person',
    MentionSuggestionKind.room => 'Room',
    MentionSuggestionKind.space => 'Space',
  };
  return Container(
    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
    decoration: BoxDecoration(
      color: theme.colorScheme.surfaceContainerHigh,
      borderRadius: BorderRadius.circular(8),
    ),
    child: Text(
      label,
      style: TextStyle(fontSize: 10, color: theme.colorScheme.onSurfaceVariant),
    ),
  );
}

Widget _suggestionTile(
  BuildContext context,
  MentionSuggestion m, {
  VoidCallback? onTap,
}) {
  final theme = Theme.of(context);
  return ListTile(
    dense: true,
    leading: BCIcon(_mentionKindIcon(m.kind), size: 20),
    title: Text(m.label, overflow: TextOverflow.ellipsis),
    subtitle: m.sublabel != null
        ? Text(
            m.sublabel!,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 11),
          )
        : null,
    trailing: _mentionKindPill(theme, m.kind),
    onTap: onTap,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // covers: REQ-ROOM-012
  group('buildMentionSuggestions (REQ-ROOM-012)', () {
    test(
      'matches a member by userId, a room and a space by name, all in one list, each tagged with its kind',
      () {
        final members = [BCUser('@greg:example.org', displayName: 'Greg')];
        final rooms = [
          BCRoom('!games:example.org', name: 'Games'),
          BCRoom(
            '!guild:example.org',
            name: 'Guild HQ',
            isSpace: true,
            canonicalAlias: '#guild:example.org',
          ),
        ];

        final results = buildMentionSuggestions(
          'g',
          members: members,
          rooms: rooms,
        );

        expect(results, hasLength(3));
        expect(results[0].kind, MentionSuggestionKind.person);
        expect(results[0].label, 'Greg');
        expect(results[1].kind, MentionSuggestionKind.room);
        expect(results[1].label, 'Games');
        expect(results[1].roomId, '!games:example.org');
        expect(results[2].kind, MentionSuggestionKind.space);
        expect(results[2].label, 'Guild HQ');
        expect(results[2].sublabel, '#guild:example.org');
      },
    );

    test(
      'a room/space with no name falls back to its canonical alias, then its id',
      () {
        final rooms = [
          BCRoom('!aliased:example.org', canonicalAlias: '#lobby:example.org'),
          BCRoom('!bare:example.org'),
        ];
        final results = buildMentionSuggestions(
          'l',
          members: [],
          rooms: [rooms[0]],
        );
        expect(results.single.label, '#lobby:example.org');

        final bareResults = buildMentionSuggestions(
          'bare',
          members: [],
          rooms: [rooms[1]],
        );
        expect(bareResults.single.label, '!bare:example.org');
      },
    );

    test(
      'the literal @room suggestion still appears when no room/space name happens to match',
      () {
        final results = buildMentionSuggestions('ro', members: [], rooms: []);
        expect(results, hasLength(1));
        expect(results.single.kind, MentionSuggestionKind.everyone);
        expect(results.single.label, '@room');
      },
    );

    test('a non-matching room/space is not suggested', () {
      final rooms = [BCRoom('!random:example.org', name: 'Random')];
      expect(
        buildMentionSuggestions('zzz', members: [], rooms: rooms),
        isEmpty,
      );
    });

    test(
      'caps room/space matches at 5, same as the pre-existing member cap',
      () {
        final rooms = List.generate(
          7,
          (i) => BCRoom('!x$i:example.org', name: 'Xroom $i'),
        );
        final results = buildMentionSuggestions(
          'xroom',
          members: [],
          rooms: rooms,
        );
        expect(results, hasLength(5));
        expect(
          results.every((r) => r.kind == MentionSuggestionKind.room),
          isTrue,
        );
      },
    );
  });

  // covers: REQ-ROOM-012
  group('applyMentionSuggestion (REQ-ROOM-012)', () {
    test(
      'accepting a person suggestion still inserts "@name " exactly as before',
      () {
        final result = applyMentionSuggestion(
          const MentionSuggestion.person('Alice'),
          text: 'hey @al',
          cursorOffset: 7,
        );
        expect(result, isNotNull);
        expect(result!.text, 'hey @Alice ');
        expect(result.cursorOffset, result.text.length);
      },
    );

    test(
      'accepting a room suggestion inserts a matrix.to permalink, not a plain name',
      () {
        const roomId = '!room1:example.org';
        final result = applyMentionSuggestion(
          const MentionSuggestion.room(
            'General',
            roomId: roomId,
            sublabel: '#general:example.org',
          ),
          text: 'check out @gen',
          cursorOffset: 14,
        );
        expect(result, isNotNull);
        expect(result!.text, 'check out ${permalinkFor(roomId)} ');
        expect(
          result.text,
          isNot(contains('@')),
          reason: 'no leftover literal @ before the link',
        );
      },
    );

    test('accepting a space suggestion also inserts a matrix.to permalink', () {
      const spaceId = '!space1:example.org';
      final result = applyMentionSuggestion(
        const MentionSuggestion.space('Guild HQ', roomId: spaceId),
        text: '@guild',
        cursorOffset: 6,
      );
      expect(result, isNotNull);
      expect(result!.text, '${permalinkFor(spaceId)} ');
    });

    test(
      'text typed after the cursor is preserved when a room suggestion is accepted mid-message',
      () {
        const roomId = '!room1:example.org';
        final result = applyMentionSuggestion(
          const MentionSuggestion.room('General', roomId: roomId),
          text: 'look at @gen and reply',
          cursorOffset: 12, // right after "@gen", before " and reply"
        );
        expect(result, isNotNull);
        // A trailing space is always inserted after the link (same
        // pre-existing convention `@name` person-mention acceptance already
        // uses), so the untouched " and reply" after it means the words end
        // up two spaces apart rather than one — same as accepting a person
        // suggestion mid-message already behaves, not a new quirk.
        expect(result!.text, 'look at ${permalinkFor(roomId)}  and reply');
      },
    );

    test(
      'returns null when there is no @ before the cursor (defensive no-op)',
      () {
        final result = applyMentionSuggestion(
          const MentionSuggestion.person('Alice'),
          text: 'no at symbol here',
          cursorOffset: 5,
        );
        expect(result, isNull);
      },
    );
  });

  // covers: REQ-ROOM-012
  group('mention suggestion list widget (REQ-ROOM-012)', () {
    testWidgets(
      'a person, a room, and a space suggestion are each visually distinguishable',
      (tester) async {
        final results = buildMentionSuggestions(
          'gen',
          members: [BCUser('@genbot:example.org', displayName: 'General Bot')],
          rooms: [
            BCRoom(
              '!room1:example.org',
              name: 'General',
              canonicalAlias: '#general:example.org',
            ),
            BCRoom(
              '!space1:example.org',
              name: 'General HQ',
              canonicalAlias: '#generalhq:example.org',
              isSpace: true,
            ),
          ],
        );
        expect(
          results,
          hasLength(3),
          reason:
              'sanity check on the fixture before asserting on the widget tree',
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => ListView(
                  children: [
                    for (final m in results) _suggestionTile(context, m),
                  ],
                ),
              ),
            ),
          ),
        );

        // Labels: one of each kind is present.
        expect(find.text('General Bot'), findsOneWidget);
        expect(find.text('General'), findsOneWidget);
        expect(find.text('General HQ'), findsOneWidget);

        // Kind pills: exactly one "Person", one "Room", one "Space" — the
        // requirement's own ask, that a suggestion visibly shows whether it's
        // a room, a space, or (for free) a person.
        expect(find.text('Person'), findsOneWidget);
        expect(find.text('Room'), findsOneWidget);
        expect(find.text('Space'), findsOneWidget);

        // Icons: distinct per kind.
        expect(findGlyph(BCIcons.user), findsOneWidget);
        expect(findGlyph(BCIcons.chat), findsOneWidget);
        expect(findGlyph(BCIcons.fleet), findsOneWidget);

        // Room/space subtitles (their alias) are shown; a person has none.
        expect(find.text('#general:example.org'), findsOneWidget);
        expect(find.text('#generalhq:example.org'), findsOneWidget);

        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'tapping a room suggestion inserts a matrix.to permalink into the composer',
      (tester) async {
        const roomId = '!room1:example.org';
        final controller = TextEditingController(text: 'check out @gen');
        controller.selection = TextSelection.collapsed(
          offset: controller.text.length,
        );
        addTearDown(controller.dispose);
        const suggestion = MentionSuggestion.room(
          'General',
          roomId: roomId,
          sublabel: '#general:example.org',
        );

        void accept() {
          final result = applyMentionSuggestion(
            suggestion,
            text: controller.text,
            cursorOffset: controller.selection.baseOffset,
          );
          if (result != null) {
            controller.text = result.text;
            controller.selection = TextSelection.collapsed(
              offset: result.cursorOffset,
            );
          }
        }

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => Column(
                  children: [
                    TextField(controller: controller),
                    _suggestionTile(context, suggestion, onTap: accept),
                  ],
                ),
              ),
            ),
          ),
        );

        expect(find.text('General'), findsOneWidget);
        await tester.tap(find.text('General'));
        await tester.pump();

        expect(controller.text, 'check out ${permalinkFor(roomId)} ');
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'tapping a space suggestion inserts a matrix.to permalink, same as a room',
      (tester) async {
        const spaceId = '!space1:example.org';
        final controller = TextEditingController(text: '@guild');
        controller.selection = TextSelection.collapsed(
          offset: controller.text.length,
        );
        addTearDown(controller.dispose);
        const suggestion = MentionSuggestion.space('Guild HQ', roomId: spaceId);

        void accept() {
          final result = applyMentionSuggestion(
            suggestion,
            text: controller.text,
            cursorOffset: controller.selection.baseOffset,
          );
          if (result != null) {
            controller.text = result.text;
            controller.selection = TextSelection.collapsed(
              offset: result.cursorOffset,
            );
          }
        }

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => Column(
                  children: [
                    TextField(controller: controller),
                    _suggestionTile(context, suggestion, onTap: accept),
                  ],
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Guild HQ'));
        await tester.pump();

        expect(controller.text, '${permalinkFor(spaceId)} ');
        expect(tester.takeException(), isNull);
      },
    );
  });
}
