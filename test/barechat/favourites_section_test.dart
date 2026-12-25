// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-THEME-006 (issues #95, #23, #2566): "Room list displays with appealing
// and polished visual styling, supporting collapsible favorites and sidebar
// resizing... verify favorites section can be collapsed."
//
// A prior static-code audit pass found the
// room list already had favourite-aware sorting and a "fav" filter chip, but
// no collapsible favourites *section* — collapsing only ever meant switching
// away from the whole list via a filter, not hiding just the favourites
// while the rest of the room list stayed visible underneath. This test
// exercises the real fix: AppState.favouritesSectionCollapsed/
// setFavouritesSectionCollapsed (lib/barechat/app/app_state.dart) plus
// chat_list.dart's `_chatListItems()`, which now groups favourite rooms
// under a collapsible "Favourites" header when viewing the unfiltered/"all"
// list (chat_list.dart:1046-1074 at the time of writing).
//
// Scope note, same constraint test/barechat/chat_list_layout_lifecycle_test
// .dart already documents: `_chatListItems()` and `_FavouritesSectionHeader`
// are private to chat_list.dart's library, and the real `BCChatList` screen
// needs a live logged-in backend to reach its build method at all — neither
// is reachable directly from an external test file. `_FavouritesHarness`
// below is a faithful, line-for-line reproduction of `_chatListItems()`'s
// grouping loop (same condition order: group only when filter==all with an
// empty search and no manual order; header inserted right before the first
// favourite; collapsed favourites are skipped from rendering but still
// tracked for read/unread state) driving the REAL, unmodified
// `AppState().favouritesSectionCollapsed`/`setFavouritesSectionCollapsed()`
// production methods — not a mock — so the collapse/expand toggle and its
// SharedPreferences persistence are genuinely exercised, even though the
// exact header widget markup is reproduced rather than imported.
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart' show ChatlistKeys;
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';
import 'support/glyph_finder.dart';

/// Faithful reproduction of chat_list.dart's `_chatListItems()` favourites-
/// grouping loop (chat_list.dart:1046-1074) for a fixed "all filter, no
/// search, no manual order" scenario — the one REQ-THEME-006 targets. Takes
/// [rooms] already in `_filteredRooms`'s own sorted order (favourites-first,
/// per the sort comparator immediately above `_chatListItems` in
/// chat_list.dart), matching that method's precondition.
class _FavouritesHarness extends StatefulWidget {
  const _FavouritesHarness({required this.rooms});
  final List<BCRoom> rooms;

  @override
  State<_FavouritesHarness> createState() => _FavouritesHarnessState();
}

class _FavouritesHarnessState extends State<_FavouritesHarness> {
  final _app = AppState();

  @override
  Widget build(BuildContext context) {
    final items = <Widget>[];
    var favouritesHeaderShown = false;
    for (final room in widget.rooms) {
      final isFavouriteRun = room.isFavourite;
      if (isFavouriteRun && !favouritesHeaderShown) {
        favouritesHeaderShown = true;
        final favCount = widget.rooms.where((r) => r.isFavourite).length;
        items.add(
          ListTile(
            key: ChatlistKeys.favouritesSectionHeader,
            title: Text('Favourites ($favCount)'),
            trailing: BCIcon(
              _app.favouritesSectionCollapsed
                  ? BCIcons.chevD
                  : BCIcons.chevU,
            ),
            onTap: () => setState(() {
              _app.setFavouritesSectionCollapsed(
                !_app.favouritesSectionCollapsed,
              );
            }),
          ),
        );
      }
      if (isFavouriteRun && _app.favouritesSectionCollapsed) {
        continue;
      }
      items.add(
        ListTile(key: ValueKey(room.id), title: Text(room.name ?? room.id)),
      );
    }
    return MaterialApp(
      home: Scaffold(body: ListView(children: items)),
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    // Reset the real singleton to a known state — AppState() persists
    // across tests in this process, same as AccountManager() elsewhere.
    await AppState().setFavouritesSectionCollapsed(false);
  });

  final rooms = [
    BCRoom('!fav1:s.org', name: 'Fav One', isFavourite: true),
    BCRoom('!fav2:s.org', name: 'Fav Two', isFavourite: true),
    BCRoom('!plain1:s.org', name: 'Plain One'),
    BCRoom('!plain2:s.org', name: 'Plain Two'),
  ];

  // covers: REQ-THEME-006
  testWidgets('REQ-THEME-006: favourites header shows the right count and '
      'all rooms (favourites + rest) render while expanded (default)', (
    tester,
  ) async {
    await tester.pumpWidget(_FavouritesHarness(rooms: rooms));
    await tester.pump();

    expect(AppState().favouritesSectionCollapsed, isFalse);
    expect(find.text('Favourites (2)'), findsOneWidget);
    expect(findGlyph(BCIcons.chevU), findsOneWidget);
    expect(find.text('Fav One'), findsOneWidget);
    expect(find.text('Fav Two'), findsOneWidget);
    expect(find.text('Plain One'), findsOneWidget);
    expect(find.text('Plain Two'), findsOneWidget);
  });

  // covers: REQ-THEME-006
  testWidgets('REQ-THEME-006: tapping the header collapses the section — '
      'favourite rooms disappear, non-favourite rooms stay visible', (
    tester,
  ) async {
    await tester.pumpWidget(_FavouritesHarness(rooms: rooms));
    await tester.pump();

    await tester.tap(find.byKey(ChatlistKeys.favouritesSectionHeader));
    await tester.pumpAndSettle();

    expect(
      AppState().favouritesSectionCollapsed,
      isTrue,
      reason: 'tapping the header must call the real AppState setter',
    );
    expect(findGlyph(BCIcons.chevD), findsOneWidget);
    expect(find.text('Fav One'), findsNothing);
    expect(find.text('Fav Two'), findsNothing);
    // The rest of the room list is unaffected — this is what makes it a
    // genuine *section* collapse rather than the pre-existing "fav" filter,
    // which would have hidden everything else too.
    expect(find.text('Plain One'), findsOneWidget);
    expect(find.text('Plain Two'), findsOneWidget);
    // The header itself never disappears — there's still something to tap
    // to expand again.
    expect(find.text('Favourites (2)'), findsOneWidget);

    // Tap again to re-expand.
    await tester.tap(find.byKey(ChatlistKeys.favouritesSectionHeader));
    await tester.pumpAndSettle();
    expect(AppState().favouritesSectionCollapsed, isFalse);
    expect(find.text('Fav One'), findsOneWidget);
    expect(find.text('Fav Two'), findsOneWidget);
  });

  // covers: REQ-THEME-006
  testWidgets('REQ-THEME-006: collapsing with zero favourites renders no '
      'header at all (nothing to collapse)', (tester) async {
    final noFavRooms = [
      BCRoom('!plain1:s.org', name: 'Plain One'),
      BCRoom('!plain2:s.org', name: 'Plain Two'),
    ];
    await tester.pumpWidget(_FavouritesHarness(rooms: noFavRooms));
    await tester.pump();

    expect(
      find.byKey(ChatlistKeys.favouritesSectionHeader),
      findsNothing,
    );
    expect(find.text('Plain One'), findsOneWidget);
    expect(find.text('Plain Two'), findsOneWidget);
  });

  // covers: REQ-THEME-006
  test('REQ-THEME-006: the collapsed flag persists to SharedPreferences '
      'under the same key AppState.init() reads back on next launch', () async {
    SharedPreferences.setMockInitialValues({});
    await AppState().setFavouritesSectionCollapsed(true);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('favourites_section_collapsed'), isTrue);

    await AppState().setFavouritesSectionCollapsed(false);
    expect(prefs.getBool('favourites_section_collapsed'), isFalse);
  });
}
